#!/usr/bin/env python3
"""Live reader for FEX SHMStats (`fex-<pid>-stats`) on macOS Apple Silicon.

Reads the shared-memory region created by FEX (`FEX_PROFILESTATS=1`) via
`FEXUnixLib_GetSHMStatsVMAHandler` and reports per-second deltas plus session
totals (JIT time, AOT DiskCache hit rate, SIGBUS, SMC, FloatFallbacks, locks).
"""

from __future__ import annotations

import argparse
import ctypes
import json
import mmap
import os
import signal
import struct
import subprocess
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, List, Optional, Tuple

# Struct layouts from FEXCore/include/FEXCore/Utils/SHMStats.h (STATS_VERSION = 2)
HEADER_FMT = "<BBH48sIII"
HEADER_SIZE = struct.calcsize(HEADER_FMT)  # 64 bytes
# ThreadStats: Next(u32), TID(u32), followed by 14 x u64 (120 bytes, padded to 128)
THREAD_FMT = "<II14Q"
THREAD_MIN_SIZE = struct.calcsize(THREAD_FMT)  # 120 bytes

APP_TYPES = {
    0: "LINUX_32",
    1: "LINUX_64",
    2: "WIN_ARM64EC",
    3: "WIN_WOW64",
}

STAT_FIELDS = (
    "jit_cycles",
    "signal_cycles",
    "sigbus_count",
    "smc_count",
    "float_fallback_count",
    "cache_miss_count",
    "cache_read_lock_cycles",
    "cache_write_lock_cycles",
    "jit_count",
    "disk_cache_hit_count",
    "disk_cache_miss_count",
    "disk_cache_lookup_cycles",
)

_LIBC = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
# Note: on Apple Silicon (darwin-arm64), shm_open's 3rd arg (mode) is variadic
# and passed on the stack. For O_RDONLY we only pass the two fixed args.
_LIBC.shm_open.argtypes = [ctypes.c_char_p, ctypes.c_int]
_LIBC.shm_open.restype = ctypes.c_int
_LIBC.shm_unlink.argtypes = [ctypes.c_char_p]
_LIBC.shm_unlink.restype = ctypes.c_int


def counter_frequency_hz() -> int:
    """Return Apple Silicon CNTVCT_EL0 timer frequency in Hz (24 MHz on M1-M4)."""
    try:
        out = subprocess.check_output(["sysctl", "-n", "hw.tbfrequency"], text=True).strip()
        val = int(out)
        if val > 0:
            return val
    except Exception:
        pass
    return 24_000_000


def shm_open_readonly(name: str) -> Optional[int]:
    for cand in (name, f"/{name}" if not name.startswith("/") else name):
        fd = _LIBC.shm_open(cand.encode("utf-8"), os.O_RDONLY)
        if fd >= 0:
            return fd
    return None


@dataclass
class ThreadSample:
    tid: int
    values: Dict[str, int]


@dataclass
class ProcessSnapshot:
    pid: int
    version: int
    app_type: str
    fex_version: str
    thread_stats_size: int
    threads: Dict[int, Dict[str, int]] = field(default_factory=dict)


def read_process_shm(pid: int) -> Optional[ProcessSnapshot]:
    name = f"fex-{pid}-stats"
    fd = shm_open_readonly(name)
    if fd is None:
        return None
    try:
        st = os.fstat(fd)
        if st.st_size < HEADER_SIZE:
            return None
        with mmap.mmap(fd, st.st_size, access=mmap.ACCESS_READ) as mm:
            raw_hdr = mm[:HEADER_SIZE]
            version, app_type_id, stats_size, raw_ver, head, size, _pad = struct.unpack(
                HEADER_FMT, raw_hdr
            )
            fex_ver = raw_ver.split(b"\x00", 1)[0].decode("utf-8", errors="replace")
            slot_stride = max(stats_size, THREAD_MIN_SIZE)
            limit = min(size if size >= HEADER_SIZE else st.st_size, st.st_size)

            snap = ProcessSnapshot(
                pid=pid,
                version=version,
                app_type=APP_TYPES.get(app_type_id, f"UNKNOWN({app_type_id})"),
                fex_version=fex_ver,
                thread_stats_size=slot_stride,
            )

            visited = set()
            # Walk linked list starting at Head first
            off = head
            while HEADER_SIZE <= off <= limit - THREAD_MIN_SIZE and off not in visited:
                visited.add(off)
                unpacked = struct.unpack_from(THREAD_FMT, mm, off)
                nxt, tid = unpacked[0], unpacked[1]
                if tid != 0:
                    snap.threads[tid] = {
                        k: unpacked[2 + i] for i, k in enumerate(STAT_FIELDS)
                    }
                if nxt == 0 or nxt == off:
                    break
                off = nxt

            # Also scan linear slots in case a thread was unlinked mid-poll
            pos = HEADER_SIZE
            while pos + THREAD_MIN_SIZE <= limit:
                if pos not in visited:
                    unpacked = struct.unpack_from(THREAD_FMT, mm, pos)
                    tid = unpacked[1]
                    if tid != 0 and tid not in snap.threads:
                        vals = {k: unpacked[2 + i] for i, k in enumerate(STAT_FIELDS)}
                        if any(vals.values()):
                            snap.threads[tid] = vals
                pos += slot_stride

            return snap
    finally:
        os.close(fd)


def find_matching_pids(pattern: str) -> List[int]:
    try:
        out = subprocess.check_output(["pgrep", "-fi", pattern], text=True)
        return [int(line.strip()) for line in out.splitlines() if line.strip().isdigit()]
    except subprocess.CalledProcessError:
        return []


def pid_alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def cycles_to_ms(cycles: int, freq_hz: int) -> float:
    return round((cycles / float(freq_hz)) * 1000.0, 3)


def aggregate_totals(
    seen_threads: Dict[Tuple[int, int], Dict[str, int]], freq_hz: int
) -> Dict[str, object]:
    totals = {k: 0 for k in STAT_FIELDS}
    for vals in seen_threads.values():
        for k in STAT_FIELDS:
            totals[k] += vals.get(k, 0)

    hits = totals["disk_cache_hit_count"]
    misses = totals["disk_cache_miss_count"]
    lookups = hits + misses
    hit_rate = round((hits / lookups) * 100.0, 2) if lookups > 0 else None

    return {
        "threads_observed": len(seen_threads),
        "counter_freq_hz": freq_hz,
        "jit_count": totals["jit_count"],
        "jit_ms": cycles_to_ms(totals["jit_cycles"], freq_hz),
        "signal_ms": cycles_to_ms(totals["signal_cycles"], freq_hz),
        "sigbus_count": totals["sigbus_count"],
        "smc_count": totals["smc_count"],
        "float_fallback_count": totals["float_fallback_count"],
        "cache_miss_count": totals["cache_miss_count"],
        "cache_read_lock_ms": cycles_to_ms(totals["cache_read_lock_cycles"], freq_hz),
        "cache_write_lock_ms": cycles_to_ms(totals["cache_write_lock_cycles"], freq_hz),
        "disk_cache_hit_count": hits,
        "disk_cache_miss_count": misses,
        "disk_cache_hit_rate_pct": hit_rate,
        "disk_cache_lookup_ms": cycles_to_ms(totals["disk_cache_lookup_cycles"], freq_hz),
        "raw_cycles": {
            k: totals[k] for k in STAT_FIELDS if k.endswith("_cycles")
        },
    }


def run_self_test() -> int:
    from multiprocessing import shared_memory

    pid = os.getpid()
    name = f"fex-{pid}-stats"
    _LIBC.shm_unlink(name.encode("utf-8"))
    slot_size = 128
    total_size = HEADER_SIZE + slot_size * 2
    shm = shared_memory.SharedMemory(name=name, create=True, size=total_size)
    try:
        hdr = struct.pack(
            HEADER_FMT,
            2,
            2,  # WIN_ARM64EC
            slot_size,
            b"FEX-test-self",
            HEADER_SIZE,
            total_size,
            0,
        )
        shm.buf[:HEADER_SIZE] = hdr
        t1 = struct.pack(
            THREAD_FMT,
            HEADER_SIZE + slot_size,
            1001,
            24_000_000,  # 1000 ms JIT
            2_400_000,   # 100 ms signal
            5,           # sigbus
            2,           # smc
            10,          # float_fallback
            50,          # cache_miss
            1_200_000,   # 50 ms read lock
            600_000,     # 25 ms write lock
            400,         # jit_count
            900,         # disk_cache_hit
            100,         # disk_cache_miss
            480_000,     # 20 ms disk lookup
            0,
            0,
        )
        t2 = struct.pack(
            THREAD_FMT,
            0,
            1002,
            12_000_000,
            0,
            1,
            0,
            0,
            10,
            0,
            0,
            100,
            100,
            0,
            240_000,
            0,
            0,
        )
        shm.buf[HEADER_SIZE : HEADER_SIZE + len(t1)] = t1
        shm.buf[HEADER_SIZE + slot_size : HEADER_SIZE + slot_size + len(t2)] = t2

        snap = read_process_shm(pid)
        assert snap is not None, "read_process_shm returned None"
        assert snap.app_type == "WIN_ARM64EC", snap.app_type
        assert snap.fex_version == "FEX-test-self", snap.fex_version
        assert len(snap.threads) == 2, snap.threads
        seen = {(pid, tid): vals for tid, vals in snap.threads.items()}
        agg = aggregate_totals(seen, 24_000_000)
        assert agg["jit_ms"] == 1500.0, agg
        assert agg["jit_count"] == 500, agg
        assert agg["sigbus_count"] == 6, agg
        assert agg["disk_cache_hit_rate_pct"] == 90.91, agg
        print(f"PASS: FEX SHM self-test ok ({json.dumps(agg)})")
        return 0
    finally:
        shm.close()
        try:
            shm.unlink()
        except FileNotFoundError:
            pass


def main() -> int:
    parser = argparse.ArgumentParser(description="Monitor FEX SHMStats (FEX_PROFILESTATS=1) on macOS.")
    parser.add_argument("--pid", type=int, action="append", default=[], help="Target PID(s) to monitor.")
    parser.add_argument("--match", type=str, default="", help="Substring to discover target PIDs via pgrep -fi.")
    parser.add_argument("--interval", type=float, default=1.0, help="Polling interval in seconds (default: 1.0).")
    parser.add_argument("--duration", type=float, default=0.0, help="Max duration in seconds (0 = until process exits).")
    parser.add_argument("--wait-timeout", type=float, default=45.0, help="Seconds to wait for SHM to appear.")
    parser.add_argument("--out", type=str, default="", help="Write JSON summary + timeline to this file.")
    parser.add_argument("--quiet", action="store_true", help="Suppress per-second stdout lines.")
    parser.add_argument("--self-test", action="store_true", help="Run synthetic SHM parser self-test and exit.")
    args = parser.parse_args()

    if args.self_test:
        return run_self_test()

    if not args.pid and not args.match:
        parser.error("Specify --pid <PID> or --match <pattern> (or --self-test).")

    stop = False

    def handle_sig(_signum, _frame):
        nonlocal stop
        stop = True

    signal.signal(signal.SIGINT, handle_sig)
    signal.signal(signal.SIGTERM, handle_sig)

    freq_hz = counter_frequency_hz()
    start = time.monotonic()
    found_any_shm = False
    processes_meta: Dict[int, Dict[str, object]] = {}
    seen_threads: Dict[Tuple[int, int], Dict[str, int]] = {}
    timeline: List[Dict[str, object]] = []
    prev_agg: Optional[Dict[str, object]] = None

    while not stop:
        elapsed = time.monotonic() - start
        if args.duration > 0 and elapsed >= args.duration:
            break

        candidate_pids = list(args.pid)
        if args.match:
            candidate_pids.extend(find_matching_pids(args.match))
        candidate_pids = sorted(set(p for p in candidate_pids if p != os.getpid()))

        active_shm_pids = []
        for pid in candidate_pids:
            snap = read_process_shm(pid)
            if snap is None:
                continue
            found_any_shm = True
            active_shm_pids.append(pid)
            processes_meta[pid] = {
                "pid": pid,
                "version": snap.version,
                "app_type": snap.app_type,
                "fex_version": snap.fex_version,
                "thread_stats_size": snap.thread_stats_size,
            }
            for tid, vals in snap.threads.items():
                key = (pid, tid)
                if key not in seen_threads:
                    seen_threads[key] = dict(vals)
                else:
                    cur = seen_threads[key]
                    for k, v in vals.items():
                        if v > cur[k]:
                            cur[k] = v

        if active_shm_pids:
            agg = aggregate_totals(seen_threads, freq_hz)
            sample: Dict[str, object] = {
                "t_sec": round(elapsed, 2),
                "pids": active_shm_pids,
                "totals": agg,
            }
            if prev_agg is not None:
                delta = {
                    "jit_ms": round(agg["jit_ms"] - prev_agg["jit_ms"], 2),
                    "jit_count": agg["jit_count"] - prev_agg["jit_count"],
                    "signal_ms": round(agg["signal_ms"] - prev_agg["signal_ms"], 2),
                    "sigbus_count": agg["sigbus_count"] - prev_agg["sigbus_count"],
                    "smc_count": agg["smc_count"] - prev_agg["smc_count"],
                    "float_fallback_count": agg["float_fallback_count"] - prev_agg["float_fallback_count"],
                    "disk_cache_hit_count": agg["disk_cache_hit_count"] - prev_agg["disk_cache_hit_count"],
                    "disk_cache_miss_count": agg["disk_cache_miss_count"] - prev_agg["disk_cache_miss_count"],
                }
                sample["delta"] = delta
                if not args.quiet:
                    hr = f"{agg['disk_cache_hit_rate_pct']}%" if agg["disk_cache_hit_rate_pct"] is not None else "n/a"
                    print(
                        f"[{elapsed:6.1f}s] FEX pids={active_shm_pids} thr={agg['threads_observed']} "
                        f"+jit={delta['jit_ms']:.1f}ms ({delta['jit_count']}) "
                        f"+sig={delta['signal_ms']:.1f}ms sigbus={delta['sigbus_count']} "
                        f"smc={delta['smc_count']} flt={delta['float_fallback_count']} "
                        f"AOT_hit={hr}",
                        flush=True,
                    )
            timeline.append(sample)
            prev_agg = agg
        else:
            if found_any_shm:
                # All previously observed FEX processes exited
                if not any(pid_alive(p) for p in processes_meta):
                    break
            elif elapsed >= args.wait_timeout:
                break

        time.sleep(max(0.1, args.interval))

    summary = {
        "captured_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "duration_sec": round(time.monotonic() - start, 2),
        "found_shm": found_any_shm,
        "processes": list(processes_meta.values()),
        "totals": aggregate_totals(seen_threads, freq_hz) if found_any_shm else None,
        "samples": len(timeline),
        "timeline": timeline,
    }

    if args.out:
        out_path = Path(args.out)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")

    if not args.quiet:
        if found_any_shm and summary["totals"]:
            t = summary["totals"]
            print(
                f"\n[FEX_SUMMARY] thr={t['threads_observed']} jit={t['jit_ms']}ms ({t['jit_count']} blocks) "
                f"signal={t['signal_ms']}ms sigbus={t['sigbus_count']} smc={t['smc_count']} "
                f"float_fb={t['float_fallback_count']} locks(R/W)={t['cache_read_lock_ms']}/{t['cache_write_lock_ms']}ms "
                f"AOT_hit={t['disk_cache_hit_rate_pct']}% ({t['disk_cache_hit_count']}/{t['disk_cache_hit_count'] + t['disk_cache_miss_count']})"
            )
        else:
            print("[FEX_SUMMARY] No FEX SHM stats detected (ensure FEX_PROFILESTATS=1 is set).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
