# PHASE III TASKS — Iridescence PDF Reader Extreme III

## P0 — Blocking & Foundational
- [x] **1.1** Verify repo (`e0d3109`), create `phase3-start` tag & `experimental/extreme-adaptive-efficiency` branch, record baseline checksums.
- [x] **1.2** Create `PHASE3_HANDOFF.md` (<2,000 words) and `PHASE3_TASKS.md`.
- [x] **1.3** Create 17 Phase III skills in `.agents/skills/`.
- [x] **1.4** Snapshot host environment (`environment_baseline.json`), run `swift test` (58/58), reproduce Extreme II Profiles A–E, 5-epoch endurance, and native microbench.
- [x] **2.1** Apple Silicon ISA portability & macOS 26+ static compatibility audit (`otool -tV` disassembly scan, `-mcpu=apple-m1` vs `-mtune=apple-m2` vs `-mcpu=apple-m2` A/B, `LC_BUILD_VERSION`, private symbol audit).
- [x] **2.2** Deep PDFKit, IOSurface, and Mach-port investigation (`PDFView.go` vs `PDFDestination` vs `CGRect` vs `NSScrollView`, `leaks --referenceTree`/`heap`, `PDFPageLayerTile` plateau vs unbounded growth, public purge mechanisms).
- [x] **2.3** Hybrid renderer A–E feasibility prototypes (A: PDFKit Opt, B: CoreGraphics, C: Metal `MTLTexture`, D: Virtualized prefetch/cancellation, E: Helper isolation cost sweep).
- [x] **2.4** OCR pipeline breakdown (`CGContext`/`makeImage`/`CVPixelBuffer`/scale) & idle CPU/wakeups probe (`top`, `sample`, polling audit).
- [x] **6.x** Security audit (ASan, UBSan, TSan, Clang Static Analyzer, coverage-guided/50k+ fuzzing, path/symlink/TOCTOU/helper IPC/corruption/entitlements).

## P1 — Core Architecture, Memory, Fluidity, Energy, Thermal & Endurance
- [x] **3.1** `HardwareCapabilities` (cached static hardware/CPU/GPU/system capabilities + dynamic thermal/memory-pressure/power/Low-Power-Mode state).
- [x] **3.2** `AdaptiveResourcePolicy` (dynamic budgets across 8–64+ GB unified memory, worker counts, thumbnail/doc caches, OCR parallelism, prefetch, speculative throttling).
- [x] **3.3** Adaptive memory & PDFKit/TabBarView lifecycle implementation (TabBarView pill reuse `-88.2%` ports, protected active doc eviction, thumbnail reusable scratch + visibility skip, `lastSavedReadingPositions` dedup).
- [x] **4.1** UI fluidity & frame pacing instrumentation (`OSSignposter`, `xctrace` Time Profiler, p50/p95/p99 scroll/zoom/tab/palette/window resize, 60Hz/ProMotion hitches).
- [x] **4.2** Energy efficiency & idle CPU (<0.1% idle on Home `0.0%` and steady-state Reader `0.031%` after macOS ANE pass; `usleep` polling eliminated).
- [x] **4.3** Thermal adaptation policy (`ProcessInfo.thermalState`, memory pressure, power source, Low Power Mode, interactive priority protection).
- [x] **4.4** Reproducible long-duration endurance harness (CLI-parameterized `300s`..`28800s` with `2048 MB` safety guard; executed 5m Reading, 5m Student Realistic, 5m Idle Soak + 2048MB-tripped accelerated stress/student probes). [Multi-hour 15m–8h physical runs left to user CLI execution]
- [x] **5.3** Visual QA across Original, Extreme I, Extreme II, Extreme III (31 screens Light/Dark/Liquid Glass/all views/layout checks, `31/31` `dim_match: True`, normalized defaults).

## P2 — Indexing, OCR, Compiler, Native & Storage Optimizations
- [x] **4.5** Adaptive workspace indexing (event-driven helper IPC, dynamic thresholds/workers, thermal batch pause, iCloud placeholder safety).
- [x] **4.6** OCR optimization (`60.41ms` paired Extreme III `.app` vs `64.43ms` Extreme II / `63.67ms` Baseline; strict `.accurate` parity verified across EN/FR/scanned pages).
- [x] **4.7** Compiler optimizations (`-O`, WMO, `LLVM_LTO=NO/YES_THIN/YES` compared, PGO evaluated & rejected on variance, dSYM preserved, `-mcpu=apple-m1`).
- [x] **4.8** C, NEON, ARM64 ASM & Accelerate review (`ir_is_ascii_fast` hybrid dispatch, `-mcpu=apple-m1` parity, 100k fuzz + 8,198 guard-page checks).
- [x] **4.9** Storage & disk I/O optimization (128 KB stream buffer, mmap index search, atomic save/cache integrity tests, no durability bypass).

## P3 — Competitor Benchmarks, Scoring, Packaging & Final Reports
- [x] **5.1** Competitor benchmarks (Apple Preview vs Baseline vs Extreme II vs Extreme III across `100p`/`500p`/`2500p`; Skim/PDF Expert/Acrobat unavailable/uninstalled).
- [x] **5.2** Reproducible Global Score (`415.11` capped 15x, `340.75` real-world no microbench) + Phase III Daily Efficiency Score (`196.44` vs Extreme II=100) + 5 SVG charts.
- [x] **5.4** Build & verify `artifacts/extreme-v3/Iridescence PDF Reader Extreme III.app` (`com.iridecence.pdfreader.extreme3`, `iridescence-reader-extreme3`), `Iridescence.dSYM`, `scripts/rollback.sh`, verify original (`b7989c2`) & prior bundles intact.
- [x] **5.5** Deliver all 20 Phase III reports + Final Gate verification (`4074acc` + final docs commit).
