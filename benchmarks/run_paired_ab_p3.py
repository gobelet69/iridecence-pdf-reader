#!/usr/bin/env python3
"""
Alternating paired A/B benchmark comparing Original Baseline (ef4c5da), Extreme I (702ac33),
Extreme II (e0d3109), and Extreme III (working tree) under identical same-session conditions
across Vision OCR, 120-row thumbnail main-thread latency, and Cold Indexing (100 / 1000 / 300 heavy PDFs).
"""

import json
import os
import shutil
import statistics
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FIXTURES = Path("/tmp/iridescence-extreme-fixtures")
HEAVY_WS = Path("/tmp/iridescence-phase2-heavy-ws")
OUT_PATH = ROOT / "benchmarks/results/phase3/paired_ab_v3.json"

from run_paired_ab import HARNESS_SWIFT, summarize


def main() -> None:
    tmp = Path(tempfile.mkdtemp(prefix="ir-paired-ab-p3-"))
    try:
        hpath = tmp / "PairedAB.swift"
        hpath.write_text(HARNESS_SWIFT)
        helper_v2 = ROOT / "artifacts/extreme-v2/Iridescence PDF Reader Extreme II.app/Contents/Helpers/IridescenceIndexer"
        helper_v3 = ROOT / "artifacts/extreme-v3/Iridescence PDF Reader Extreme III.app/Contents/Helpers/IridescenceIndexer"

        stages = [
            ("baseline", "ef4c5da", "-mcpu=apple-m1", False),
            ("extreme1", "702ac33", "-mcpu=apple-m2", False),
            ("extreme2", "e0d3109", "-mcpu=apple-m2", False),
            ("extreme3", None, "-mcpu=apple-m1", True),
        ]
        bins: dict[str, str] = {}

        for name, rev, cpu_flag, is_p3 in stages:
            sd = tmp / name
            (sd / "native").mkdir(parents=True, exist_ok=True)
            if rev:
                subprocess.run(f'git -C "{ROOT}" archive "{rev}" Sources/IridescenceCore | tar -xf - -C "{sd}"', shell=True, check=True)
                has_nat = subprocess.run(
                    f'git -C "{ROOT}" cat-file -e "{rev}:Sources/IridescenceNativeCore/include/iridescence_native.h"',
                    shell=True, stderr=subprocess.DEVNULL
                ).returncode == 0
                if has_nat:
                    subprocess.run(f'git -C "{ROOT}" archive "{rev}" Sources/IridescenceNativeCore | tar -xf - -C "{sd}"', shell=True, check=True)
                swift_src = sd / "Sources/IridescenceCore"
                nat_dir = (sd / "Sources/IridescenceNativeCore") if has_nat else None
            else:
                swift_src = ROOT / "Sources/IridescenceCore"
                nat_dir = ROOT / "Sources/IridescenceNativeCore"

            flags = [
                "swiftc", "-O", "-whole-module-optimization", "-swift-version", "6",
                "-parse-as-library", "-framework", "AppKit", "-framework", "PDFKit", "-framework", "Vision",
            ]
            if is_p3:
                flags += ["-framework", "IOKit", "-framework", "Metal", "-framework", "CoreVideo"]
            objs: list[str] = []
            if nat_dir and nat_dir.is_dir():
                flags += ["-target", "arm64-apple-macosx26.0", "-Xcc", cpu_flag, "-Xcc", f"-I{nat_dir}/include"]
                for fp in sorted(nat_dir.iterdir()):
                    if fp.suffix == ".c":
                        o = str(sd / "native" / f"{fp.name}.o")
                        subprocess.run(["clang", "-O3", cpu_flag, "-mmacosx-version-min=26.0", "-std=c11", f"-I{nat_dir}/include", "-c", str(fp), "-o", o], check=True)
                        objs.append(o)
                    elif fp.suffix == ".s":
                        o = str(sd / "native" / f"{fp.name}.o")
                        subprocess.run(["clang", "-mmacosx-version-min=26.0", "-c", str(fp), "-o", o], check=True)
                        objs.append(o)
            swift_files = [str(f) for f in sorted(swift_src.glob("*.swift"))]
            out_bin = str(sd / f"Paired_{name}")
            subprocess.run(flags + swift_files + [str(hpath)] + objs + ["-o", out_bin], check=True)
            bins[name] = out_bin

        report: dict = {"helper_v2": str(helper_v2), "helper_v3": str(helper_v3), "metrics": {}}
        workloads = [
            ("ocr", 5),
            ("thumb", 5),
            ("cold100", 5),
            ("cold1000", 5),
            ("cold300heavy", 3),
        ]

        stage_names = [s for s, _, _, _ in stages]
        for mode, rounds in workloads:
            samples = {s: [] for s in stage_names}
            phys_samples = {s: [] for s in stage_names}
            thermals = set()
            for r in range(rounds):
                order = stage_names if r % 2 == 0 else list(reversed(stage_names))
                for s in order:
                    env = dict(os.environ)
                    if s == "extreme2":
                        env["IRIDESCENCE_INDEXER_PATH"] = str(helper_v2)
                    elif s == "extreme3":
                        env["IRIDESCENCE_INDEXER_PATH"] = str(helper_v3)
                    else:
                        env.pop("IRIDESCENCE_INDEXER_PATH", None)
                    p = subprocess.run([bins[s], mode, str(FIXTURES), str(HEAVY_WS)], capture_output=True, text=True, env=env, check=True)
                    line = [l for l in p.stdout.splitlines() if l.startswith("RESULT ")][-1]
                    kv = dict(tok.split("=") for tok in line.split()[1:])
                    samples[s].append(float(kv["ms"]))
                    phys_samples[s].append(float(kv["phys"]))
                    thermals.add(kv["thermal"])
            report["metrics"][mode] = {
                "thermal_states": sorted(thermals),
                "stages": {
                    s: {
                        **summarize(samples[s]),
                        "median_post_phys_mb": round(statistics.median(phys_samples[s]), 2),
                    }
                    for s in stage_names
                },
            }
            print(f"[{mode}] thermals={sorted(thermals)} | " + " | ".join(
                f"{s}={report['metrics'][mode]['stages'][s]['median_ms']}ms ({report['metrics'][mode]['stages'][s]['median_post_phys_mb']}MB)"
                for s in stage_names
            ))

        OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
        OUT_PATH.write_text(json.dumps(report, indent=2) + "\n")
        print(f"Saved -> {OUT_PATH}")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
