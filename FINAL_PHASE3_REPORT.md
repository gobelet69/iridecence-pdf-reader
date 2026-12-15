# Final Phase III Report — Iridescence PDF Reader Extreme III

**Version**: `Iridescence PDF Reader Extreme III.app` (`com.iridecence.pdfreader.extreme3`, `v3.0.0-extreme3`, scheme `iridescence-reader-extreme3`)  
**Repository / Branch**: `/Users/theodeville/Projets/Iridescence-Extreme` (`experimental/extreme-adaptive-efficiency`)  
**Host Test Environment**: MacBook Air `Apple M2` (`4P + 4E`, 8 GB Unified Memory, passive cooling, `macOS 27.0 Build 26A428`, Xcode `27.3`, SDK `27.3`, Swift `6.4.4`, Clang `21.0.0`)  
**Charts**:
- [global_scores_comparison.svg](file:///Users/theodeville/Projets/Iridescence-Extreme/benchmarks/results/phase3/charts/global_scores_comparison.svg)
- [memory_and_endurance.svg](file:///Users/theodeville/Projets/Iridescence-Extreme/benchmarks/results/phase3/charts/memory_and_endurance.svg)
- [ui_fluidity_p95.svg](file:///Users/theodeville/Projets/Iridescence-Extreme/benchmarks/results/phase3/charts/ui_fluidity_p95.svg)
- [ocr_and_indexing.svg](file:///Users/theodeville/Projets/Iridescence-Extreme/benchmarks/results/phase3/charts/ocr_and_indexing.svg)
- [endurance_5m_timeline.svg](file:///Users/theodeville/Projets/Iridescence-Extreme/benchmarks/results/phase3/charts/endurance_5m_timeline.svg)

---

## 1. End-to-End 6-Stage Evolution Table

All historical numbers below come verbatim from `benchmarks/results/{baseline,swift-opt,native-c-simd,extreme-final,extreme-v2,extreme-v3}/extreme_bench.csv`, `benchmarks/results/phase2/profiles_ae/*.json`, `benchmarks/results/phase3/*.json`, and Phase II/III logs.

| Metric | Original | Swift Opt | C/NEON | Extreme I | Extreme II | **Extreme III** | Gain (E3 vs E2 / Orig) | Conditions & Variability |
|---|---:|---:|---:|---:|---:|---:|---|---|
| **Primary Global Score (Capped 15x)** | `100.00` | `260.87` | `257.61` | `272.90` | `391.99` | **`415.11`** | **`+5.9%`** / **`4.15x`** | `compute_global_score_p3.py` exact P2 weights |
| **Primary Global Score (Uncapped)** | `100.00` | `367.17` | `457.67` | `578.98` | `862.90` | **`880.90`** | **`+2.1%`** / **`8.81x`** | Uncapped geometric ratios |
| **Real-World Score (No Microbench)** | `100.00` | `176.78` | `179.92` | `174.64` | `305.49` | **`340.75`** | **`+11.5%`** / **`3.41x`** | Profiles + UI + Launch + OCR |
| **Daily Efficiency Score (E2=100)** | — | — | — | — | `100.00` | **`196.44`** | **`+96.4%`** vs E2 | Student/RAM/p95/p99/ports/drift/idle/OCR |
| **Workspace Post-Cold RAM (`Prof C`)** | `536.56 MB` | `586.72 MB` | `514.16 MB` | `580.45 MB` | `152.03 MB` *(P3 base `148.08`)* | **`136.24 MB`** | **`-8.0%`** (P3 base) / **`-74.6%`** | 3-run median (`133.99–139.42 MB`) |
| **Workspace Peak RAM (`Prof C`)** | `536.56 MB` | `586.83 MB` | `562.99 MB` | `631.60 MB` | `181.99 MB` *(P3 base `167.27`)* | **`160.22 MB`** | **`-4.2%`** (P3 base) / **`-70.1%`** | 3-run median (`156.05–172.80 MB`) |
| **Home Recovery Phys (`Prof D`)** | `677.19 MB` | `490.64 MB` | `532.50 MB` | `598.92 MB` | `170.80 MB` *(P3 base `167.03`)* | **`156.33 MB`** | **`-6.4%`** (P3 base) / **`-76.9%`** | 3-run median (`153.58–158.94 MB`) |
| **Student Workflow (`Prof B`)** | `1,103.36 ms` | `1,011.29 ms` | `997.86 ms` | `1,756.50 ms` | `730.93 ms` *(P3 base `1,048.57`)* | **`306.16 ms`** | **`3.42x`** (P3 base) / **`3.60x`** | 3-run median (`304.26–604.19 ms`) |
| **Profile A Simple Read** | `29.72 ms` | `33.88 ms` | `54.53 ms` | `29.81 ms` | `23.07 ms` *(P3 base `43.95`)* | **`24.30 ms`** | **`-44.7%`** (P3 base) / `-18.3%` | 3-run median (`22.42–31.12 ms`) |
| **Profile D Sustained Reuse** | `187,203.7 ms` | `2,572.0 ms` | `481.4 ms` | `474.8 ms` | `419.57 ms` *(P3 base `537.53`)* | **`416.60 ms`** | **`-22.5%`** (P3 base) / **`449x`** | 3-run median (`408.58–424.53 ms`) |
| **Index Cold 1000 PDFs** (`extreme_bench`) | `734.83 ms` | `136.28 ms` | `144.42 ms` | `103.81 ms` | `256.53 ms` | **`113.40 ms`** | **`-55.8%`** vs E2 / **`6.48x`** | Unpaired CSV median (`p95=117.20 ms`) |
| **Search Miss 5000 Docs** (`extreme_bench`) | `395.45 ms` | `13.78 ms` | `13.26 ms` | `0.115 ms` | `0.129 ms` | **`0.122 ms`** | **`-5.8%`** / **`3,249x`** | `0` FN across 432 diff checks |
| **Palette Query 10k Paths** | `254.17 ms` | `1.084 ms` | `1.166 ms` | `1.065 ms` | `1.020 ms` | `1.067 ms` | Parity (`238x` vs Orig) | `p95=3.14 ms` |
| **App 8-Tab Open+Switch** (`extreme_bench`) | `498.54 ms` / `401.6 MB` | `453.25 ms` / `409.2 MB` | `584.16 ms` / `430.8 MB` | `459.82 ms` / `490.0 MB` | `461.46 ms` / `192.8 MB` | **`396.88 ms` / `177.5 MB`** | **`-14.0%` / `-7.9%`** vs E2 | Offscreen UI integration |
| **Launch First Window (Fresh / Warm)** | `433.36 / 442.97 ms` *(P3 Base)* | — | — | `262.66 / 247.57 ms` | `480.01 / 392.82 ms` | **`333.18 / 316.25 ms`** | **`-30.6% / -19.5%`** vs E2 | 5-run medians (`launch_bench_v3`) |
| **Paired OCR (`text_100p` p0)** | `63.67 ms` (`Base`) | — | — | `64.55 ms` | `64.43 ms` | **`60.41 ms`** | **`-6.2%`** vs E2 / **`-5.1%`** Base | Exact `143` chars match; `45.31 MB` |
| **Tab Switch `p50 / p95` & 120Hz Hitches** | — | — | — | — | `9.36 / 14.23 ms` (`60/60`) | **`3.43 / 8.05 ms` (`3/60`)** | **`-63.4% p50` / `-95% hitches`** | `N=60` (`fluidity_p95_p99.json`) |
| **Window Resize `p50 / p99`** | — | — | — | — | `11.31 / 32.01 ms` | **`8.60 / 21.60 ms`** | **`-24.0% / -32.5%`** | `N=20` |
| **5-Epoch Endurance Drift (`E1->E5`)** | — | — | — | — | `+426.73 MB` (`714.8 MB` peak) | **`+327.75 MB` (`586.7 MB` peak)** | **`-23.2%` drift / `-17.9%` peak** | Remaining growth = `PDFKit` tiles |
| **5-Epoch Mach Ports Delta** | — | — | — | — | `+1,076` (`261->1337`) | **`+286`** (`271->557`) | **`-73.4%`** (`open_switch_close`: **`-88.2%`**) | Verified in `stress_endurance_stage3.log` |
| **Live Idle CPU & Footprint — Home** | — | — | — | — | `0.0%–0.4%`, `33 MB`, `293p` | **`0.0%`, `27 MB`, `217p`, `16 csw/30s`** | **`-18%` RAM / `-82%` wakeups** | 30s `top` + `footprint` |
| **Reader Idle Soak (5m / Steady CPU)** | — | — | — | — | `2.904%` (post-E5) | **`0.031%` steady (`82.50 MB` plateau)** | **`-82.1%`** post-E5 (`0.521%`) | `idle_soak_5m.csv` (`76..300s`) |
| **Adaptive Helper `heavy_300` Phys** | — | — | — | — | `98.64–108.92 MB` (`fixed8`) | **`60.56–65.28 MB` (`4w`)** | **`-39%` helper RAM** | `+1.3%` drift across 3 rounds |

---

## 2. Diagnostic Summary: Gains, Rejections & System Limits

- **What Genuinely Improved**:
  - `HardwareCapabilities` + `AdaptiveResourcePolicy` scaling across `8–64+ GB` Apple Silicon, thermal state, memory pressure, and battery/Low Power Mode.
  - `TabBarView` pill pooling + cached symbols (`-88.2%` Mach ports on `open_switch_close`, `-95%` ProMotion tab-switch hitches).
  - Event-driven helper IPC (`DispatchSemaphore` + `terminationHandler`, zero polling wakeups), Home idle `0.0%` CPU / `27 MB`, Reader 5m soak `0.031%` steady CPU.
  - Grayscale `OneComponent8` `CVPixelBuffer` OCR (`60.41 ms`, `4x` less pixel memory, `100%` text fidelity).
  - Portable `-mcpu=apple-m1` ISA with Full LTO + preserved dSYM (`0` post-M1 instructions).
- **What Was Rejected**: Metal full-page blit (`Arch C`), full CoreGraphics canvas replacement (`Arch B`), `v5_cgpdf_zerocopy` OCR, 8-worker default on 8 GB M2, NativeCore PGO, destructive `PDFView` teardown.
- **What Depends on `PDFKit` / macOS**:
  - Continuous reading `1.2–1.6 GB` `IOSurface (NONVOL)` page-tile retention (`vmmap` verified in `student_vmmap_35s.txt`) inside macOS `27.0` `PDFView` (`bare_pdfview` grew `+393.58 MB` alone).
  - `PDFPageAnalyzerV2` delayed Vision/ANE background scan (`26 MB` neural peak) during the first `20–45s` of opening a PDF before Reader settles to `0.031%` CPU.
- **What Could Not Be Physically Tested**:
  - Runtime behavior on **macOS 26.0** (verified statically via `minos 26.0`, host is macOS `27.0`), **M1 / M3 / M4 / M5+** hardware, **root-only `powermetrics` watts**, and **15m–8h multi-hour soaks** (CLI harness ready).

---

## 3. Rollback Procedure
`scripts/rollback.sh <target>` cleanly swaps back without rebuilding:
- `./scripts/rollback.sh extreme-v2` (restores Extreme II)
- `./scripts/rollback.sh extreme` (restores Extreme I)
- `./scripts/rollback.sh baseline` (restores Baseline)
Original repository `/Users/theodeville/Projets/Iridescence/iridecence-pdf-reader` (`b7989c2`) and all prior `.app` bundles remain SHA-256 identical.

---

## 4. Section 34 Final Verification Gate

| Gate Criterion | Verification Evidence | Status |
|---|---|---|
| Compiles cleanly (`Release`, SwiftPM + Xcode) | `xcodebuild Release`, `./build_extreme_v3.sh`, `./scripts/verify.sh` | **PASS** |
| Launches & executes GUI/CLI flows | 31 Visual QA screens + Competitor + Endurance live app launches | **PASS** |
| Thin `arm64` native architecture | `lipo -info` (`Iridescence` & `IridescenceIndexer`) | **PASS** |
| Deployment target `macOS 26.0` | `otool -l` (`minos 26.0` on app & helper) | **PASS** |
| Zero unguarded post-M1 instructions | `phase3_isa_audit` / `extreme3_bundle_audit.txt` (`0` post-M1 insns) | **PASS** |
| Essential Swift tests pass | `swift test --scratch-path /tmp/iridescence-p3-test` (`63/63`) | **PASS** |
| Differential & Unicode search fidelity | `432` differential checks + `Phase2HardeningTests` (`0` FN / `0` FP) | **PASS** |
| Security checks (ASan, UBSan, TSan, Analyzer, Fuzz) | `16/16` ASan, `11/11` TSan, `100k+50k` fuzz, `8,198` guard pages, `0` analyzer defects, `CACHE_INTEGRITY_ALL_TESTS: PASS` | **PASS** |
| Visual parity preserved | Normalized 4-way Visual QA `31/31` `dim_match: True`, `0` regressions | **PASS** |
| Reproducible performance & charts | CSV/JSON logs in `benchmarks/results/phase3/` + 5 SVG charts | **PASS** |
| Original & prior artifacts intact | SHA-256 checksum match vs `artifact_checksums_start.txt`; orig repo `b7989c2` clean | **PASS** |
