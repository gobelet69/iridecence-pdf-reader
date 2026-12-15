# UI Fluidity & Frame Pacing Report (Phase III)

**Instrumentation**: `PerformanceSignposts` (`os.OSSignposter`, category `Performance`), `benchmarks/phase3_fluidity_bench.swift`, `xctrace` Time Profiler  
**Targets Evaluated**: 60 Hz (`16.67 ms` frame budget) & ProMotion 120 Hz (`8.33 ms` frame budget)  
**Source Data**: `benchmarks/results/phase3/fluidity_energy/{fluidity_p95_p99.json,xctrace.log}` | **Chart**: `benchmarks/results/phase3/charts/ui_fluidity_p95.svg`

---

## 1. Instrumentation Overview
- Added `PerformanceSignposts` (`Sources/IridescenceCore/PerformanceSignposts.swift`) wrapping `os.OSSignposter` around `DocumentOpen`, `TabSwitch`, `PageNavigate`, `ThumbnailReload`, `WorkspaceIndex`, and `OCR`.
- Collected 8.0 s `xctrace` Time Profiler trace (`fluidity_energy/xctrace.log` -> `p3_timeprof.trace`, kept untracked outside source diff) and direct per-operation main-thread latency distributions (`p50`, `p95`, `p99`, `max`, plus 8.33 ms / 16.67 ms hitch counts).

---

## 2. Extreme II vs Stage 3 / Extreme III Fluidity Comparison

| Interaction Benchmark | N | Extreme II `p50 / p95 / p99` (ms) | Stage 3 `p50 / p95 / p99` (ms) | `p95` Delta | Hitches `>8.33 ms` (E2 -> S3) | Hitches `>16.67 ms` (E2 -> S3) |
|---|---:|---|---|---:|---:|---:|
| **`tab_switch_60`** | `60` | `9.36 / 14.23 / 15.41` | **`3.43 / 8.05 / 8.58`** | **`-43.4%`** (`p50 -63.4%`) | `60/60 ->` **`3/60`** (**`-95%`**) | `0 -> 0` |
| **`window_resize_20`** | `20` | `11.31 / 17.97 / 32.01` | **`8.60 / 15.37 / 21.60`** | **`-14.5%`** (`p99 -32.5%`) | `19/20 ->` **`11/20`** | `2 ->` **`1`** |
| **`page_navigate_50`** | `50` | `2.74 / 14.93 / 18.07` | `2.76 / 15.28 /` **`15.71`** | `+2.3%` (`p99 -13.1%`) | `23/50 ->` **`19/50`** | `1 ->` **`0`** |
| **`zoom_30`** | `30` | `0.93 / 4.61 / 4.79` | `0.94 /` **`3.94 / 4.23`** | **`-14.5%`** | `0 -> 0` | `0 -> 0` |
| **`command_palette_10k_100`** | `100` | `2.73 / 7.75 / 12.87` | `2.90 /` **`6.10`** `/ 14.21` | **`-21.3%`** | `4/100 ->` **`3/100`** | `1 -> 1` |
| **`open_100p`** | `5` | `14.42 / 60.02 / 60.02` | `14.97 /` **`44.38 / 44.38`** | **`-26.1%`** | `5 -> 5` | `2 ->` **`1`** |
| **`open_500p`** | `5` | `27.28 / 27.87 / 27.87` | **`25.24 / 26.56 / 26.56`** | **`-4.7%`** | `5 -> 5` | `5 -> 5` |
| **`open_2500p`** | `5` | `253.29 / 262.02 / 262.02` | **`239.83 / 245.02 / 245.02`** | **`-6.5%`** | `5 -> 5` | `5 -> 5` |
| **`workspace_search_1k_50`** | `50` | `0.92 / 20.83 / 21.78` | `0.91 / 21.05 / 21.26` | `+1.1%` (`p99 -2.4%`) | `10/50 -> 10/50` | `10/50 -> 10/50` |

---

## 3. Root Causes of Fluidity Improvements

1. **`tab_switch_60` (`60/60 -> 3/60` ProMotion Hitches, `-63.4%` p50)**:
   - Reusing `TabPillContainerView`s in-place (`TabBarView.rebuild`) + cached template SF Symbols + deferring `TabManager` document eviction until after `pdfView.document` switches + deduping `lastSavedReadingPositions` saves eliminated synchronous AppKit constraint/glyph churn on the main thread.
2. **`window_resize_20` (`p99 32.01 -> 21.60 ms`, `p50 11.31 -> 8.60 ms`)**:
   - Guarding `autoScales` sync and eliminating hidden thumbnail reloads kept live split/window resizing inside or near frame deadlines without spurious re-layouts.
3. **Interactive Priority & Main-Thread Relief**:
   - Moving `ir_malloc_pressure_relief()` off the main thread (`DispatchQueue.global(qos: .utility)`) and keeping helper completion wait event-driven preserves UI responsiveness during background indexing.
4. **Honest Limits**:
   - Cold opening a `2500p` PDF (`~240 ms`) and synchronous PDFKit parsing remain bounded by `PDFDocument(url:)` initialization in Apple `PDFKit`.
   - ProMotion 120 Hz live DisplayLink hardware telemetry was not physically tested because the host M2 MacBook Air has a 60 Hz Liquid Retina panel; thresholds (`8.33 ms` / `16.67 ms`) measure main-thread hitch compliance against both frame deadlines.
