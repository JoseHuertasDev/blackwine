#!/usr/bin/env python3
"""M1-M4 unified memory bandwidth & CPU copy benchmark runner for BlackWine.

Based on "Apple vs. Oranges: Evaluating the Apple Silicon M-Series SoCs for HPC
Performance and Efficiency" (Hubner et al., arXiv:2502.05317v2).
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any


BENCH_DIR = Path(__file__).resolve().parent
BENCH_SRC = BENCH_DIR / "bw_bench.mm"


def format_bytes(num_bytes: int | None) -> str:
    if num_bytes is None or num_bytes <= 0:
        return "n/a"
    units = ["B", "KiB", "MiB", "GiB"]
    val = float(num_bytes)
    for unit in units:
        if val < 1024.0 or unit == units[-1]:
            if abs(val - round(val)) < 1e-6:
                return f"{int(round(val))} {unit}"
            return f"{val:.1f} {unit}"
        val /= 1024.0
    return f"{num_bytes} B"


def derive_calibration(report: dict[str, Any]) -> dict[str, Any]:
    """Derive CPU copy parallelization calibration strictly from measured data.

    Uses the cold-DRAM rotating copy sweep (matching real staging/upload copies)
    when present, falling back to `cpu_copy_sweep`. Never invents thresholds: if
    no size sustainably outperforms single-threaded memcpy on this machine,
    `parallel_min_bytes` is None and parallel copy stays disabled.
    """
    sweep = report.get("cold_cpu_copy_sweep") or report.get("cpu_copy_sweep", {})
    source_sweep = "cold_cpu_copy_sweep" if report.get("cold_cpu_copy_sweep") else "cpu_copy_sweep"
    points = sweep.get("points", [])
    hw = report.get("hardware", {})
    p_cores = int(hw.get("p_cores") or 1)

    crossover_pcores: int | None = None
    for idx, pt in enumerate(points):
        if all(float(p.get("speedup_pcores", 0.0)) > 1.0 for p in points[idx:]):
            crossover_pcores = int(pt["bytes"])
            break

    max_speedup_pcores = max((float(p.get("speedup_pcores", 1.0)) for p in points), default=1.0)
    max_speedup_all = max((float(p.get("speedup_all", 1.0)) for p in points), default=1.0)

    env_vars: dict[str, str] = {}
    if crossover_pcores is not None and p_cores > 1:
        env_vars["MULLION_CPU_COPY_PARALLEL_MIN_BYTES"] = str(crossover_pcores)
        env_vars["MULLION_CPU_COPY_THREADS"] = str(p_cores)
    else:
        env_vars["MULLION_CPU_COPY_PARALLEL_MIN_BYTES"] = "0"

    return {
        "source_sweep": source_sweep,
        "parallel_min_bytes": crossover_pcores,
        "recommended_threads": p_cores if crossover_pcores is not None else 1,
        "max_speedup_pcores": round(max_speedup_pcores, 3),
        "max_speedup_all": round(max_speedup_all, 3),
        "env": env_vars,
    }


def render_markdown(report: dict[str, Any]) -> str:
    hw = report["hardware"]
    ref = report["paper_reference"]
    cpu = report["cpu_stream"]
    gpu_shared = report["gpu_stream"]["shared_nocopy"]
    gpu_private = report["gpu_stream"]["private"]
    cal = derive_calibration(report)

    lines: list[str] = []
    lines.append("# BlackWine M1–M4 Bandwidth Report (`arXiv:2502.05317v2`)")
    lines.append("")
    lines.append("## Hardware")
    lines.append(
        f"- **SoC:** `{hw['cpu_brand']}` | **GPU:** `{hw['gpu_name']}` "
        f"({'unified memory' if hw['gpu_unified_memory'] else 'discrete'})"
    )
    lines.append(
        f"- **Cores:** {hw['physical_cpu']} physical ({hw['p_cores']}P / {hw['e_cores']}E) | "
        f"**RAM:** {format_bytes(hw['memsize_bytes'])} | **Page:** {format_bytes(hw['page_size'])}"
    )
    lines.append(
        f"- **Cache (P-core):** L1d {format_bytes(hw['l1d_p_bytes'])}, L2 {format_bytes(hw['l2_p_bytes'])}"
    )
    lines.append("")

    lines.append("## STREAM Summary (FP32, 16 KiB page-aligned)")
    lines.append("| Metric | Measured Max (GB/s) | Paper Ref (GB/s) | Theoretical (GB/s) | % of Theoretical |")
    lines.append("|---|---:|---:|---:|---:|")

    theo = ref.get("theoretical_gbps") if ref.get("matched") else None
    def pct(val: float | None) -> str:
        if val is None or not theo:
            return "n/a"
        return f"{(val / theo) * 100.0:.1f}%"

    def opt(val: float | None) -> str:
        return f"{val:.2f}" if isinstance(val, (int, float)) else "n/a"

    cpu_1t = next((p for p in cpu["by_threads"] if p["threads"] == 1), None)
    if cpu_1t:
        lines.append(
            f"| CPU STREAM Copy (1 thread) | {cpu_1t['copy']['max_gbps']:.2f} | — | {opt(theo)} | {pct(cpu_1t['copy']['max_gbps'])} |"
        )
    lines.append(
        f"| CPU STREAM Copy (peak @ {cpu['peak_copy_threads']}T) | {cpu['peak_copy_gbps']:.2f} | "
        f"{opt(ref.get('paper_cpu_stream_gbps'))} | {opt(theo)} | {pct(cpu['peak_copy_gbps'])} |"
    )
    lines.append(
        f"| CPU STREAM Triad (peak @ {cpu['peak_triad_threads']}T) | {cpu['peak_triad_gbps']:.2f} | "
        f"{opt(ref.get('paper_cpu_stream_gbps'))} | {opt(theo)} | {pct(cpu['peak_triad_gbps'])} |"
    )
    if gpu_shared.get("available"):
        lines.append(
            f"| GPU STREAM Copy (`Shared` zero-copy, GPU time) | {gpu_shared['copy_gpu']['max_gbps']:.2f} | "
            f"{opt(ref.get('paper_gpu_stream_gbps'))} | {opt(theo)} | {pct(gpu_shared['copy_gpu']['max_gbps'])} |"
        )
        lines.append(
            f"| GPU STREAM Triad (`Shared` zero-copy, GPU time) | {gpu_shared['triad_gpu']['max_gbps']:.2f} | "
            f"{opt(ref.get('paper_gpu_stream_gbps'))} | {opt(theo)} | {pct(gpu_shared['triad_gpu']['max_gbps'])} |"
        )
    if gpu_private.get("available"):
        lines.append(
            f"| GPU STREAM Copy (`Private`, GPU time) | {gpu_private['copy_gpu']['max_gbps']:.2f} | "
            f"{opt(ref.get('paper_gpu_stream_gbps'))} | {opt(theo)} | {pct(gpu_private['copy_gpu']['max_gbps'])} |"
        )
    lines.append("")

    cold = report.get("cold_cpu_copy_sweep")
    if cold:
        lines.append("## Cold-DRAM CPU Copy Sweep (Rotating Pool > L2, Staging/Upload Pattern)")
        lines.append("| Size | 1T Median (GB/s) | GCD 2T (GB/s) | GCD P-cores (GB/s) | Speedup (P) | GCD All (GB/s) | Speedup (All) |")
        lines.append("|---:|---:|---:|---:|---:|---:|---:|")
        for pt in cold["points"]:
            lines.append(
                f"| {format_bytes(pt['bytes'])} | {pt['single_median_gbps']:.2f} | "
                f"{pt.get('gcd_2t_median_gbps', 0.0):.2f} | {pt['gcd_pcores_median_gbps']:.2f} | "
                f"{pt['speedup_pcores']:.2f}x | {pt['gcd_all_median_gbps']:.2f} | {pt['speedup_all']:.2f}x |"
            )
        lines.append("")

    lines.append("## Hot-Cache CPU Copy Sweep (1T `memcpy` vs GCD Parallel `memcpy`)")
    lines.append("| Size | 1T Median (GB/s) | GCD P-cores Median (GB/s) | Speedup (P) | GCD All Median (GB/s) | Speedup (All) |")
    lines.append("|---:|---:|---:|---:|---:|---:|")
    for pt in report["cpu_copy_sweep"]["points"]:
        lines.append(
            f"| {format_bytes(pt['bytes'])} | {pt['single_median_gbps']:.2f} | "
            f"{pt['gcd_pcores_median_gbps']:.2f} | {pt['speedup_pcores']:.2f}x | "
            f"{pt['gcd_all_median_gbps']:.2f} | {pt['speedup_all']:.2f}x |"
        )
    lines.append("")

    lines.append("## 2D Texture Row-Copy Sweep (RGBA8, Packed vs +256B Padded Pitch)")
    lines.append("| Texture | Bytes | Packed Row-Loop 1T | Packed Coalesced 1T | Packed Coalesced GCD | Padded Row-Loop 1T | Padded Row-Loop GCD |")
    lines.append("|---|---:|---:|---:|---:|---:|---:|")
    for pt in report["strided_2d_copy"]["points"]:
        lines.append(
            f"| {pt['width']}x{pt['height']} | {format_bytes(pt['total_bytes'])} | "
            f"{pt['packed_row_loop_gbps']:.2f} GB/s | {pt['packed_coalesced_1t_gbps']:.2f} GB/s | "
            f"{pt['packed_coalesced_gcd_gbps']:.2f} GB/s | {pt['padded_row_loop_1t_gbps']:.2f} GB/s | "
            f"{pt['padded_row_loop_gcd_gbps']:.2f} GB/s |"
        )
    lines.append("")

    lines.append("## Measured Calibration (No Invented Thresholds)")
    if cal["parallel_min_bytes"] is not None:
        lines.append(
            f"- Sustained P-core parallel crossover observed at **{format_bytes(cal['parallel_min_bytes'])}** "
            f"(peak speedup **{cal['max_speedup_pcores']:.2f}x**)."
        )
    else:
        lines.append(
            "- No sustained parallel crossover observed on this run; keeping single-threaded copy."
        )
    env_str = " ".join(f"{k}={v}" for k, v in cal["env"].items())
    lines.append(f"- Suggested environment for this machine: `{env_str}`")
    lines.append("")
    return "\n".join(lines)


def compile_and_run(bench_args: list[str]) -> dict[str, Any]:
    with tempfile.TemporaryDirectory(prefix="bw-bandwidth-") as tmp:
        bin_path = Path(tmp) / "bw_bench"
        cmd_cc = [
            "clang++",
            "-O3",
            "-std=c++20",
            "-Wall",
            "-Wextra",
            "-fobjc-arc",
            str(BENCH_SRC),
            "-framework",
            "Metal",
            "-framework",
            "Foundation",
            "-pthread",
            "-o",
            str(bin_path),
        ]
        cc = subprocess.run(cmd_cc, capture_output=True, text=True)
        if cc.returncode != 0:
            raise RuntimeError(f"Failed to compile {BENCH_SRC}:\n{cc.stderr}")

        run = subprocess.run([str(bin_path), *bench_args], capture_output=True, text=True)
        if run.returncode != 0:
            raise RuntimeError(
                f"bw_bench exited with {run.returncode}:\nstdout={run.stdout}\nstderr={run.stderr}"
            )
        return json.loads(run.stdout)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Measure Apple Silicon M1-M4 unified memory & CPU copy bandwidth."
    )
    parser.add_argument("--quick", action="store_true", help="Faster run with fewer repetitions")
    parser.add_argument("--no-gpu", action="store_true", help="Skip Metal GPU STREAM")
    parser.add_argument("--stream-mb", type=int, help="STREAM array size in MiB")
    parser.add_argument("--copy-max-mb", type=int, help="Max CPU copy sweep size in MiB")
    parser.add_argument("--out-json", type=Path, help="Write raw JSON report to path")
    parser.add_argument("--out-md", type=Path, help="Write Markdown summary to path")
    parser.add_argument(
        "--emit-env",
        action="store_true",
        help="Print only shell-evaluable MULLION_CPU_COPY_* calibration exports",
    )
    args = parser.parse_args(argv)

    bench_args: list[str] = []
    if args.quick:
        bench_args.append("--quick")
    if args.no_gpu:
        bench_args.append("--no-gpu")
    if args.stream_mb is not None:
        bench_args.extend(["--stream-mb", str(args.stream_mb)])
    if args.copy_max_mb is not None:
        bench_args.extend(["--copy-max-mb", str(args.copy_max_mb)])

    report = compile_and_run(bench_args)
    report["calibration"] = derive_calibration(report)

    if args.out_json:
        args.out_json.parent.mkdir(parents=True, exist_ok=True)
        args.out_json.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    md = render_markdown(report)
    if args.out_md:
        args.out_md.parent.mkdir(parents=True, exist_ok=True)
        args.out_md.write_text(md + "\n", encoding="utf-8")

    if args.emit_env:
        for k, v in report["calibration"]["env"].items():
            print(f"export {k}={v}")
    else:
        print(md)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
