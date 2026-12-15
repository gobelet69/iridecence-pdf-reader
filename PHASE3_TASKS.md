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
- [ ] **6.x** Security audit (ASan, UBSan, TSan, Clang Static Analyzer, coverage-guided/50k+ fuzzing, path/symlink/TOCTOU/helper IPC/corruption/entitlements).

## P1 — Core Architecture, Memory, Fluidity, Energy, Thermal & Endurance
- [x] **3.1** `HardwareCapabilities` (cached static hardware/CPU/GPU/system capabilities + dynamic thermal/memory-pressure/power/Low-Power-Mode state).
- [x] **3.2** `AdaptiveResourcePolicy` (dynamic budgets across 8–64+ GB unified memory, worker counts, thumbnail/doc caches, OCR parallelism, prefetch, speculative throttling).
- [x] **3.3** Adaptive memory & PDFKit/TabBarView lifecycle implementation (TabBarView pill reuse `-88.2%` ports, protected active doc eviction, thumbnail reusable scratch + visibility skip, `lastSavedReadingPositions` dedup).
- [ ] **4.1** UI fluidity & frame pacing instrumentation (`OSSignposter`, `xctrace`/Time Profiler/Core Animation/System Trace, p50/p95/p99 scroll/zoom/tab/palette/window resize).
- [ ] **4.2** Energy efficiency & idle CPU (<0.1% idle, eliminate remaining wakeups, measure CPU/GPU/wakeups/disk/swap/energy).
- [x] **4.3** Thermal adaptation policy (`ProcessInfo.thermalState`, memory pressure, power source, Low Power Mode, interactive priority protection).
- [ ] **4.4** Reproducible long-duration endurance harness (5m, 15m, 30m, 1h, 4h, 8h with safety guards; Reading, Student, Stress, Idle Soak scenarios).
- [ ] **5.3** Visual QA across Original, Extreme I, Extreme II, Extreme III (Light/Dark/Liquid Glass/all views, zero regressions).

## P2 — Indexing, OCR, Compiler, Native & Storage Optimizations
- [x] **4.5** Adaptive workspace indexing (event-driven helper IPC, dynamic thresholds/workers, thermal batch pause, iCloud placeholder safety).
- [x] **4.6** OCR optimization (`59.12ms` paired median vs `64.15ms` Extreme II, strict `.accurate` parity verified across EN/FR/scanned pages).
- [ ] **4.7** Compiler optimizations (`-O`, WMO, ThinLTO vs Full LTO, PGO feasibility/reproducibility, dead code stripping, binary size/startup/security/dSYM).
- [ ] **4.8** C, NEON, ARM64 ASM & Accelerate review (branch mispredictions, alignment, Swift/C bridge overhead, differential + guard-page tests).
- [ ] **4.9** Storage & disk I/O optimization (syscalls, mmap, APFS metadata, atomic persistence, I/O amplification, durability preserved).

## P3 — Competitor Benchmarks, Scoring, Packaging & Final Reports
- [ ] **5.1** Competitor benchmarks (Apple Preview, Adobe Acrobat DC if usable non-intrusively; identical PDFs/operations).
- [ ] **5.2** Reproducible Global Score (historical methodology) + Secondary Daily Efficiency Score + charts.
- [ ] **5.4** Build & verify `artifacts/extreme-v3/Iridescence PDF Reader Extreme III.app` (`com.iridecence.pdfreader.extreme3`, `iridescence-reader-extreme3`), dSYM, rollback script, verify original & prior bundles intact.
- [ ] **5.5** Deliver all 20 Phase III reports + Final Gate verification.
