#!/usr/bin/env python3
"""Unified BlackWine performance session analyzer & Frame Budget builder.

Parses any combination of artifacts in a `perf-runs/<session>` folder (or a
standalone BlackWine log file):
  - `metrics.json`         (BLACKWINE_METRICS_OUT)
  - `game.log`             ([GPU_STATS], [MEM_STATS], [TOP_PASSES], [FRAME_TRACE], [Alloy], pipeline replay, log storms)
  - `mullion-*.diag`       (MULLION_DIAG=profile: winemetal thunks, cmdbuf GPU/CPU gaps)
  - `fex_stats.json`       (FEX_PROFILESTATS=1 via fex-stats.py)
  - `meta.json`            (hardware, git SHAs, mode, env)

Outputs `summary.json` and `report.md` with an evidence-backed Frame Budget and
supports `--compare <run_before> <run_after>` for before/after regressions.
"""

from __future__ import annotations

import argparse
import json
import re
import statistics
import sys
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple


RE_GPU_STATS = re.compile(
    r"\[GPU_STATS\s+(MTL\d+)\s+([0-9.]+)s\]\s+fps=([0-9.]+)\s+presents=(\d+)\s+cmdbufs=(\d+)\s+"
    r"gpu_ms/frame=([0-9.]+)\s+enc\(R/C/B/Clr\)=(\d+)/(\d+)/(\d+)/(\d+)"
)
RE_MEM_STATS = re.compile(
    r"\[MEM_STATS\]\s+alloc=(\d+)MB\s+budget=(\d+)MB\s+"
    r"tex=(\d+)\((\d+)MB\)\s+buf=(\d+)\((\d+)MB\)\s+heap=(\d+)\((\d+)MB\)\s+"
    r"evicted=(\d+)\((\d+)MB\)\s+evict_calls=(\d+)\s+make_res=(\d+)"
)
RE_TOP_PASS_LINE = re.compile(
    r"^\s*(?:\[[ 0-9.]+s\]\s*)?(?:warn:\s+)?(?:\d+\.\s+)(.+?):\s+total=([0-9.]+)ms\s+avg=([0-9.]+)ms\s+\(n=(\d+)\)"
)
RE_ALLOY_FG = re.compile(
    r"\[Alloy\]\s+Frame generation:\s+game\s+([0-9.]+)\s+fps,\s+([0-9.]+)\s+made per second,\s+"
    r"([0-9.]+)\s+shown and\s+([0-9.]+)\s+dropped per second,\s+([0-9.]+)\s+ms GPU per frame"
)
RE_REPLAY_DONE = re.compile(
    r"pipeline replay:\s+made\s+(\d+)\s+pipelines,\s+(\d+)\s+failed,\s+(\d+)\s+already marked,\s+in\s+(\d+)\s+ms"
)
RE_WINE_LOG_PREFIX = re.compile(r"^(?:\[[ 0-9.]+s\]\s*)?[0-9a-fA-F]{4}:(err|warn|fixme):")
RE_ADDR = re.compile(r"0x[0-9A-Fa-f]+|[0-9A-F]{16}")


def percentile(values: List[float], p: float) -> Optional[float]:
    if not values:
        return None
    ordered = sorted(values)
    idx = (len(ordered) - 1) * (p / 100.0)
    lo = int(idx)
    hi = min(lo + 1, len(ordered) - 1)
    frac = idx - lo
    return round(ordered[lo] + (ordered[hi] - ordered[lo]) * frac, 3)


def parse_log(log_path: Path) -> Dict[str, Any]:
    text = log_path.read_text(encoding="utf-8", errors="replace")
    lines = text.splitlines()

    gpu_windows: List[Dict[str, Any]] = []
    mem_windows: List[Dict[str, Any]] = []
    pass_totals: Dict[str, Dict[str, float]] = defaultdict(lambda: {"total_ms": 0.0, "count": 0.0})
    alloy_windows: List[Dict[str, float]] = []
    replay_events: List[Dict[str, int]] = []
    err_counter: Counter[str] = Counter()
    shader_stutters = 0
    best_frame_trace: List[str] = []
    cur_trace: List[str] = []
    in_trace = False

    for line in lines:
        if "[FRAME_TRACE" in line:
            if len(cur_trace) > len(best_frame_trace):
                best_frame_trace = cur_trace
            cur_trace = [line.strip()]
            in_trace = True
            continue
        if in_trace:
            if re.match(r"^\s*(?:\[[ 0-9.]+s\]\s*)?#\d+\s+", line):
                cur_trace.append(line.strip())
                continue
            else:
                if len(cur_trace) > len(best_frame_trace):
                    best_frame_trace = cur_trace
                cur_trace = []
                in_trace = False

        m = RE_GPU_STATS.search(line)
        if m:
            presents = int(m.group(4))
            cmdbufs = int(m.group(5))
            r, c, b, clr = int(m.group(7)), int(m.group(8)), int(m.group(9)), int(m.group(10))
            gpu_windows.append(
                {
                    "api": m.group(1),
                    "elapsed_s": float(m.group(2)),
                    "fps": float(m.group(3)),
                    "presents": presents,
                    "cmdbufs": cmdbufs,
                    "gpu_ms_per_frame": float(m.group(6)),
                    "enc_render": r,
                    "enc_compute": c,
                    "enc_blit": b,
                    "enc_clear": clr,
                }
            )
            continue

        m = RE_MEM_STATS.search(line)
        if m:
            mem_windows.append(
                {
                    "alloc_mb": int(m.group(1)),
                    "budget_mb": int(m.group(2)),
                    "textures": int(m.group(3)),
                    "tex_mb": int(m.group(4)),
                    "buffers": int(m.group(5)),
                    "buf_mb": int(m.group(6)),
                    "heaps": int(m.group(7)),
                    "heap_mb": int(m.group(8)),
                    "evicted_objs": int(m.group(9)),
                    "evicted_mb": int(m.group(10)),
                    "evict_calls": int(m.group(11)),
                    "make_res_calls": int(m.group(12)),
                }
            )
            continue

        m = RE_TOP_PASS_LINE.match(line)
        if m:
            name = m.group(1).strip()
            pass_totals[name]["total_ms"] += float(m.group(2))
            pass_totals[name]["count"] += int(m.group(4))
            continue

        m = RE_ALLOY_FG.search(line)
        if m:
            game_fps = float(m.group(1))
            if game_fps >= 5.0:  # exclude loading screens near 0-2 fps
                alloy_windows.append(
                    {
                        "game_fps": game_fps,
                        "made_fps": float(m.group(2)),
                        "shown_fps": float(m.group(3)),
                        "dropped_fps": float(m.group(4)),
                        "fg_gpu_ms": float(m.group(5)),
                    }
                )
            continue

        m = RE_REPLAY_DONE.search(line)
        if m:
            replay_events.append(
                {
                    "made": int(m.group(1)),
                    "failed": int(m.group(2)),
                    "already_marked": int(m.group(3)),
                    "ms": int(m.group(4)),
                }
            )
            continue

        if "after first present" in line or "pipeline took" in line:
            shader_stutters += 1

        if RE_WINE_LOG_PREFIX.match(line):
            cleaned = re.sub(r"^\[[ 0-9.]+s\]\s*", "", line)
            cleaned = re.sub(r"^[0-9a-fA-F]{4}:", "", cleaned)
            cleaned = RE_ADDR.sub("<ADDR>", cleaned)
            err_counter[cleaned] += 1

    if len(cur_trace) > len(best_frame_trace):
        best_frame_trace = cur_trace

    gpu_summary: Optional[Dict[str, Any]] = None
    active_gpu = [w for w in gpu_windows if w["presents"] >= 10]
    if active_gpu:
        tot_p = sum(w["presents"] for w in active_gpu)
        tot_cb = sum(w["cmdbufs"] for w in active_gpu)
        tot_r = sum(w["enc_render"] for w in active_gpu)
        tot_c = sum(w["enc_compute"] for w in active_gpu)
        tot_b = sum(w["enc_blit"] for w in active_gpu)
        tot_clr = sum(w["enc_clear"] for w in active_gpu)
        gpu_ms_list = [w["gpu_ms_per_frame"] for w in active_gpu if w["gpu_ms_per_frame"] > 0]
        fps_list = [w["fps"] for w in active_gpu]
        gpu_summary = {
            "api": active_gpu[-1]["api"],
            "windows": len(active_gpu),
            "fps_avg": round(statistics.mean(fps_list), 2),
            "gpu_ms_per_frame_avg": round(statistics.mean(gpu_ms_list), 2) if gpu_ms_list else None,
            "gpu_ms_per_frame_p95": percentile(gpu_ms_list, 95) if gpu_ms_list else None,
            "cmdbufs_per_frame": round(tot_cb / tot_p, 2),
            "enc_per_frame": {
                "render": round(tot_r / tot_p, 2),
                "compute": round(tot_c / tot_p, 2),
                "blit": round(tot_b / tot_p, 2),
                "clear": round(tot_clr / tot_p, 2),
                "total": round((tot_r + tot_c + tot_b + tot_clr) / tot_p, 2),
            },
        }

    mem_summary: Optional[Dict[str, Any]] = None
    if mem_windows:
        last = mem_windows[-1]
        mem_summary = {
            "peak_alloc_mb": max(w["alloc_mb"] for w in mem_windows),
            "budget_mb": last["budget_mb"],
            "peak_tex_mb": max(w["tex_mb"] for w in mem_windows),
            "peak_buf_mb": max(w["buf_mb"] for w in mem_windows),
            "peak_heap_mb": max(w["heap_mb"] for w in mem_windows),
            "peak_evicted_mb": max(w["evicted_mb"] for w in mem_windows),
            "total_evict_calls": last["evict_calls"],
            "total_make_resident_calls": last["make_res_calls"],
        }

    ranked_passes = sorted(
        (
            {
                "name": name,
                "total_ms": round(data["total_ms"], 2),
                "avg_ms": round(data["total_ms"] / max(data["count"], 1.0), 3),
                "samples": int(data["count"]),
            }
            for name, data in pass_totals.items()
        ),
        key=lambda x: x["total_ms"],
        reverse=True,
    )[:15]

    alloy_summary: Optional[Dict[str, Any]] = None
    if alloy_windows:
        alloy_summary = {
            "windows": len(alloy_windows),
            "game_fps_avg": round(statistics.mean(w["game_fps"] for w in alloy_windows), 2),
            "shown_fps_avg": round(statistics.mean(w["shown_fps"] for w in alloy_windows), 2),
            "dropped_fps_avg": round(statistics.mean(w["dropped_fps"] for w in alloy_windows), 3),
            "fg_gpu_ms_avg": round(statistics.mean(w["fg_gpu_ms"] for w in alloy_windows), 2),
            "fg_gpu_ms_p95": percentile([w["fg_gpu_ms"] for w in alloy_windows], 95),
        }

    return {
        "log_file": str(log_path),
        "log_size_kb": round(log_path.stat().st_size / 1024.0, 1),
        "line_count": len(lines),
        "gpu_stats": gpu_summary,
        "mem_stats": mem_summary,
        "top_passes": ranked_passes,
        "frame_trace_sample": best_frame_trace[:32],
        "alloy_framegen": alloy_summary,
        "pipeline_replay": replay_events,
        "shader_stutter_lines": shader_stutters,
        "top_log_spam": [
            {"count": cnt, "message": msg} for msg, cnt in err_counter.most_common(10)
        ],
    }


def parse_mullion_diag(diag_paths: List[Path]) -> Optional[Dict[str, Any]]:
    if not diag_paths:
        return None
    call_names: Dict[int, str] = {}
    call_counts: Counter[int] = Counter()
    call_ns: Counter[int] = Counter()
    unix_frames = 0
    cmdbuf_gpu_ms: List[float] = []
    gpu_intervals: List[Tuple[float, float]] = []

    for path in diag_paths:
        with path.open("r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                parts = line.rstrip("\n").split("\t")
                if not parts:
                    continue
                kind = parts[0]
                if kind == "call" and len(parts) >= 3:
                    try:
                        call_names[int(parts[1])] = parts[2]
                    except ValueError:
                        pass
                elif kind == "unix" and len(parts) >= 2:
                    unix_frames += 1
                    for item in parts[1:]:
                        segs = item.split(":")
                        if len(segs) == 3:
                            try:
                                code, cnt, ns = int(segs[0]), int(segs[1]), int(segs[2])
                                call_counts[code] += cnt
                                call_ns[code] += ns
                            except ValueError:
                                pass
                elif kind == "cmdbuf" and len(parts) >= 7:
                    try:
                        gs = float(parts[5])
                        ge = float(parts[6])
                        if ge > gs > 0:
                            cmdbuf_gpu_ms.append((ge - gs) / 1e6)
                            gpu_intervals.append((gs, ge))
                    except ValueError:
                        pass

    top_thunks = []
    frames_div = max(unix_frames, 1)
    for code, ns in call_ns.most_common(15):
        cnt = call_counts[code]
        top_thunks.append(
            {
                "name": call_names.get(code, f"call_{code}"),
                "total_ms": round(ns / 1e6, 2),
                "ms_per_frame": round((ns / 1e6) / frames_div, 3),
                "calls_per_frame": round(cnt / frames_div, 1),
                "total_calls": cnt,
            }
        )

    gpu_busy_pct: Optional[float] = None
    avg_bubble_ms: Optional[float] = None
    if len(gpu_intervals) >= 2:
        gpu_intervals.sort()
        merged: List[Tuple[float, float]] = []
        for s, e in gpu_intervals:
            if merged and s <= merged[-1][1]:
                merged[-1] = (merged[-1][0], max(merged[-1][1], e))
            else:
                merged.append((s, e))
        span = merged[-1][1] - merged[0][0]
        busy = sum(e - s for s, e in merged)
        if span > 0:
            gpu_busy_pct = round((busy / span) * 100.0, 1)
        gaps = [(merged[i + 1][0] - merged[i][1]) / 1e6 for i in range(len(merged) - 1)]
        if gaps:
            avg_bubble_ms = round(statistics.mean(gaps), 3)

    total_thunk_ms_per_frame = round((sum(call_ns.values()) / 1e6) / frames_div, 3) if unix_frames else None
    total_thunk_calls_per_frame = round(sum(call_counts.values()) / frames_div, 1) if unix_frames else None

    return {
        "files": [str(p) for p in diag_paths],
        "unix_frames": unix_frames,
        "thunk_ms_per_frame": total_thunk_ms_per_frame,
        "thunk_calls_per_frame": total_thunk_calls_per_frame,
        "top_thunks": top_thunks,
        "cmdbuf_count": len(cmdbuf_gpu_ms),
        "cmdbuf_gpu_ms_avg": round(statistics.mean(cmdbuf_gpu_ms), 2) if cmdbuf_gpu_ms else None,
        "gpu_busy_pct": gpu_busy_pct,
        "avg_gpu_bubble_ms": avg_bubble_ms,
    }


def build_diagnosis(summary: Dict[str, Any]) -> List[str]:
    findings: List[str] = []
    metrics = summary.get("metrics") or {}
    log_data = summary.get("log") or {}
    diag = summary.get("mullion_diag") or {}
    fex = (summary.get("fex_stats") or {}).get("totals") or {}

    fps_avg = metrics.get("fps_avg")
    fps_p1 = metrics.get("fps_p1")
    stutters = metrics.get("stutters_over_50ms")
    psos = metrics.get("pso_compiles")

    if fps_avg and fps_p1 and fps_p1 < fps_avg * 0.72:
        findings.append(
            f"STUTTER / PACING: 1% low ({fps_p1} fps) cae >28% debajo del promedio ({fps_avg} fps); "
            f"stutters >50ms={stutters}, pso_compiles={psos}."
        )

    gpu = log_data.get("gpu_stats") or {}
    if gpu and gpu.get("gpu_ms_per_frame_avg") is not None:
        gms = gpu["gpu_ms_per_frame_avg"]
        frame_ms = (1000.0 / gpu["fps_avg"]) if gpu.get("fps_avg") else None
        if frame_ms and gms / frame_ms >= 0.85:
            findings.append(
                f"GPU-BOUND: GPU consume {gms} ms/frame de {frame_ms:.1f} ms totales (~{(gms/frame_ms)*100:.0f}%)."
            )
        elif frame_ms and gms / frame_ms < 0.70:
            findings.append(
                f"CPU / SYNC-BOUND: GPU solo usa {gms} ms/frame de {frame_ms:.1f} ms totales (~{(gms/frame_ms)*100:.0f}%): hay burbuja esperando CPU/FEX/Wine."
            )
        enc_tot = (gpu.get("enc_per_frame") or {}).get("total", 0)
        if enc_tot >= 60:
            findings.append(
                f"ENCODER SPLITS ALTOS: {enc_tot} encoders Metal/frame "
                f"(R={gpu['enc_per_frame']['render']}, C={gpu['enc_per_frame']['compute']}, "
                f"B={gpu['enc_per_frame']['blit']}, Clr={gpu['enc_per_frame']['clear']})."
            )

    alloy = log_data.get("alloy_framegen") or {}
    if alloy and alloy.get("fg_gpu_ms_avg", 0) >= 2.5:
        findings.append(
            f"FRAMEGEN COSTOSO: AlloyFrameGen promedia {alloy['fg_gpu_ms_avg']} ms GPU/frame "
            f"(p95 {alloy['fg_gpu_ms_p95']} ms) sobre base de {alloy['game_fps_avg']} fps."
        )

    mem = log_data.get("mem_stats") or {}
    if mem and (mem.get("total_evict_calls", 0) > 20 or (mem.get("budget_mb") and mem.get("peak_alloc_mb", 0) > mem["budget_mb"] * 0.92)):
        findings.append(
            f"PRESIÓN VRAM: pico {mem['peak_alloc_mb']} MB / budget {mem['budget_mb']} MB "
            f"(evict_calls={mem['total_evict_calls']}, make_res={mem['total_make_resident_calls']})."
        )

    for rep in log_data.get("pipeline_replay") or []:
        if rep["ms"] >= 2000 and rep["made"] == 0:
            findings.append(
                f"ARRANQUE LENTO (pipeline replay): {rep['ms']} ms revisando {rep['already_marked']} pipelines ya cacheados (0 compilados)."
            )

    spam = log_data.get("top_log_spam") or []
    if spam and spam[0]["count"] >= 500:
        findings.append(
            f"TORMENTA DE LOGS: {spam[0]['count']} repeticiones de `{spam[0]['message']}` ({log_data.get('log_size_kb')} KB)."
        )

    if diag.get("thunk_ms_per_frame") and diag["thunk_ms_per_frame"] >= 3.0:
        findings.append(
            f"OVERHEAD WINEMETAL: {diag['thunk_ms_per_frame']} ms/frame en {diag['thunk_calls_per_frame']} thunks PE↔Unix."
        )
    if diag.get("gpu_busy_pct") is not None and diag["gpu_busy_pct"] < 75.0:
        findings.append(
            f"BURBUJAS GPU (diag): GPU busy {diag['gpu_busy_pct']}% (gap promedio {diag['avg_gpu_bubble_ms']} ms)."
        )

    if fex:
        hr = fex.get("disk_cache_hit_rate_pct")
        if hr is not None and hr < 85.0:
            findings.append(f"FEX AOT BAJO: DiskCache hit rate {hr}% (JIT={fex.get('jit_ms')} ms en {fex.get('jit_count')} bloques).")
        if fex.get("sigbus_count", 0) > 1000 or fex.get("smc_count", 0) > 500:
            findings.append(
                f"FEX TRAPS: sigbus={fex.get('sigbus_count')}, smc={fex.get('smc_count')}, signal={fex.get('signal_ms')} ms."
            )
        if fex.get("cache_write_lock_ms", 0) + fex.get("cache_read_lock_ms", 0) > 500:
            findings.append(
                f"FEX LOCKS: CodeCache read={fex.get('cache_read_lock_ms')} ms, write={fex.get('cache_write_lock_ms')} ms."
            )

    if not findings:
        findings.append("Sin anomalías evidentes con los datos capturados; correr modo `diag` + `.gputrace` para disección fina.")
    return findings


def render_markdown(summary: Dict[str, Any]) -> str:
    out: List[str] = []
    meta = summary.get("meta") or {}
    title = meta.get("label") or Path(summary["source"]).name
    out.append(f"# Reporte de Performance: {title}\n")
    if meta:
        out.append(
            f"- **Modo:** `{meta.get('mode', '?')}` · **App:** `{meta.get('app_name', '?')}` · "
            f"**Chip:** {meta.get('chip', '?')} ({meta.get('ram_gb', '?')} GB) · **macOS:** {meta.get('macos', '?')}"
        )
        shas = meta.get("git_shas") or {}
        if shas:
            sha_str = " · ".join(f"`{k}={v}`" for k, v in shas.items())
            out.append(f"- **Commits:** {sha_str}")
        out.append("")

    out.append("## Diagnóstico Automático (Evidencia Medida)")
    for item in summary["diagnosis"]:
        out.append(f"- {item}")
    out.append("")

    m = summary.get("metrics")
    if m:
        out.append("## Métricas de Sesión (`BLACKWINE_METRICS_OUT`)")
        out.append("| Métrica | Valor |")
        out.append("|---|---|")
        out.append(f"| Resolución / API | `{m.get('width')}x{m.get('height')}` · `{m.get('metal_api')}` · MetalFX={m.get('metalfx')} · FrameGen={m.get('framegen')} |")
        out.append(f"| Frames totales | `{m.get('frames_total')}` |")
        out.append(f"| **FPS promedio** | **`{m.get('fps_avg')}`** |")
        out.append(f"| **FPS 1 % low** | **`{m.get('fps_p1')}`** |")
        out.append(f"| Frame-time p95 | `{m.get('frame_time_p95_ms')} ms` |")
        out.append(f"| Stutters > 50 ms | `{m.get('stutters_over_50ms')}` |")
        out.append(f"| PSO compiles | `{m.get('pso_compiles')}` |")
        out.append("")

    log = summary.get("log") or {}
    gpu = log.get("gpu_stats")
    if gpu:
        enc = gpu["enc_per_frame"]
        out.append("## GPU & Encoders (`MULLION_GPU_STATS`)")
        out.append(
            f"- API `{gpu['api']}` · `{gpu['windows']}` ventanas activas · **FPS:** `{gpu['fps_avg']}` · "
            f"**GPU ms/frame:** `{gpu['gpu_ms_per_frame_avg']} ms` (p95 `{gpu['gpu_ms_per_frame_p95']} ms`)"
        )
        out.append(
            f"- `cmdbufs/frame`: `{gpu['cmdbufs_per_frame']}` · "
            f"`encoders/frame`: **`{enc['total']}`** (Render `{enc['render']}`, Compute `{enc['compute']}`, Blit `{enc['blit']}`, Clear `{enc['clear']}`)"
        )
        out.append("")

    mem = log.get("mem_stats")
    if mem:
        out.append("## Memoria GPU (`[MEM_STATS]`)")
        out.append(
            f"- Pico alloc: **`{mem['peak_alloc_mb']} MB`** / budget `{mem['budget_mb']} MB` "
            f"(tex `{mem['peak_tex_mb']} MB`, buf `{mem['peak_buf_mb']} MB`, heap `{mem['peak_heap_mb']} MB`)"
        )
        out.append(
            f"- Eviction: pico `{mem['peak_evicted_mb']} MB` · `evict_calls={mem['total_evict_calls']}` · `make_res={mem['total_make_resident_calls']}`"
        )
        out.append("")

    top_passes = log.get("top_passes") or []
    if top_passes:
        out.append("## Top Passes de GPU (`[TOP_PASSES]`)")
        out.append("| # | Pass | Total (ms) | Avg (ms) | Samples |")
        out.append("|---|---|---:|---:|---:|")
        for idx, p in enumerate(top_passes[:10], 1):
            out.append(f"| {idx} | `{p['name']}` | {p['total_ms']} | {p['avg_ms']} | {p['samples']} |")
        out.append("")

    alloy = log.get("alloy_framegen")
    if alloy:
        out.append("## Alloy Frame Generation")
        out.append(
            f"- Game base: `{alloy['game_fps_avg']} fps` → Shown: `{alloy['shown_fps_avg']} fps` "
            f"(dropped `{alloy['dropped_fps_avg']}/s`) · **Costo GPU FrameGen:** `{alloy['fg_gpu_ms_avg']} ms` (p95 `{alloy['fg_gpu_ms_p95']} ms`)"
        )
        out.append("")

    diag = summary.get("mullion_diag")
    if diag:
        out.append("## Puente `winemetal` & Timeline (`MULLION_DIAG=profile`)")
        out.append(
            f"- Frames perfilados: `{diag['unix_frames']}` · **Thunks:** `{diag['thunk_calls_per_frame']}/frame` (`{diag['thunk_ms_per_frame']} ms/frame`) · "
            f"**GPU busy:** `{diag['gpu_busy_pct']}%` · Gap promedio: `{diag['avg_gpu_bubble_ms']} ms`"
        )
        if diag["top_thunks"]:
            out.append("")
            out.append("| Thunk `winemetal` | ms/frame | calls/frame | Total (ms) |")
            out.append("|---|---:|---:|---:|")
            for t in diag["top_thunks"][:10]:
                out.append(f"| `{t['name']}` | {t['ms_per_frame']} | {t['calls_per_frame']} | {t['total_ms']} |")
        out.append("")

    fex = (summary.get("fex_stats") or {}).get("totals")
    if fex:
        out.append("## CPU / Traducción FEX (`FEX_PROFILESTATS=1`)")
        out.append(
            f"- Hilos: `{fex['threads_observed']}` · **JIT:** `{fex['jit_ms']} ms` (`{fex['jit_count']}` bloques) · "
            f"**AOT DiskCache Hit:** `{fex['disk_cache_hit_rate_pct']}%` (`{fex['disk_cache_hit_count']}` hits / `{fex['disk_cache_miss_count']}` misses)"
        )
        out.append(
            f"- Signals: `{fex['signal_ms']} ms` (`sigbus={fex['sigbus_count']}`, `smc={fex['smc_count']}`, `float_fb={fex['float_fallback_count']}`) · "
            f"Locks CodeCache (R/W): `{fex['cache_read_lock_ms']} / {fex['cache_write_lock_ms']} ms`"
        )
        out.append("")

    spam = log.get("top_log_spam") or []
    if spam:
        out.append("## Top Mensajes Repetidos en Log")
        for s in spam[:5]:
            out.append(f"- `{s['count']}×` `{s['message']}`")
        out.append("")

    return "\n".join(out)


def analyze_target(target: Path) -> Dict[str, Any]:
    summary: Dict[str, Any] = {"source": str(target)}
    if target.is_file():
        summary["log"] = parse_log(target)
    else:
        meta_path = target / "meta.json"
        if meta_path.exists():
            summary["meta"] = json.loads(meta_path.read_text(encoding="utf-8"))
        metrics_path = target / "metrics.json"
        if metrics_path.exists():
            try:
                summary["metrics"] = json.loads(metrics_path.read_text(encoding="utf-8"))
            except json.JSONDecodeError:
                pass
        log_path = target / "game.log"
        if log_path.exists():
            summary["log"] = parse_log(log_path)
        fex_path = target / "fex_stats.json"
        if fex_path.exists():
            summary["fex_stats"] = json.loads(fex_path.read_text(encoding="utf-8"))
        diag_files = sorted(target.glob("mullion-*.diag"))
        if diag_files:
            summary["mullion_diag"] = parse_mullion_diag(diag_files)

    summary["diagnosis"] = build_diagnosis(summary)
    return summary


def compare_summaries(before: Dict[str, Any], after: Dict[str, Any]) -> str:
    def get_path(d: Dict[str, Any], *keys: str) -> Optional[float]:
        cur: Any = d
        for k in keys:
            if not isinstance(cur, dict) or k not in cur:
                return None
            cur = cur[k]
        return float(cur) if isinstance(cur, (int, float)) else None

    rows = [
        ("FPS avg (`metrics.json`)", ("metrics", "fps_avg"), True),
        ("FPS 1% low (`metrics.json`)", ("metrics", "fps_p1"), True),
        ("Frame-time p95 (ms)", ("metrics", "frame_time_p95_ms"), False),
        ("Stutters > 50 ms", ("metrics", "stutters_over_50ms"), False),
        ("PSO compiles", ("metrics", "pso_compiles"), False),
        ("GPU ms/frame (`MULLION_GPU_STATS`)", ("log", "gpu_stats", "gpu_ms_per_frame_avg"), False),
        ("Encoders/frame", ("log", "gpu_stats", "enc_per_frame", "total"), False),
        ("VRAM pico (MB)", ("log", "mem_stats", "peak_alloc_mb"), False),
        ("FrameGen GPU (ms)", ("log", "alloy_framegen", "fg_gpu_ms_avg"), False),
        ("Winemetal thunks (ms/frame)", ("mullion_diag", "thunk_ms_per_frame"), False),
        ("FEX JIT (ms)", ("fex_stats", "totals", "jit_ms"), False),
        ("FEX AOT Hit (%)", ("fex_stats", "totals", "disk_cache_hit_rate_pct"), True),
    ]

    lines = [
        "# Comparativa Antes vs Después",
        f"- **Antes:** `{before['source']}`",
        f"- **Después:** `{after['source']}`",
        "",
        "| Métrica | Antes | Después | Delta |",
        "|---|---:|---:|---:|",
    ]
    for label, path, higher_better in rows:
        a = get_path(before, *path)
        b = get_path(after, *path)
        if a is None and b is None:
            continue
        if a is not None and b is not None:
            diff = b - a
            pct = f" ({(diff / a) * 100:+.1f}%)" if a != 0 else ""
            good = (diff > 0) if higher_better else (diff < 0)
            marker = "✅" if abs(diff) > 1e-6 and good else ("⚠️" if abs(diff) > 1e-6 else "=")
            lines.append(f"| {label} | {a:.2f} | {b:.2f} | {marker} {diff:+.2f}{pct} |")
        else:
            lines.append(f"| {label} | {a if a is not None else '—'} | {b if b is not None else '—'} | — |")
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description="Analyze BlackWine perf session directory or log file.")
    parser.add_argument("target", nargs="?", help="Session directory (perf-runs/...) or log file.")
    parser.add_argument("--compare", nargs=2, metavar=("BEFORE", "AFTER"), help="Compare two session directories.")
    parser.add_argument("--write", action="store_true", help="Write summary.json and report.md into the session dir.")
    args = parser.parse_args()

    if args.compare:
        b = analyze_target(Path(args.compare[0]))
        a = analyze_target(Path(args.compare[1]))
        print(compare_summaries(b, a))
        return 0

    if not args.target:
        parser.error("Provide a session directory / log file, or --compare BEFORE AFTER.")

    target = Path(args.target)
    if not target.exists():
        print(f"error: not found: {target}", file=sys.stderr)
        return 1

    summary = analyze_target(target)
    report = render_markdown(summary)

    if args.write and target.is_dir():
        (target / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
        (target / "report.md").write_text(report + "\n", encoding="utf-8")

    print(report)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
