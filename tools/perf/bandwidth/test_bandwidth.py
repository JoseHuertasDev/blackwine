#!/usr/bin/env python3
"""Focused unit & smoke tests for tools/perf/bandwidth."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

BANDWIDTH_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(BANDWIDTH_DIR))

import run as bw_run  # noqa: E402


class BandwidthCalibrationTests(unittest.TestCase):
    def test_derive_calibration_uses_sustained_crossover(self) -> None:
        fake_report = {
            "hardware": {"p_cores": 4},
            "cold_cpu_copy_sweep": {
                "points": [
                    {"bytes": 16384, "speedup_pcores": 0.4, "speedup_all": 0.3},
                    {"bytes": 65536, "speedup_pcores": 1.2, "speedup_all": 0.9},
                    {"bytes": 262144, "speedup_pcores": 0.95, "speedup_all": 0.9},
                    {"bytes": 1048576, "speedup_pcores": 1.35, "speedup_all": 1.4},
                    {"bytes": 4194304, "speedup_pcores": 1.60, "speedup_all": 1.7},
                ]
            },
        }
        cal = bw_run.derive_calibration(fake_report)
        self.assertEqual(cal["source_sweep"], "cold_cpu_copy_sweep")
        self.assertEqual(cal["parallel_min_bytes"], 1048576)
        self.assertEqual(cal["recommended_threads"], 4)
        self.assertEqual(cal["env"]["MULLION_CPU_COPY_PARALLEL_MIN_BYTES"], "1048576")
        self.assertEqual(cal["env"]["MULLION_CPU_COPY_THREADS"], "4")

    def test_derive_calibration_no_crossover_disables_parallel(self) -> None:
        fake_report = {
            "hardware": {"p_cores": 4},
            "cold_cpu_copy_sweep": {
                "points": [
                    {"bytes": 16384, "speedup_pcores": 0.5, "speedup_all": 0.5},
                    {"bytes": 4194304, "speedup_pcores": 0.98, "speedup_all": 0.99},
                ]
            },
        }
        cal = bw_run.derive_calibration(fake_report)
        self.assertIsNone(cal["parallel_min_bytes"])
        self.assertEqual(cal["recommended_threads"], 1)
        self.assertEqual(cal["env"], {"MULLION_CPU_COPY_PARALLEL_MIN_BYTES": "0"})

    def test_quick_benchmark_end_to_end(self) -> None:
        with tempfile.TemporaryDirectory(prefix="bw-test-") as tmp:
            out_json = Path(tmp) / "report.json"
            out_md = Path(tmp) / "report.md"
            proc = subprocess.run(
                [
                    sys.executable,
                    str(BANDWIDTH_DIR / "run.py"),
                    "--quick",
                    "--stream-mb",
                    "8",
                    "--copy-max-mb",
                    "8",
                    "--out-json",
                    str(out_json),
                    "--out-md",
                    str(out_md),
                    "--emit-env",
                ],
                capture_output=True,
                text=True,
                check=True,
            )
            self.assertIn("export MULLION_CPU_COPY_PARALLEL_MIN_BYTES=", proc.stdout)
            report = json.loads(out_json.read_text(encoding="utf-8"))
            self.assertEqual(report["paper"], "arXiv:2502.05317v2")
            self.assertTrue(report["cpu_stream"]["verified"])
            self.assertGreater(report["cpu_stream"]["peak_copy_gbps"], 1.0)
            self.assertTrue(report["cpu_copy_sweep"]["verified"])
            self.assertTrue(report["cold_cpu_copy_sweep"]["verified"])
            self.assertTrue(report["strided_2d_copy"]["verified"])
            if report["gpu_stream"]["shared_nocopy"]["available"]:
                self.assertTrue(report["gpu_stream"]["shared_nocopy"]["verified"])
                self.assertGreater(report["gpu_stream"]["shared_nocopy"]["copy_gpu"]["max_gbps"], 1.0)
            md = out_md.read_text(encoding="utf-8")
            self.assertIn("BlackWine M1–M4 Bandwidth Report", md)
            self.assertIn("Cold-DRAM CPU Copy Sweep", md)


if __name__ == "__main__":
    unittest.main()
