#!/usr/bin/env python3
"""Pre-seed FEX AOT CodeMaps statically from PE64 .pdata + exports + entrypoint."""

from __future__ import annotations

import argparse
import ctypes
import os
import struct
import sys
from pathlib import Path

IMAGE_FILE_MACHINE_AMD64 = 0x8664
IMAGE_NT_OPTIONAL_HDR64_MAGIC = 0x20B
IMAGE_SCN_MEM_EXECUTE = 0x20000000

_MASK32 = 0xFFFFFFFF
_MASK64 = 0xFFFFFFFFFFFFFFFF
_PRIME32_1 = 0x9E3779B1
_PRIME32_2 = 0x85EBCA77
_PRIME32_3 = 0xC2B2AE3D
_PRIME64_1 = 0x9E3779B185EBCA87
_PRIME64_2 = 0xC2B2AE3D27D4EB4F
_PRIME64_3 = 0x165667B19E3779F9
_PRIME64_4 = 0x85EBCA77C2B2AE63
_PRIME64_5 = 0x27D4EB2F165667C5
_PRIME_MX1 = 0x165667919E3779F9
_PRIME_MX2 = 0x9FB21C651E98DF25
_XXH3_SECRET = bytes.fromhex(
    "b8fe6c3923a44bbe7c01812cf721ad1cded46de9839097db7240a4a4b7b3671f"
    "cb79e64eccc0e578825ad07dccff7221b8084674f743248ee03590e6813a264c"
    "3c2852bb91c300cb88d0658b1b532ea371644897a20df94e3819ef46a9deacd8"
    "a8fa763fe39c343ff9dcbbc7c70b4f1d8a51e04bcdb45931c89f7ec9d9787364"
    "eac5ac8334d3ebc3c581a0fffa1363eb170ddd51b7f0da49d316552629d4689e"
    "2b16be587d47a1fc8ff8b8d17ad031ce45cb3a8f95160428afd7fbcabb4b407e"
)


def _rotl64(value: int, shift: int) -> int:
    return ((value << shift) | (value >> (64 - shift))) & _MASK64


def _bswap64(value: int) -> int:
    return int.from_bytes(value.to_bytes(8, "little"), "big")


def _mul128_fold64(left: int, right: int) -> int:
    product = left * right
    return (product & _MASK64) ^ ((product >> 64) & _MASK64)


def _xxh64_avalanche(hash_value: int) -> int:
    hash_value ^= hash_value >> 33
    hash_value = (hash_value * _PRIME64_2) & _MASK64
    hash_value ^= hash_value >> 29
    hash_value = (hash_value * _PRIME64_3) & _MASK64
    return hash_value ^ (hash_value >> 32)


def _xxh3_avalanche(hash_value: int) -> int:
    hash_value ^= hash_value >> 37
    hash_value = (hash_value * _PRIME_MX1) & _MASK64
    return hash_value ^ (hash_value >> 32)


def _xxh3_rrmxmx(hash_value: int, length: int) -> int:
    hash_value ^= _rotl64(hash_value, 49) ^ _rotl64(hash_value, 24)
    hash_value = (hash_value * _PRIME_MX2) & _MASK64
    hash_value ^= ((hash_value >> 35) + length) & _MASK64
    hash_value = (hash_value * _PRIME_MX2) & _MASK64
    return hash_value ^ (hash_value >> 28)


def _xxh3_mix16b(data: bytes, data_offset: int, secret_offset: int) -> int:
    low, high = struct.unpack_from("<QQ", data, data_offset)
    secret_low, secret_high = struct.unpack_from("<QQ", _XXH3_SECRET, secret_offset)
    return _mul128_fold64(low ^ secret_low, high ^ secret_high)


def _xxh3_accumulate_512(accumulators: list[int], data: bytes, data_offset: int, secret_offset: int) -> None:
    lanes = struct.unpack_from("<8Q", data, data_offset)
    keys = struct.unpack_from("<8Q", _XXH3_SECRET, secret_offset)
    for index in range(8):
        lane_value = lanes[index] ^ keys[index]
        accumulators[index ^ 1] = (accumulators[index ^ 1] + lanes[index]) & _MASK64
        accumulators[index] = (accumulators[index] + (lane_value & _MASK32) * (lane_value >> 32)) & _MASK64


def _xxh3_scramble_accumulators(accumulators: list[int], secret_offset: int) -> None:
    keys = struct.unpack_from("<8Q", _XXH3_SECRET, secret_offset)
    for index in range(8):
        scrambled = accumulators[index] ^ (accumulators[index] >> 47) ^ keys[index]
        accumulators[index] = (scrambled * _PRIME32_1) & _MASK64


def _xxh3_64_pure(data: bytes) -> int:
    """Pure-Python XXH3_64bits (seed=0, default secret) fallback when libxxhash is unavailable."""
    length = len(data)
    if length == 0:
        secret_low, secret_high = struct.unpack_from("<QQ", _XXH3_SECRET, 56)
        return _xxh64_avalanche(secret_low ^ secret_high)
    if length <= 3:
        combined = (data[0] << 16) | (data[length >> 1] << 24) | data[-1] | (length << 8)
        secret_low, secret_high = struct.unpack_from("<II", _XXH3_SECRET, 0)
        return _xxh64_avalanche((secret_low ^ secret_high) ^ combined)
    if length <= 8:
        low = struct.unpack_from("<I", data, 0)[0]
        high = struct.unpack_from("<I", data, length - 4)[0]
        secret_low, secret_high = struct.unpack_from("<QQ", _XXH3_SECRET, 8)
        keyed = (high + (low << 32)) ^ (secret_low ^ secret_high)
        return _xxh3_rrmxmx(keyed, length)
    if length <= 16:
        low = struct.unpack_from("<Q", data, 0)[0]
        high = struct.unpack_from("<Q", data, length - 8)[0]
        secret0, secret1, secret2, secret3 = struct.unpack_from("<4Q", _XXH3_SECRET, 24)
        low_mixed = low ^ (secret0 ^ secret1)
        high_mixed = high ^ (secret2 ^ secret3)
        accumulator = (length + _bswap64(low_mixed) + high_mixed + _mul128_fold64(low_mixed, high_mixed)) & _MASK64
        return _xxh3_avalanche(accumulator)
    if length <= 128:
        accumulator = (length * _PRIME64_1) & _MASK64
        if length > 32:
            if length > 64:
                if length > 96:
                    accumulator = (accumulator + _xxh3_mix16b(data, 48, 96)) & _MASK64
                    accumulator = (accumulator + _xxh3_mix16b(data, length - 64, 112)) & _MASK64
                accumulator = (accumulator + _xxh3_mix16b(data, 32, 64)) & _MASK64
                accumulator = (accumulator + _xxh3_mix16b(data, length - 48, 80)) & _MASK64
            accumulator = (accumulator + _xxh3_mix16b(data, 16, 32)) & _MASK64
            accumulator = (accumulator + _xxh3_mix16b(data, length - 32, 48)) & _MASK64
        accumulator = (accumulator + _xxh3_mix16b(data, 0, 0)) & _MASK64
        accumulator = (accumulator + _xxh3_mix16b(data, length - 16, 16)) & _MASK64
        return _xxh3_avalanche(accumulator)
    if length <= 240:
        accumulator = (length * _PRIME64_1) & _MASK64
        for round_index in range(8):
            accumulator = (accumulator + _xxh3_mix16b(data, round_index * 16, round_index * 16)) & _MASK64
        accumulator = _xxh3_avalanche(accumulator)
        for round_index in range(8, length // 16):
            accumulator = (accumulator + _xxh3_mix16b(data, round_index * 16, (round_index - 8) * 16 + 3)) & _MASK64
        accumulator = (accumulator + _xxh3_mix16b(data, length - 16, 119)) & _MASK64
        return _xxh3_avalanche(accumulator)

    accumulators = [
        _PRIME32_3, _PRIME64_1, _PRIME64_2, _PRIME64_3,
        _PRIME64_4, _PRIME32_2, _PRIME64_5, _PRIME32_1,
    ]
    stripes_per_block = (len(_XXH3_SECRET) - 64) // 8
    block_length = 64 * stripes_per_block
    block_count = (length - 1) // block_length
    for block_index in range(block_count):
        block_offset = block_index * block_length
        for stripe_index in range(stripes_per_block):
            _xxh3_accumulate_512(accumulators, data, block_offset + stripe_index * 64, stripe_index * 8)
        _xxh3_scramble_accumulators(accumulators, len(_XXH3_SECRET) - 64)

    last_block_offset = block_count * block_length
    remaining_stripes = (length - 1 - last_block_offset) // 64
    for stripe_index in range(remaining_stripes):
        _xxh3_accumulate_512(accumulators, data, last_block_offset + stripe_index * 64, stripe_index * 8)
    _xxh3_accumulate_512(accumulators, data, length - 64, len(_XXH3_SECRET) - 64 - 7)

    result = (length * _PRIME64_1) & _MASK64
    for index in range(4):
        secret_low, secret_high = struct.unpack_from("<QQ", _XXH3_SECRET, 11 + index * 16)
        result = (
            result + _mul128_fold64(accumulators[index * 2] ^ secret_low, accumulators[index * 2 + 1] ^ secret_high)
        ) & _MASK64
    return _xxh3_avalanche(result)


def _load_xxh3_64():
    try:
        import xxhash  # type: ignore

        return lambda b: xxhash.xxh3_64_intdigest(b)
    except ImportError:
        pass
    for cand in ("/opt/homebrew/lib/libxxhash.dylib", "/usr/local/lib/libxxhash.dylib", "libxxhash.dylib"):
        if os.path.exists(cand) or cand == "libxxhash.dylib":
            try:
                lib = ctypes.CDLL(cand)
                fn = lib.XXH3_64bits
                fn.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
                fn.restype = ctypes.c_uint64
                return lambda b: int(fn(b, len(b)))
            except OSError:
                continue
    return _xxh3_64_pure


xxh3_64 = _load_xxh3_64()


def compute_codemap_id(basename: str, time_date_stamp: int, size_of_image: int) -> int:
    norm = basename.lower().encode("utf-8")
    return xxh3_64(norm) ^ ((size_of_image << 32) | time_date_stamp)


def to_wine_path(host_path: Path, prefix: Path | None) -> str:
    rp = host_path.resolve()
    if prefix is not None:
        drive_c = (prefix / "drive_c").resolve()
        try:
            rel = rp.relative_to(drive_c)
            return ("c:\\" + str(rel).replace("/", "\\")).lower()
        except ValueError:
            pass
    return ("z:" + str(rp).replace("/", "\\")).lower()


def parse_pe64_entries(path: Path) -> tuple[int, list[int]]:
    data = path.read_bytes()
    if len(data) < 0x40 or data[:2] != b"MZ":
        raise ValueError(f"{path}: not a PE file")
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    if pe + 24 > len(data) or data[pe : pe + 4] != b"PE\x00\x00":
        raise ValueError(f"{path}: missing PE signature")

    machine, num_sections, time_date_stamp, _, _, opt_size, _ = struct.unpack_from("<HHIIIHH", data, pe + 4)
    if machine != IMAGE_FILE_MACHINE_AMD64:
        raise ValueError(f"{path}: expected AMD64 PE (0x8664), got {machine:#x}")

    opt = pe + 24
    if opt_size < 112 or opt + opt_size > len(data):
        raise ValueError(f"{path}: truncated PE32+ optional header")
    magic = struct.unpack_from("<H", data, opt)[0]
    if magic != IMAGE_NT_OPTIONAL_HDR64_MAGIC:
        raise ValueError(f"{path}: not PE32+ (magic {magic:#x})")

    entry_rva = struct.unpack_from("<I", data, opt + 16)[0]
    size_of_image = struct.unpack_from("<I", data, opt + 56)[0]
    num_dirs = struct.unpack_from("<I", data, opt + 108)[0]
    effective_dirs = min(num_dirs, (opt_size - 112) // 8)

    sec_off = opt + opt_size
    if sec_off + num_sections * 40 > len(data):
        raise ValueError(f"{path}: truncated PE section table")
    sections: list[tuple[int, int, int, int, bool]] = []
    exec_ranges: list[tuple[int, int]] = []
    is_packed = False
    for i in range(num_sections):
        vsize, va, raw_size, raw_ptr, chars = struct.unpack_from("<IIII12xI", data, sec_off + i * 40 + 8)
        span = max(vsize, raw_size)
        is_exec = bool(chars & IMAGE_SCN_MEM_EXECUTE)
        if is_exec and vsize > 0 and raw_size == 0:
            is_packed = True
        sections.append((va, span, raw_ptr, raw_size, is_exec))
        if is_exec and span:
            exec_ranges.append((va, va + span))

    if is_packed:
        file_id = compute_codemap_id(path.name, time_date_stamp, size_of_image)
        return file_id, []

    def rva_to_off(rva: int) -> int | None:
        for va, span, raw_ptr, raw_size, _ in sections:
            if va <= rva < va + raw_size:
                return raw_ptr + (rva - va)
        return None

    def is_exec_rva(rva: int) -> bool:
        return any(lo <= rva < hi for lo, hi in exec_ranges)

    rvas: set[int] = set()
    if entry_rva and is_exec_rva(entry_rva):
        rvas.add(entry_rva)

    # .pdata (IMAGE_DIRECTORY_ENTRY_EXCEPTION = index 3)
    if effective_dirs > 3:
        exc_rva, exc_size = struct.unpack_from("<II", data, opt + 112 + 3 * 8)
        exc_off = rva_to_off(exc_rva) if exc_rva and exc_size else None
        if exc_off is not None:
            for pos in range(exc_off, min(exc_off + exc_size, len(data) - 11), 12):
                begin_rva, end_rva, _ = struct.unpack_from("<III", data, pos)
                if begin_rva and begin_rva < end_rva and is_exec_rva(begin_rva):
                    rvas.add(begin_rva)

    # Export table (IMAGE_DIRECTORY_ENTRY_EXPORT = index 0)
    if effective_dirs > 0:
        exp_rva, exp_size = struct.unpack_from("<II", data, opt + 112)
        exp_off = rva_to_off(exp_rva) if exp_rva and exp_size else None
        if exp_off is not None and exp_off + 40 <= len(data):
            num_funcs, _, funcs_rva = struct.unpack_from("<III", data, exp_off + 20)
            funcs_off = rva_to_off(funcs_rva)
            if funcs_off is not None:
                for i in range(num_funcs):
                    if funcs_off + (i + 1) * 4 > len(data):
                        break
                    fn_rva = struct.unpack_from("<I", data, funcs_off + i * 4)[0]
                    if fn_rva and not (exp_rva <= fn_rva < exp_rva + exp_size) and is_exec_rva(fn_rva):
                        rvas.add(fn_rva)

    file_id = compute_codemap_id(path.name, time_date_stamp, size_of_image)
    return file_id, sorted(rvas)


def write_codemap(out_path: Path, exe_info: tuple[int, str, list[int]], deps: list[tuple[int, str, list[int]]]) -> None:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    buf = bytearray()
    exe_id = exe_info[0]
    # CodeMap::SetExecutableFileId (Marker64)
    buf += struct.pack("<QIQ", 0xFFFFFFFFFFFFFFFF, 0xFFFFFFEF, exe_id)
    for file_id, win_path, rvas in [exe_info, *deps]:
        # CodeMap::LoadExternalLibrary + ExternalLibraryInfo (4-byte aligned)
        path_bytes = win_path.encode("utf-8") + b"\x00"
        pad = (-len(path_bytes)) & 3
        buf += struct.pack("<QIQ", 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFF, file_id)
        buf += path_bytes + (b"\x00" * pad)
        for rva in rvas:
            buf += struct.pack("<QI", file_id, rva)
    out_path.write_bytes(buf)


def main() -> int:
    ap = argparse.ArgumentParser(description="Pre-seed FEX AOT CodeMaps from PE64 .pdata/exports")
    ap.add_argument("exe", type=Path, help="Main x64 PE executable")
    ap.add_argument("deps", type=Path, nargs="*", help="Additional x64 PE DLLs")
    ap.add_argument("--prefix", type=Path, default=None, help="WINEPREFIX (maps drive_c -> c:\\)")
    ap.add_argument("--cache-dir", type=Path, required=True, help="Host FEX cache dir (writes codemap/new/*.bin)")
    args = ap.parse_args()

    try:
        exe_id, exe_rvas = parse_pe64_entries(args.exe)
        exe_win = to_wine_path(args.exe, args.prefix)
    except (ValueError, OSError, struct.error) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1

    # FEXOfflineCompiler::TryMapImage opens paths with CreateFileA (CP_ACP), which cannot decode UTF-8.
    if not exe_win.isascii():
        print(f"Skipping pre-seed for {args.exe.name}: non-ASCII path unsupported by FEXOfflineCompiler")
        return 0

    # FEXOfflineCompiler dereferences minmax_element(BlockList) without checking empty(), so never emit 0-block maps.
    if not exe_rvas:
        print(f"Skipping pre-seed for {args.exe.name}: no executable RVAs found")
        return 0

    base_name = f"{args.exe.name.lower()}-{exe_id:016x}"
    ready_codemap = args.cache_dir / "codemap" / "ready" / base_name
    new_codemap_dir = args.cache_dir / "codemap" / "new"
    # FEXOfflineCompiler overwrites executable Dependencies instead of merging them; only pre-seed cold starts.
    has_pending_codemap = new_codemap_dir.is_dir() and any(
        entry.name.startswith(f"{base_name}.") and entry.name.endswith(".bin")
        for entry in new_codemap_dir.iterdir()
    )
    if ready_codemap.exists() or has_pending_codemap:
        print(f"Skipping pre-seed for {base_name}: existing codemap already present")
        return 0

    dep_infos = []
    try:
        for dep in args.deps:
            dep_id, dep_rvas = parse_pe64_entries(dep)
            dep_win = to_wine_path(dep, args.prefix)
            if not dep_rvas or not dep_win.isascii():
                continue
            dep_infos.append((dep_id, dep_win, dep_rvas))
    except (ValueError, OSError, struct.error) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1

    out = new_codemap_dir / f"{base_name}.preseed.bin"
    write_codemap(out, (exe_id, exe_win, exe_rvas), dep_infos)
    total = len(exe_rvas) + sum(len(d[2]) for d in dep_infos)
    print(f"Pre-seeded {out} ({1 + len(dep_infos)} PEs, {total} entry RVAs)")
    for fid, wpath, rvas in [(exe_id, exe_win, exe_rvas), *dep_infos]:
        print(f"  {fid:016x}  {len(rvas):6d} blocks  {wpath}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
