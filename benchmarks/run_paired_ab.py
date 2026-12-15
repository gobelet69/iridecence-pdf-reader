#!/usr/bin/env python3
"""
Alternating paired A/B benchmark comparing Original Baseline (ef4c5da), Extreme I (702ac33),
and Extreme II (working tree) under identical same-session conditions and thermal state logging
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
OUT_PATH = ROOT / "benchmarks/results/phase2/paired_ab_verified.json"

HARNESS_SWIFT = r"""
import AppKit
import Darwin
import Foundation
import PDFKit
import Vision

func nowMs() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

func thermalLabel() -> String {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: return "nominal"
    case .fair: return "fair"
    case .serious: return "serious"
    case .critical: return "critical"
    @unknown default: return "unknown"
    }
}

func physMB() -> Double {
    var vm = task_vm_info_data_t()
    var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &vm) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount)
        }
    }
    return Double(vm.phys_footprint) / 1048576.0
}

@main enum PairedAB {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        let mode = CommandLine.arguments[1]
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[2])

        if mode == "ocr" {
            let doc = PDFDocument(url: fixtures.appendingPathComponent("pdfs/text_100p.pdf"))!
            let page = doc.page(at: 0)!
            _ = try? OCRService.recognizeText(on: page, pageIndex: 0, recognitionLevel: .accurate)
            let t0 = nowMs()
            let res = try? OCRService.recognizeText(on: page, pageIndex: 0, recognitionLevel: .accurate)
            let dt = nowMs() - t0
            print(String(format: "RESULT ms=%.3f chars=%d thermal=%@ phys=%.2f", dt, res?.text.count ?? 0, thermalLabel(), physMB()))
        } else if mode == "thumb" {
            let doc = PDFDocument(url: fixtures.appendingPathComponent("pdfs/text_500p.pdf"))!
            let pv = PDFView(frame: NSRect(x: 0, y: 0, width: 780, height: 700))
            pv.document = doc
            let ctrl = PDFPageThumbnailController(pdfView: pv)
            ctrl.reload(for: doc)
            let t0 = nowMs()
            for r in 0..<120 {
                _ = ctrl.tableView(ctrl.tableView, viewFor: nil, row: r)
            }
            let dt = nowMs() - t0
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.15))
            print(String(format: "RESULT ms=%.3f thermal=%@ phys=%.2f", dt, thermalLabel(), physMB()))
        } else if mode == "cold100" || mode == "cold1000" || mode == "cold300heavy" {
            let wsDir: String
            if mode == "cold100" { wsDir = fixtures.appendingPathComponent("workspace_100").path }
            else if mode == "cold1000" { wsDir = fixtures.appendingPathComponent("workspace_1000").path }
            else { wsDir = CommandLine.arguments[3] }
            let cacheTmp = FileManager.default.temporaryDirectory.appendingPathComponent("ir_pab_\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: cacheTmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: cacheTmp) }
            setenv("IRIDESCENCE_QA_CACHE_DIR", cacheTmp.path, 1)
            let idx = WorkspaceIndex()
            let gen = idx.beginWorkspace()
            let t0 = nowMs()
            idx.indexWorkspaceDirectory(wsDir, generation: gen, legacyCache: cacheTmp.appendingPathComponent("legacy.bin"))
            let dt = nowMs() - t0
            print(String(format: "RESULT ms=%.3f thermal=%@ phys=%.2f", dt, thermalLabel(), physMB()))
        }
    }
}
"""


def summarize(vals: list[float]) -> dict:
    s = sorted(vals)
    p95_idx = min(len(s) - 1, max(0, int(0.95 * (len(s) - 1) + 0.5)))
    return {
        "samples_ms": [round(x, 3) for x in vals],
        "min_ms": round(s[0], 3),
        "median_ms": round(statistics.median(s), 3),
        "mean_ms": round(statistics.mean(s), 3),
        "p95_ms": round(s[p95_idx], 3),
        "max_ms": round(s[-1], 3),
    }


def main() -> None:
    tmp = Path(tempfile.mkdtemp(prefix="ir-paired-ab-"))
    try:
        hpath = tmp / "PairedAB.swift"
        hpath.write_text(HARNESS_SWIFT)
        helper_bin = ROOT / "artifacts/extreme-v2/Iridescence PDF Reader Extreme II.app/Contents/Helpers/IridescenceIndexer"

        stages = [
            ("baseline", "ef4c5da"),
            ("extreme1", "702ac33"),
            ("extreme2", None),
        ]
        bins: dict[str, str] = {}

        for name, rev in stages:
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
            objs: list[str] = []
            if nat_dir and nat_dir.is_dir():
                flags += ["-target", "arm64-apple-macosx26.0", "-Xcc", "-mcpu=apple-m2", "-Xcc", f"-I{nat_dir}/include"]
                for fp in sorted(nat_dir.iterdir()):
                    if fp.suffix == ".c":
                        o = str(sd / "native" / f"{fp.name}.o")
                        subprocess.run(["clang", "-O3", "-mcpu=apple-m2", "-mmacosx-version-min=26.0", "-std=c11", f"-I{nat_dir}/include", "-c", str(fp), "-o", o], check=True)
                        objs.append(o)
                    elif fp.suffix == ".s":
                        o = str(sd / "native" / f"{fp.name}.o")
                        subprocess.run(["clang", "-mmacosx-version-min=26.0", "-c", str(fp), "-o", o], check=True)
                        objs.append(o)
            swift_files = [str(f) for f in sorted(swift_src.glob("*.swift"))]
            out_bin = str(sd / f"Paired_{name}")
            subprocess.run(flags + swift_files + [str(hpath)] + objs + ["-o", out_bin], check=True)
            bins[name] = out_bin

        report: dict = {"helper_used": str(helper_bin), "metrics": {}}
        workloads = [
            ("ocr", 5),
            ("thumb", 5),
            ("cold100", 5),
            ("cold1000", 5),
            ("cold300heavy", 3),
        ]

        stage_names = [s for s, _ in stages]
        for mode, rounds in workloads:
            samples = {s: [] for s in stage_names}
            phys_samples = {s: [] for s in stage_names}
            thermals = set()
            for r in range(rounds):
                order = stage_names if r % 2 == 0 else list(reversed(stage_names))
                for s in order:
                    env = dict(os.environ)
                    if s == "extreme2":
                        env["IRIDESCENCE_INDEXER_PATH"] = str(helper_bin)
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
