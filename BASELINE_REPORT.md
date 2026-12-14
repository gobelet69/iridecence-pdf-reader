# Iridescence PDF Reader — Scientific Baseline Report

**Baseline Reference SHA**: `ef4c5da36bfac7cee4467447214e129e20a7eb70` (`tag: baseline-ref`)  
**Clone Location**: `/Users/theodeville/Projets/Iridescence-Extreme`  
**Baseline App Bundle**: `/Users/theodeville/Projets/Iridescence-Extreme/artifacts/baseline/Iridescence PDF Reader Baseline.app`

---

## 1. Environment & Confounding Controls

| Parameter | Measured Value |
| :--- | :--- |
| **Machine / CPU** | Apple M2 (8 cores: 4 Performance + 4 Efficiency), ARM64 T8112 |
| **Caches & Page Size** | L1i 128 KB, L1d 64 KB, L2 4 MB, VM Page Size `16,384` bytes (16 KB) |
| **Physical RAM** | `8,589,934,592` bytes (8.00 GB Unified Memory) |
| **OS Version** | macOS 27.0 (`26A428`), Darwin Kernel `27.0.0` |
| **Toolchain** | Swift `6.4.2`, Apple Clang `21.0.0`, Xcode `27.2` (`27B52`) |
| **Power & Thermal** | AC Power (`53%`, charging), Zero thermal/CPU throttling warnings |
| **Memory Pressure** | System free pages: `3,982`; active: `69,305`; inactive: `61,862` |
| **Binary Size (Release `arm64`)** | `1,856,752` bytes (`__TEXT` `884,736` B, `__DATA` `98,304` B) |
| **Unit/Integration Tests** | `swift test` — **47 tests, 0 failures** (`7.294s`) |
| **Visual QA (Baseline)** | 31 PNG captures in `qa/extreme-visual-qa/baseline/`, `window-layout.json` `failures: []` |

---

## 2. Existing `perf/phase2/run.sh` Baseline (3 Repetitions)

Raw logs stored in `benchmarks/results/baseline/phase2_*.log`.

| Mode & Stage | Rep 1 | Rep 2 | Rep 3 | Median | Footprint / RSS (Rep 1) |
| :--- | ---: | ---: | ---: | ---: | :--- |
| `index` / `cold_build` (2902 docs) | 1748.10 ms | 1807.13 ms | 1741.15 ms | **1748.10 ms** | Phys `48.8 MB`, RSS `65.2 MB` |
| `index` / `warm_cache` | 638.31 ms | 768.68 ms | 715.91 ms | **715.91 ms** | Phys `71.4 MB`, RSS `81.3 MB` |
| `index` / `search_hits_x8` | 9.85 ms | 11.58 ms | 11.60 ms | **11.58 ms** | Phys `71.4 MB` |
| `index` / `search_misses_x8` | 263.54 ms | 319.33 ms | 291.86 ms | **291.86 ms** | Phys `71.4 MB`, RSS `77.0 MB` |
| `index` / `one_update` | 638.54 ms | 776.95 ms | 724.58 ms | **724.58 ms** | Phys `97.1 MB`, RSS `99.1 MB` |
| `index` / `switch_back` | 626.57 ms | 712.21 ms | 711.48 ms | **711.48 ms** | Phys `122.9 MB`, RSS `119.7 MB` |
| `serialize` / `serialize_80mb` | 9.87 ms | 9.61 ms | 9.12 ms | **9.61 ms** | Phys `88.0 MB`, RSS `94.3 MB` |
| `text-500` / `open_pdf` | 1.53 ms | 0.80 ms | 1.50 ms | **1.50 ms** | Phys `22.4 MB` |
| `text-500` / `thumbnail_fill` (120 rows) | 35.51 ms | 33.05 ms | 32.58 ms | **33.05 ms** | `28,200,960` bitmap bytes (`120` live) |
| `text-500` / `thumbnail_revisit` | 14.71 ms | 13.50 ms | 14.47 ms | **14.47 ms** | Phys `27.8 MB` |
| `text-500` / `reader_open` | 44.98 ms | 30.00 ms | 36.99 ms | **36.99 ms** | Phys `44.0 MB` |
| `text-500` / `page_jumps` (8 jumps) | 24.95 ms | 22.27 ms | 77.11 ms | **24.95 ms** | Phys `68.7 MB` |
| `text-500` / `zoom` | 4.95 ms | 3.10 ms | 3.45 ms | **3.45 ms** | Phys `68.9 MB`, Settled `78.7 MB` |
| `ocr` / `raster_ocr` (accurate) | 48,176.46 ms | 47,031.15 ms | 47,930.69 ms | **47,930.69 ms** | CPU `5.14 s` (`72` chars) |
| `scan-100` (100 open/close cycles) | — | — | — | 11.76 s CPU | Settled Phys `73.6 MB`, Max RSS `134.1 MB` |

---

## 3. `ExtremeBench` Baseline Matrix (`benchmarks/results/baseline/extreme_bench.{json,csv}`)

### A. Offscreen Integration & Microbenchmarks

| Benchmark | Scope | Median (ms) | Mean (ms) | p95 (ms) | CV (%) | Phys Footprint (MB) |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: |
| `fs_scan_workspace_10` | offscreen_integration | 2.47 | 2.49 | 2.75 | 6.82 | 3.59 |
| `fs_scan_workspace_100` | offscreen_integration | 24.68 | 25.21 | 26.27 | 3.43 | 4.66 |
| `fs_scan_workspace_1000` | offscreen_integration | 245.08 | 247.21 | 255.09 | 2.33 | 13.25 |
| `fs_scan_workspace_5000` | offscreen_integration | 1199.36 | 1198.68 | 1199.49 | 0.11 | 8.55 |
| `fs_scan_workspace_10000` | offscreen_integration | **2401.43** | 2404.16 | 2411.61 | 0.27 | 37.53 |
| `index_serialize_1000docs` | microbenchmark | 1.44 | 1.43 | 1.46 | 2.10 | 39.84 |
| `index_deserialize_1000docs` | microbenchmark | 3.57 | 3.56 | 3.66 | 3.00 | 39.94 |
| `index_serialize_80mb_cap` | microbenchmark | 8.60 | 8.57 | 8.70 | 1.75 | 152.78 |
| `index_cold_build_100` | offscreen_integration | 78.78 | 124.87 | 221.82 | 67.27 | 182.14 |
| `index_warm_reload_100` | offscreen_integration | 38.58 | 38.64 | 40.78 | 3.65 | 182.16 |
| `index_cold_build_1000` | offscreen_integration | **734.83** | 747.96 | 788.23 | 4.76 | 15.00 |
| `index_warm_reload_1000` | offscreen_integration | **403.37** | 450.11 | 645.80 | 24.38 | 15.42 |
| `search_ascii_hit_1000docs` | microbenchmark | 3.53 | 3.52 | 3.67 | 2.96 | 15.92 |
| `search_unicode_diacritic_1000docs` | microbenchmark | 3.50 | 3.51 | 3.58 | 1.05 | 15.92 |
| `search_ecole_nfd_1000docs` | microbenchmark | 6.43 | 6.39 | 6.56 | 3.07 | 15.92 |
| `search_miss_fullscan_1000docs` | microbenchmark | **76.79** | 77.88 | 85.00 | 4.77 | 17.45 |
| `search_tail_hit_1000docs` | microbenchmark | **79.23** | 81.99 | 95.18 | 8.34 | 20.24 |
| `search_ascii_hit_5000docs` | microbenchmark | 4.06 | 4.42 | 5.86 | 17.11 | 24.28 |
| `search_unicode_diacritic_5000docs` | microbenchmark | 4.12 | 4.41 | 7.12 | 22.04 | 24.36 |
| `search_ecole_nfd_5000docs` | microbenchmark | 7.23 | 7.34 | 8.26 | 7.60 | 24.36 |
| `search_miss_fullscan_5000docs` | microbenchmark | **395.45** | 417.66 | 610.32 | 16.36 | 24.36 |
| `search_tail_hit_5000docs` | microbenchmark | **406.50** | 406.26 | 417.73 | 1.46 | 24.36 |
| `ocr_accurate_page` | offscreen_integration | 93.20 | 104.24 | 128.24 | 19.96 | 186.14 |

### B. PDF Matrix & GUI / AppKit Measurements

| Benchmark | Scope | Median (ms) | Mean (ms) | p95 (ms) | CV (%) | Phys Footprint (MB) |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: |
| `palette_updateSearch_1000paths` | gui_appkit | **27.66** | 28.09 | 31.56 | 6.38 | 92.44 |
| `palette_updateSearch_10000paths` | gui_appkit | **254.17** | 257.25 | 273.34 | 2.84 | 159.25 |
| `ui_thumbnail_120rows_main_thread` | gui_appkit | **20.75** | 24.19 | 31.63 | 26.66 | 163.66 |
| `app_open_8_tabs_and_switch` | gui_appkit | **498.54** | 498.54 | 498.54 | 0.00 | **401.56** (+215.4 MB) |
| `pdf_open_text_100p.pdf` | offscreen_integration | 0.10 | 0.11 | 0.13 | 12.57 | 159.28 |
| `pdf_open_text_500p.pdf` | offscreen_integration | 0.19 | 0.19 | 0.20 | 2.51 | 159.61 |
| `pdf_open_text_1000p.pdf` | offscreen_integration | 0.30 | 0.30 | 0.31 | 1.17 | 159.80 |
| `pdf_open_text_2500p.pdf` | offscreen_integration | 0.64 | 0.64 | 0.65 | 1.20 | 160.03 |
| `pdf_open_vector_50p.pdf` | offscreen_integration | 0.08 | 0.08 | 0.09 | 5.74 | 160.05 |
| `pdf_open_images_20p.pdf` | offscreen_integration | 0.08 | 0.08 | 0.09 | 10.70 | 160.05 |

---

## 4. Live Memory & Profiler Observations (`vmmap`, `leaks`, `sample`, `xctrace`)

- **Live GUI App (`vmmap --summary` on 100p PDF)**:
  - `Physical footprint`: **89.6 MB**, `Physical footprint (peak)`: **116.6 MB**.
  - `IOSurface`: **40.2 MB** resident; `DefaultMallocZone`: **24.4 MB** dirty + **11.2 MB** swapped (`263,942` active allocations, `27%` fragmentation); `mapped file`: **17.4 MB** resident.
- **`leaks` on Live GUI App**:
  - `263,476` malloced nodes (`26,551 KB`).
  - `413` leaks (`19,760` bytes), all originating inside system `AppIntents` (`LNProcessInstanceRegistryClient`), **0 leaks** observed in `IridescenceCore` objects (`weak_settled 0 0 0` in `perf/phase2`).
- **`xctrace` Time Profiler**:
  - Captured clean `Time Profiler` trace (`baseline_time.trace`, `88.25s`, exit 0) confirming `ExtremeBenchBin` CPU hotspots during FS traversal (`FileManager`/`URL.resolvingSymlinksInPath`), `WorkspaceIndex.search` ICU collation, and `CommandPaletteController.updateSearch`.

---

## 5. Primary Bottlenecks Confirmed for Optimization

1. **Filesystem Scan (`WorkspaceModel`)**: ~240 µs/file (`2.40 s` for 10,000 PDFs) due to repeated `fileExists` / `resourceValues` / `resolvingSymlinksInPath` syscalls per entry.
2. **Full-Text Search Miss / Tail Scan (`WorkspaceIndex`)**: ~`395–407 ms` on 5,000 docs due to per-search `sorted()`, per-doc `canonicalPath()`, and unindexed ICU collation scan over all pages.
3. **Command Palette Typing (`CommandPaletteController`)**: `27.7 ms` (1k files) to `254.2 ms` (10k files) per keystroke — violates 16 ms frame budget by 16x.
4. **Multi-Tab RAM Footprint**: Opening 8 x 100p PDF tabs increases `phys_footprint` by **+215.4 MB** (`186.1 MB → 401.6 MB`), threatening 8 GB M2 swap limits.
5. **Main-Thread Thumbnail Blocking (`PDFPageThumbnailController`)**: `20.8–35.5 ms` synchronous main-thread fill + `26.9 MB` unbudgeted `NSCache` without memory-pressure purge.
6. **Warm Cache Reload (`WorkspaceIndex`)**: `403–716 ms` to deserialize and retain all `String` arrays eagerly in RAM.
