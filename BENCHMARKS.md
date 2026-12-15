# BENCHMARKS — Scientifically Controlled Cross-Stage Results

## 1. Test Environment & Confounder Controls
Recorded in `benchmarks/environment.json` & live checks:
- **Hardware**: Apple M2 (8 cores: 4 Performance + 4 Efficiency), 8 GB Unified RAM (`8,589,934,592` B), 16 KB VM page (`16,384` B), L1i 128 KB, L1d 64 KB, L2 4 MB.
- **OS & Toolchain**: macOS 27.0 (`26A428`), Xcode `27.2` (`27B52`), Swift `6.4.2`, Apple Clang `21.0.0`, AC Power attached.
- **Isolation**: Dedicated `CFFIXED_USER_HOME`, `HOME`, and `IRIDESCENCE_QA_CACHE_DIR` per run under `/tmp`; zero access to personal files or `~/Documents/MASTER`.
- **Synthetic Corpus**: `/tmp/iridescence-extreme-fixtures` generated cleanly by `benchmarks/generate_fixtures.py` (`10 / 100 / 1000 / 5000 / 10000` workspaces, `100p / 500p / 1000p / 2500p` text PDFs, `vector_50p.pdf`, `images_20p.pdf`, `mixed_geometry_4p.pdf`, deep depth-30 trees, symlink cycles, `.pdf.icloud` placeholders, protected/corrupt PDFs).

## 2. Four-Stage Architecture Comparison (`ExtremeBench`, Median Latency & Speedup)

All figures directly extracted from `benchmarks/results/{baseline,swift-opt,native-c-simd,extreme-final}/extreme_bench.csv`.

| Benchmark (`ExtremeBench`) | Original Baseline (ms) | Stage 2: Swift 6 Opt (ms) | Stage 3: Native C/NEON/mmap (ms) | Stage 4: Extreme Final (ms) | Final Delta (%) | Speedup | Final CV (%) |
|---|---:|---:|---:|---:|---:|---:|---:|
| `fs_scan_workspace_10` | 2.4723 | 0.1547 | 0.0717 | **0.1538** | -93.8% | **16.1x** | 8.76% |
| `fs_scan_workspace_100` | 24.6767 | 0.9775 | 0.2600 | **0.5152** | -97.9% | **47.9x** | 4.85% |
| `fs_scan_workspace_1000` | 245.0815 | 8.8515 | 1.5025 | **2.1025** | -99.1% | **116.6x** | 9.20% |
| `fs_scan_workspace_5000` | 1199.3643 | 38.1795 | 7.2980 | **6.6743** | -99.4% | **179.7x** | 4.91% |
| `fs_scan_workspace_10000` | 2401.4279 | 113.8637 | 11.8330 | **11.1302** | -99.5% | **215.8x** | 4.75% |
| `index_serialize_1000docs` | 1.4362 | 0.1563 | 0.1509 | **0.1499** | -89.6% | **9.6x** | 9.99% |
| `index_deserialize_1000docs` | 3.5720 | 0.8051 | 0.7738 | **0.7383** | -79.3% | **4.8x** | 1.64% |
| `index_serialize_80mb_cap` | 8.5950 | 0.3020 | 0.1932 | **0.2483** | -97.1% | **34.6x** | 14.76% |
| `index_cold_build_100` | 78.7828 | 40.7808 | 16.6713 | **12.3088** | -84.4% | **6.4x** | 127.51% |
| `index_warm_reload_100` | 38.5822 | 4.6675 | 3.8825 | **3.6173** | -90.6% | **10.7x** | 1.78% |
| `index_cold_build_1000` | 734.8295 | 136.2776 | 144.4193 | **103.8106** | -85.9% | **7.1x** | 5.07% |
| `index_warm_reload_1000` | 403.3670 | 46.8932 | 36.8297 | **30.7545** | -92.4% | **13.1x** | 0.33% |
| `search_ascii_hit_1000docs` | 3.5344 | 0.1846 | 0.2365 | **0.1170** | -96.7% | **30.2x** | 1.59% |
| `search_unicode_diacritic_1000docs` | 3.5013 | 0.9077 | 0.9813 | **0.1187** | -96.6% | **29.5x** | 2.05% |
| `search_ecole_nfd_1000docs` | 6.4256 | 4.5886 | 4.2234 | **1.2882** | -80.0% | **5.0x** | 0.62% |
| `search_miss_fullscan_1000docs` | 76.7859 | 1.4640 | 1.2041 | **0.0389** | -99.95% | **1,974x** | 1.11% |
| `search_tail_hit_1000docs` | 79.2296 | 5.2720 | 5.3338 | **0.0389** | -99.95% | **2,037x** | 0.53% |
| `search_ascii_hit_5000docs` | 4.0648 | 0.2039 | 0.5385 | **0.1667** | -95.9% | **24.4x** | 1.10% |
| `search_unicode_diacritic_5000docs` | 4.1239 | 1.0320 | 1.4116 | **0.1660** | -96.0% | **24.8x** | 0.18% |
| `search_ecole_nfd_5000docs` | 7.2285 | 4.5928 | 4.9704 | **1.3357** | -81.5% | **5.4x** | 0.54% |
| `search_miss_fullscan_5000docs` | 395.4517 | 13.7778 | 13.2633 | **0.1153** | -99.97% | **3,430x** | 4.88% |
| `search_tail_hit_5000docs` | 406.5029 | 26.3927 | 25.3491 | **0.1156** | -99.97% | **3,516x** | 0.22% |
| `palette_updateSearch_1000paths` | 27.6568 | 0.2958 | 0.2531 | **0.3074** | -98.9% | **90.0x** | 129.27%* |
| `palette_updateSearch_10000paths` | 254.1733 | 1.0842 | 1.1658 | **1.0651** | -99.6% | **238.7x** | 70.20%* |
| `ui_thumbnail_120rows_main_thread` | 20.7544 | 13.9538 | 12.7869 | **12.0292** | -42.0% | **1.73x** | 7.65% |
| `ocr_accurate_page` | 93.1970 | 81.9427 | 99.1991 | **89.5097** | -4.0% | **1.04x** | 16.56% |
| `app_open_8_tabs_and_switch` | 498.5444 | 453.2450 | 584.1642 | **459.8183** | -7.8% | **1.08x** | — |

*\*First palette rep builds async `PaletteFileIndexCache`, subsequent keystrokes hit in `43 µs` (`p95` shows cold scan outlier, raising CV).*

## 3. Repository `perf/phase2/run.sh` Benchmark Suite Comparison

Values from `benchmarks/results/baseline/phase2_*.log` vs `benchmarks/results/extreme-final/phase2_*.log`:

| Mode / Metric | Baseline Rep1 | Baseline Rep2 | Baseline Rep3 | Extreme Final | Speedup / Delta |
|---|---:|---:|---:|---:|---:|
| `index`: `cold_build` (ms) | 1748.10 | 1807.13 | 1741.15 | **509.81** | **3.43x** (vs Rep1/3) |
| `index`: `warm_cache` (ms) | 638.31 | 768.68 | 715.91 | **76.53** | **9.35x** (vs median 715.9) |
| `index`: `search_hits_x8` (ms) | 9.85 | 11.58 | 11.60 | **1.71** | **6.77x** |
| `index`: `search_misses_x8` (ms) | 263.54 | 319.33 | 291.86 | **1.085** | **269x** |
| `index`: `switch_back phys_footprint` (MB) | 128.89 | 128.91 | 128.80 | **16.70** | **-87.0% RAM** |
| `serialize_80mb` (ms) | 9.87 | — | — | **0.471** | **21.0x** |
| `text-500`: `thumbnail_fill` (ms) | 35.51 | — | — | **15.56** | **2.28x** |
| `text-500`: `bitmap_bytes` (B / live) | 28,200,960 (120) | — | — | **0 (0)** | **-100% sync spike** |
| `text-500`: `page_jumps` (ms) | 24.95 | — | — | **13.10** | **1.90x** |
| `text-500`: `zoom` (ms) | 4.95 | — | — | **3.22** | **1.54x** |
| `ocr`: `raster_ocr` (ms, 72 chars exact) | 48,176.46 | — | — | **45,609.59** | **1.06x** (exact 72 chars) |

## 4. Application Launch Latency (`benchmarks/launch_bench.swift`, 5 reps)

| Metric (`benchmarks/results/extreme-final/launch_bench.csv`) | Min (ms) | Median (ms) | Mean (ms) | p95 (ms) | Delta vs Baseline |
|---|---:|---:|---:|---:|---|
| `baseline_first_window_fresh_home` | 387.52 | 392.54 | 409.57 | 403.20 | — |
| `extreme_first_window_fresh_home` | 261.99 | **262.66** | 264.14 | 263.79 | **-33.1% (1.49x)** |
| `baseline_first_window_warm_home` | 376.52 | 386.94 | 388.47 | 400.08 | — |
| `extreme_first_window_warm_home` | 239.88 | **247.57** | 248.51 | 256.01 | **-36.0% (1.56x)** |
| `extreme_finish_launching_fresh` (hook) | 262.45 | **276.84** | 286.02 | 277.51 | — |
| `extreme_finish_launching_warm` (hook) | 269.94 | **274.37** | 274.20 | 274.39 | — |

## 5. Hardware & Compatibility 3-Tier Matrix (`benchmarks/run_tier_matrix.sh`)

| Tier | Deployment | CFLAGS | Swift | LTO | Binary Size (B) | `__TEXT` (B) | `__DATA` (B) | `fs_scan_10k` (ms) | `search_ascii_5k` (ms) |
|---|---|---|---|---|---:|---:|---:|---:|---:|
| `tier1_macos14_portable` | macOS 14.0 arm64 | `-O3` | `-O` | NO | 2,039,600 | 983,040 | 81,920 | 12.70 | 0.1755 |
| `tier2_macos26_arm64` | macOS 26.0 arm64 | `-O3` | `-O` | NO | 2,054,992 | 983,040 | **65,536 (-20%)** | 12.68 | 0.1716 |
| `tier3_apple_m2_O` *(Chosen)* | macOS 26.0 arm64 | `-O3 -mcpu=apple-m2` | `-O` | ThinLTO | 2,054,592 | 983,040 | **65,536** | **12.31** | **0.1712** |
| `tier3_apple_m2_Osize` | macOS 26.0 arm64 | `-O3 -mcpu=apple-m2` | `-Osize` | ThinLTO | 2,121,808 | **835,584** | **65,536** | 13.30 | 0.1749 |
