# IRIDESCENCE PDF READER EXTREME II — FINAL PHASE II TECHNICAL REPORT

**Date**: 2026-12-15  
**Clone Path**: `/Users/theodeville/Projets/Iridescence-Extreme`  
**Branch**: `experimental/extreme-hardening` (base `ef4c5da`, Phase I `702ac33` / `81d0c6d`, tag `phase2-start`)  
**Original Repo (Untouched Reference)**: `/Users/theodeville/Projets/Iridescence/iridecence-pdf-reader` (`HEAD == b7989c2`, `git status` clean)  
**Target System**: Apple M2 (2022, 4P+4E fanless), `8 GB` Unified Memory, macOS `27.0` (`26A428`), Xcode `27.2` (`27B52`), Swift `6.4.2`, Apple Clang `21.0.0`

---

## 1. Five-Way Performance & Memory Comparison

All offscreen/microbenchmark figures come verbatim from `benchmarks/results/{baseline,swift-opt,native-c-simd,extreme-final,extreme-v2}/extreme_bench.csv`; end-to-end profiles come from `benchmarks/results/phase2/profiles_ae/*.json`; paired same-session `nominal`-thermal checks come from `benchmarks/results/phase2/paired_ab_verified.json`; startup benchmarks come from `launch_bench.csv`. Non-packaged intermediate commits (`Swift Opt`, `C/NEON`) are marked `n/a` where `.app` bundle captures do not exist.

| Metric | Original (`ef4c5da`) | Swift Opt (`2747848`) | C/NEON (`65976fe`) | Extreme I (`702ac33`) | **Extreme II (`HEAD`)** |
|---|---:|---:|---:|---:|---:|
| **Global Performance Score (`Orig=100`, 15x cap)** | 100.00 | 260.87* | 257.61* | 271.30 | **390.19** (`+43.8%` vs E1) |
| **Real-World Score (No Microbenchmarks)** | 100.00 | 176.78* | 179.92* | 173.70 | **304.12** (`+75.1%` vs E1) |
| **Warm First-Window Launch** *(paired)* | 643.64 ms *(P1: 386.94)* | n/a | n/a | *(P1: 247.57 ms, 1.56x)* | **392.82 ms** (`1.64x` P2; `330.6 ms` ready) |
| **Home Page RAM** (`T0` / `T5` close, `mem_lifecycle`) | 5.67 / 43.99 MB | n/a | n/a | 5.70 / 58.03 MB | **5.58 / 13.14 MB** |
| **RAM With 3 Open PDFs + Thumbs** (`T4b`) | 60.00 MB | n/a | n/a | 58.03 MB | **12.99 MB** |
| **Workspace RAM (`Profile C` post-cold, 300 heavy)** | 536.56 MB | 586.72 MB | 514.16 MB | 580.45 MB | **152.03 MB** (`-73.8%` vs E1) |
| **Cold-Index Peak (`mem_lifecycle` / `Profile C`)** | 86.99 / 536.56 MB | n/a / 586.83 MB | n/a / 562.99 MB | 122.30 / 631.60 MB | **37.97 / 181.99 MB** (`-71%` pk) |
| **Post-Cold Indexing RAM (`0s`, GUI)** | 86.99 MB | n/a | n/a | 81.34 MB | **20.41 MB** |
| **RAM After 120s Idle (`extreme2_120s`)** | *(59.09 MB @15s)* | n/a | n/a | *(57.25 MB @15s)* | **11.69 MB** (`13.70 MB` res, `0K` empty small) |
| **Post-Close Allocated Bytes (`DefaultMallocZone`)** | 8,103 KB | n/a | n/a | 34,500 KB (`49.2M` swap) | **1,430 KB** (`1,539K` @120s run) |
| **Heap Fragmentation (`T3` frag / `DefaultZone` virt)** | 25.9 MB (44%) / 89.2M | n/a | n/a | 30.1 MB (47%) / 157.2M | **14.8 MB (`6.0M` @120s) / 65.2M** |
| **Active Allocations (`T3` / `T5` nodes)** | 83,975 / — | n/a | n/a | 10,321 / — | **8,834 / 11,600** |
| **Search Miss (`5,000` docs, warm `ExtremeBench`)** | 395.45 ms | 13.78 ms | 13.26 ms | **0.1153 ms** *(52 FN)* | **0.1292 ms** *(0 FN)* |
| **Search Tail Hit (`5,000` docs)** | 406.50 ms | 26.39 ms | 25.35 ms | **0.1156 ms** | **0.1248 ms** |
| **Unicode Search (`5,000` docs / `école` NFD)** | 4.12 / 7.23 ms | 1.03 / 4.59 ms | 1.41 / 4.97 ms | **0.166 / 1.336 ms** | **0.171 / 1.383 ms** (`0` FN) |
| **Index Cold Build (`1,000` 1p / `300` heavy paired)** | 656.80 / 16,697 ms | 136.28 / 6,838 ms | 144.42 / 7,790 ms | **115.88 / 4,732 ms** | **117.06 / 4,754 ms** (`7.3M` GUI) |
| **Index Warm Reload (`1,000` docs)** | 403.37 ms | 46.89 ms | 36.83 ms | **30.75 ms** | **33.93 ms** |
| **Binary Serialization (`1,000` docs)** | 1.436 ms | 0.156 ms | 0.151 ms | **0.150 ms** | **0.160 ms** |
| **Folder Scan (`1,000` / `10,000` files)** | 245.08 / 2,401.43 ms | 8.85 / 113.86 ms | **1.50** / 11.83 ms | 2.10 / **11.13 ms** | **1.92** / 11.83 ms |
| **Command Palette (`10,000` paths)** | 254.17 ms | 1.084 ms | 1.166 ms | 1.065 ms *(stale bug)* | **1.020 ms** *(bug fixed)* |
| **Thumbnails 120 Rows (`paired nominal`)** | 24.53 ms | *(13.95 ms P1)* | *(12.79 ms P1)* | **11.62 ms** | **11.67 ms** (`2.10x` Base) |
| **Vision OCR `.accurate` (`paired nominal`)** | **68.72 ms** | *(81.94 ms P1)* | *(99.20 ms P1)* | 81.81 ms | 78.12 ms *(unchanged code)* |
| **8 Tabs Open & Switch (`ExtremeBench`)** | 498.54 ms | **453.25 ms** | 584.16 ms | 459.82 ms | **461.46 ms** |
| **Profile B Student Workflow (Tabs/Jumps/Search)** | 1,103.36 ms | 1,011.29 ms | 997.86 ms | 1,756.50 ms | **730.93 ms** (`2.40x` vs E1) |
| **Idle CPU (`3 s` post-E5 endurance)** | n/a | n/a | n/a | *(0.654% pre-fix)* | **0.203%** |
| **Binary `__TEXT` / App Bundle Size** | 884,736 B / 3.2 MB | n/a | n/a | 983,040 B / 3.4 MB | **1,015,808 B (+65K helper) / 3.6 MB** |

---

## 2. Deep-Dive Engineering Root Causes & Resolutions

### 2.1 Phase I Benchmark Validation (`PHASE1_BENCHMARK_VALIDATION.md`)
- Audited Baseline (`ef4c5da`) against `/Users/theodeville/Projets/Iridescence/iridecence-pdf-reader` (`b7989c2`): `0` lines diff in `WorkspaceIndex.swift` and `WorkspaceModel.swift`.
- Found that Phase I's headline `0.115 ms` search miss measured **hot repeat queries** after warmup; fresh-process first cold Unicode miss is `43.19 ms` (`1.21 ms` ASCII), still ~9x faster than Baseline's `395.45 ms`.
- Found that `ui_thumbnail_120rows_main_thread` (`12.03 ms`) measured Main-Thread task dispatch rather than async pixel completion (`26.55 ms` wall-time for `120/120` rows).

### 2.2 The 927 MB Cold-Indexing Anomaly (`MEMORY_REGRESSION_REPORT.md`, `MEMORY_ALLOCATION_PROFILE.md`)
- Controlled reproduction (`300` multi-page PDFs / `8,300` pages) confirmed Extreme I spiked **`+40.6%` higher (`122.30 MB` vs `86.99 MB`)**, expanded `DefaultMallocZone` to `157.1 MB` (`17` empty `Malloc Small` magazines), and leaked **`34,500 KB` (`49.2 MB` swapped)** on Home close.
- **Proven Causes**: (1) `ir_index_clear()` zeroed counts without `free()`-ing `docs`/`pages`/`slab`; (2) `parsePDFEntriesInParallel` materialized all 8,300 pages simultaneously without per-page `autoreleasepool` while `realloc(slab)` + `saveNativeWorkspaceCache` doubled heap buffers; (3) CoreGraphics `PageLayout::getOrderedLayout` allocated `47.3 MB` inside the GUI heap.
- **Resolution (Hybrid Arch A + Arch B)**:
  - **Arch A** (always active, used in-process for batches `< 8` PDFs or `< 4 MB` total payload): streaming `IrStreamWriter` (64 KB stdio buffer), per-page `autoreleasepool`, full `free()` in `ir_index_clear()`, immediate `mmap` reload. Eliminates spawn tax on small batches (`cold100 = 16.02 ms`).
  - **Arch B** (default for batches `>= 8` PDFs AND `>= 4 MB` payload): ephemeral `Contents/Helpers/IridescenceIndexer` subprocess (`4` workers inside isolated heap) streams `IRIDX1`, atomically renames `.bin`, and `exit(0)`s immediately. Parent maps `.bin` zero-copy read-only, capping GUI parse footprint at **`7.3–7.7 MB`** and overall peak at **`37.97 MB`** (`11.69 MB` @ 120s idle, `1,430 KB` post-close).

### 2.3 Cold-Indexing Tuning & OCR/Thumbnail Parity (`benchmarks/run_paired_ab.py`)
- Initial Phase II helper settings (`toParse >= 8` + `WORKERS=2`) slowed `cold100` (`78 ms` vs `15 ms` E1) and `cold300heavy` (`8.69 s` vs `5.15 s` E1).
- Gating helper spawn on `totalBytes >= 4 MB` and raising helper concurrency to `4` workers restored full parity (`cold100 = 16.02 ms`, `cold1000 = 117.06 ms`, `cold300heavy = 4,754.08 ms` vs `4,731.64 ms` E1) while preserving `-90.9%` GUI footprint (`7.33 MB` vs `80.52 MB`) and **`+1.5%` thermal drift**.
- Paired alternating `nominal`-thermal runs confirmed `OCRService.swift` (`0` code lines changed; `78.12 ms` vs `81.81 ms` E1) and `PDFPageThumbnailController` (`11.67 ms` vs `11.62 ms` E1 / `24.53 ms` Base) suffered zero code regression; apparent single-run `ExtremeBench` `134.7 ms` / `23.1 ms` spikes were thermal/framework jitter across separate sessions.

### 2.4 Endurance Memory Fix & Residual `+424.6 MB` Proof (`LONG_RUNNING_STABILITY_REPORT.md`)
- Pre-fix `StressEndurance` (`100` PDF opens, `150` tab switches, `250` jumps, `100` zooms across 5 epochs) leaked `+3,432.63 MB` (`4,580.43 MB` peak).
- Micro-ablation isolated two `AppDelegate` triggers: (1) `autoScales=true` immediately overwritten by `scaleFactor=...` on the same turn leaked `+155 MB / 10 switches`; (2) `PDFView.go(to: PDFPage)` leaked `+16–19 MB/call` even on page-0 no-ops.
- Fixing both via `TabSession.usesAutoScale`, guarded display/zoom helpers, and `PDFView.navigateCleanly(to:forceAlign:)` cut 5-epoch growth by **-87.6% (`+424.63 MB`)**, peak by **-84.6% (`703.35 MB`)**, cumulative CPU by **-42.7% (`12.29 s`)**, and idle CPU to **`0.203%`**.
- `Decomp420` + a standalone 20-line bare `PDFView` test (`pv.document=nil; layoutDocumentView(); CATransaction.flush(); isHidden`) proved the remaining `+61 MB / 10-doc cycle` (`~1.4 MB/jump` in `PDFDestination`) resides strictly inside Apple `macOS 27.0 PDFKit` tile caches, while Iridescence components (`WorkspaceIndex` `+0.13 MB`, `OCRService` `+1.18 MB`, `PDFDocument` `liveDocs = 0/20`) leak nothing.

---

## 3. Quality, Security, Fuzzing & Visual QA Scorecard

| Verification Pillar | Count / Coverage | Findings / Verdict |
|---|---:|---|
| **XCTest Suite (`swift test`)** | **58 / 58 tests** | **0 failures** (`ExtremeEngineTests`, `Phase2HardeningTests`, `PDFOriginalSaveTests`, `IridescenceTests`, `HomeScreenLayoutTests`, `WorkspaceHeaderTests`) |
| **Sanitizers (TSan + ASan + UBSan)** | 6 TSan + 5 ASan + C/ASM fuzz | **0 data races, 0 UAF, 0 OOB, 0 UB** |
| **Fuzzing & ASM Guard Pages** | **50,000** `IRIDX1` + **17,000+** `PROT_NONE` calls | **0 crashes / 0 hangs** across all byte truncations & invalid UTF-8 (`FUZZING_REPORT.md`) |
| **Unicode Differential Oracle** | **432** query/scope combinations | **52 false negatives found & fixed** -> **`0` FN, `0` FP** (`SEARCH_CORRECTNESS_REPORT.md`) |
| **Static Analysis (`clang --analyze`)** | Full `IridescenceNativeCore` C11 | Fixed `ir_fs_scan.c` OOM partial leak & dead store -> **0 warnings** (`NATIVE_SECURITY_AUDIT.md`) |
| **ARM64 Assembly ABI Audit** | All `463` lines `iridx_neon_arm64.s` | Zero `x18` touch, leaf ABI compliant, scalar fallback checked (`ASSEMBLY_ABI_AUDIT.md`) |
| **Cache Crash Consistency** | `test_cache_integrity.swift` | Atomic `.tmp`->`rename()`, malformed index recovery (`CACHE_INTEGRITY_REPORT.md`) |
| **PDF & Annotations Integrity** | `PDFOriginalSaveTests` + `Phase2HardeningTests` | Highlight/Underline/Strikeout/Note + Save/SaveAs/Export intact, symlinks/MASTER blocked (`PDF_DATA_INTEGRITY_REPORT.md`) |
| **Same-Session Visual QA** | **31 screens** (`Baseline` / `E1` / `E2`) | **15/31** byte-identical to Baseline, **20/31** to Extreme I, **0 layout failures** (`VISUAL_QA_REPORT.md`) |
| **Full Gate (`./scripts/verify.sh`)** | SPM build + 58 tests + Release bundle | **Exit `0`** (`All verification gates passed successfully!`) |

### Bugs Found & Fixed
1. `P0` Cold-indexing memory spike (`ir_index_clear` missing `free()`, `ownedBuffers`/`realloc` fragmentation, in-proc `PageLayout` `47.3 MB`).
2. `P0` `52` Unicode Bloom ligature false negatives (`ẞ`, `ﬁ`, `ﬀ`, `ﬁa`).
3. `P0` `autoScales`→`scaleFactor` same-turn double-flip leak (`+155 MB / 10 switches`).
4. `P0` `PDFView.go(to: PDFPage)` redundant `IOSurface` retention (`+16–19 MB/call`) + scroll-offset regression fixed by `forceAlign: documentChanged`.
5. `P1` `CommandPaletteController` `PaletteFileIndexCache` interior path-mutation staleness.
6. `P1` `ir_fs_scan.c` OOM partial `calloc` leak and dead store.

### Rejected Experiments (`REJECTED_EXPERIMENTS.md` & Track 4)
1. **`recyclePDFView()` (replacing `PDFView` per tab close/switch)**: Weak-ref probing (`Probe3`) proved macOS 27 `PDFView` never deallocates once given a document (`liveViews = 40/40`), causing `+5,254 MB` drift and `132` threads vs `+424 MB` and `40` threads when reusing one `PDFView`. **Reverted**.
2. **XPC Daemon Service (Arch C)**: `launchd` retains idle XPC daemons in RAM and adds plist/registration complexity vs ephemeral `Process` (`IridescenceIndexer`) that returns 100% RAM immediately on `exit(0)`. **Rejected**.
3. **`malloc_zone_pressure_relief(NULL, 0)` on Arch A**: Regressed Cycle #2 peak (`75.59 MB` vs `22.24 MB`) while helper isolation eliminated the fragmentation root cause. **Avoided in hot path**.
4. **Bloom 512-bit / 1024-bit**: Slower scan (`0.072–0.080 ms` vs `0.055 ms`) and 2x–4x larger RAM than cache-line-aligned `256`-bit Bloom (`0.043%` FPR). **Rejected**.

---

## 4. Residual Risks & Explicit Unverified Limitations

- **Verified Facts Only**: No performance, security, or endurance claim is extrapolated beyond executed tool runs.
- **macOS 27 `PDFKit` Internal Floor (Verified Non-App Residual)**: Apple's `PDFView` retains ~`1.4 MB / cross-page jump` inside internal `PDFPageLayerTile` structures on macOS `27.0`; un-flushable via public `PDFKit`/`CoreAnimation` APIs.
- **Unmeasurable Without Elevated Privileges**: `powermetrics` hardware wattage (mW) requires `sudo`; energy & thermal conclusions rely on measured cumulative CPU time (`cpu_delta_s`, `-42.7%` in endurance), `ProcessInfo.thermalState`, and multi-round thermal drift (`+1.5%` at 4 workers).
- **Duration Limit**: Executed 5 accelerated endurance epochs (~`1,700` ops) + `120 s` idle telemetry rather than a 30–60 minute real-time idle soak.
- **Intermediate Stage Gaps**: `Swift Opt` and `C/NEON` historical commits do not have packaged `.app` launch/120s-vmmap captures; `Global Performance Score` renormalizes weights transparently where startup was omitted.

---

## 5. Rollback Procedure & Deliverable Absolute Paths

### Rollback Commands (Inside `/Users/theodeville/Projets/Iridescence-Extreme`)
- Revert to **Extreme I**: `git checkout phase2-start` (or run `/Users/theodeville/Projets/Iridescence-Extreme/artifacts/extreme/Iridescence PDF Reader Extreme.app`)
- Revert to **Original Baseline**: `git checkout baseline-ref` (or run `/Users/theodeville/Projets/Iridescence-Extreme/artifacts/baseline/Iridescence PDF Reader Baseline.app`)

### Key Absolute Paths
- **Experimental Clone**: `/Users/theodeville/Projets/Iridescence-Extreme`
- **Baseline App**: `/Users/theodeville/Projets/Iridescence-Extreme/artifacts/baseline/Iridescence PDF Reader Baseline.app`
- **Extreme I App**: `/Users/theodeville/Projets/Iridescence-Extreme/artifacts/extreme/Iridescence PDF Reader Extreme.app`
- **Extreme II App (Final Delivery)**: `/Users/theodeville/Projets/Iridescence-Extreme/artifacts/extreme-v2/Iridescence PDF Reader Extreme II.app`
- **Extreme II dSYM**: `/Users/theodeville/Projets/Iridescence-Extreme/artifacts/extreme-v2/Iridescence.dSYM`
- **Global Score JSON & Paired A/B**: `/Users/theodeville/Projets/Iridescence-Extreme/benchmarks/results/phase2/global_score.json`, `/Users/theodeville/Projets/Iridescence-Extreme/benchmarks/results/phase2/paired_ab_verified.json`
- **5-Way Profiles A–E**: `/Users/theodeville/Projets/Iridescence-Extreme/benchmarks/results/phase2/profiles_ae/`
- **Phase II Scripts**: [`build_extreme_v2.sh`](file:///Users/theodeville/Projets/Iridescence-Extreme/build_extreme_v2.sh), [`benchmarks/run_paired_ab.py`](file:///Users/theodeville/Projets/Iridescence-Extreme/benchmarks/run_paired_ab.py), [`benchmarks/compute_global_score.py`](file:///Users/theodeville/Projets/Iridescence-Extreme/benchmarks/compute_global_score.py), [`benchmarks/stress_endurance.swift`](file:///Users/theodeville/Projets/Iridescence-Extreme/benchmarks/stress_endurance.swift), [`qa/extreme-visual-qa/run_same_session_vqa.sh`](file:///Users/theodeville/Projets/Iridescence-Extreme/qa/extreme-visual-qa/run_same_session_vqa.sh)
- **All Phase II Reports** (in `/Users/theodeville/Projets/Iridescence-Extreme/`): `PHASE2_EXECUTIVE_SUMMARY.md`, `FINAL_PHASE2_REPORT.md`, `PHASE1_BENCHMARK_VALIDATION.md`, `MEMORY_REGRESSION_REPORT.md`, `MEMORY_ALLOCATION_PROFILE.md`, `MEMORY_LIFECYCLE_REPORT.md`, `SEARCH_CORRECTNESS_REPORT.md`, `UNICODE_DIFFERENTIAL_TESTS.md`, `NATIVE_SECURITY_AUDIT.md`, `ASSEMBLY_ABI_AUDIT.md`, `FUZZING_REPORT.md`, `CACHE_INTEGRITY_REPORT.md`, `CONCURRENCY_AUDIT.md`, `LONG_RUNNING_STABILITY_REPORT.md`, `RESOURCE_LEAK_REPORT.md`, `PDF_DATA_INTEGRITY_REPORT.md`, `FILESYSTEM_COMPATIBILITY_REPORT.md`, `ICLOUD_REGRESSION_REPORT.md`, `ENERGY_EFFICIENCY_REPORT.md`, `THERMAL_SCALING_REPORT.md`, `GLOBAL_PERFORMANCE_SCORE.md`, `VISUAL_QA_REPORT.md`
