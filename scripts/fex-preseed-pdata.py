#!/usr/bin/env python3
"""Pre-seed FEX AOT CodeMaps statically from PE64 .pdata + exports + entrypoint."""

import argparse
import ctypes
import os
import struct
import sys
from pathlib import Path

IMAGE_FILE_MACHINE_AMD64 = 0x8664
IMAGE_NT_OPTIONAL_HDR64_MAGIC = 0x20B
IMAGE_SCN_MEM_EXECUTE = 0x20000000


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
    raise RuntimeError("Need libxxhash.dylib or python xxhash module for XXH3_64bits")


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
    if data[pe : pe + 4] != b"PE\x00\x00":
        raise ValueError(f"{path}: missing PE signature")

    machine, num_sections, time_date_stamp, _, _, opt_size, _ = struct.unpack_from("<HHIIIHH", data, pe + 4)
    if machine != IMAGE_FILE_MACHINE_AMD64:
        raise ValueError(f"{path}: expected AMD64 PE (0x8664), got {machine:#x}")

    opt = pe + 24
    magic = struct.unpack_from("<H", data, opt)[0]
    if magic != IMAGE_NT_OPTIONAL_HDR64_MAGIC:
        raise ValueError(f"{path}: not PE32+ (magic {magic:#x})")

    entry_rva = struct.unpack_from("<I", data, opt + 16)[0]
    size_of_image = struct.unpack_from("<I", data, opt + 56)[0]
    num_dirs = struct.unpack_from("<I", data, opt + 108)[0]

    sec_off = opt + opt_size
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
    if num_dirs > 3:
        exc_rva, exc_size = struct.unpack_from("<II", data, opt + 112 + 3 * 8)
        exc_off = rva_to_off(exc_rva) if exc_rva and exc_size else None
        if exc_off is not None:
            for pos in range(exc_off, min(exc_off + exc_size, len(data) - 11), 12):
                begin_rva, end_rva, _ = struct.unpack_from("<III", data, pos)
                if begin_rva and begin_rva < end_rva and is_exec_rva(begin_rva):
                    rvas.add(begin_rva)

    # Export table (IMAGE_DIRECTORY_ENTRY_EXPORT = index 0)
    if num_dirs > 0:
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

    exe_id, exe_rvas = parse_pe64_entries(args.exe)
    exe_win = to_wine_path(args.exe, args.prefix)
    dep_infos = []
    for dep in args.deps:
        dep_id, dep_rvas = parse_pe64_entries(dep)
        dep_infos.append((dep_id, to_wine_path(dep, args.prefix), dep_rvas))

    out = args.cache_dir / "codemap" / "new" / f"{args.exe.name.lower()}-{exe_id:016x}.preseed.bin"
    write_codemap(out, (exe_id, exe_win, exe_rvas), dep_infos)
    total = len(exe_rvas) + sum(len(d[2]) for d in dep_infos)
    print(f"Pre-seeded {out} ({1 + len(dep_infos)} PEs, {total} entry RVAs)")
    for fid, wpath, rvas in [(exe_id, exe_win, exe_rvas), *dep_infos]:
        print(f"  {fid:016x}  {len(rvas):6d} blocks  {wpath}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
