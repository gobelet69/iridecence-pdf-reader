# MEMORY ANALYSIS — 8 GB Apple Silicon M2 Optimization

## 1. Live Application Memory Footprint (`vmmap --summary`, Opening `workspace_1000`)

| Metric | Baseline App (`benchmarks/results/baseline/vmmap_summary.txt`) | Extreme Final (`benchmarks/results/extreme-final/vmmap_summary.txt`) | Delta | Reduction |
|---|---:|---:|---:|---:|
| **Physical footprint** | 89.6 MB | **33.4–33.7 MB** | -56.2 MB | **-62.7%** |
| **Physical footprint (peak)** | 116.6 MB | **35.6 MB** | -81.0 MB | **-69.5%** |
| **Malloc allocation nodes** | 263,942 nodes | **145,143 nodes** (`16,635 KB`) | -118,799 nodes | **-45.0%** |
| **Leaks (`IridescenceCore` + C)** | 0 | **0** *(only OS `AppIntents` framework leaks)* | 0 | Clean |

## 2. `perf/phase2` Memory Progression

| Scenario | Metric | Baseline | Extreme Final | Delta |
|---|---|---:|---:|---:|
| `index` (`switch_back`) | Physical footprint | 128.89 MB | **16.70 MB** | **-87.0%** |
| `index` (`cold_build` 1000 PDFs) | Physical footprint | 51.14 MB | **16.30 MB** | **-68.1%** |
| `index` (`warm_cache` 1000 PDFs) | Physical footprint | 74.84 MB | **16.40 MB** | **-78.1%** |
| `text-500` (`thumbnail_fill` sync bitmap) | Synchronous bitmap bytes | 28,200,960 B (120 live) | **0 B (0 live)** | **-100%** |
| `text-500` (`settled`) | Physical footprint | 82.56 MB | **58.62 MB** | **-29.0%** |
| `scan-100` (100 PDF open/close cycles) | Weak retain cycles settled | `0 0 0` | `0 0 0` | Zero leaks |

## 3. Structural Memory Drivers Replaced
1. **Zero-Copy `mmap` Index (`IrNativeIndex`)**:
   - Baseline kept nested Swift `[IndexedDocument]` -> `[String]` arrays duplicated across `entries` + temporary serialization buffers, pinning heap pages even when idle.
   - Extreme maps `IRIDX1` `.bin` files read-only (`PROT_READ, MAP_PRIVATE`, bit-63 tagged offsets) with 0 eager `String` objects, keeping `switch_back` physical footprint at **16.70 MB** vs **128.9 MB** baseline. Page strings decode lazily only on ICU verification or explicit document lookup.
2. **Byte-Budgeted Thumbnail `NSCache` & Asynchronous Worker Rendering**:
   - `PDFPageThumbnailController` caps cached thumbnails at `24 MB` (`totalCostLimit = 24 * 1024 * 1024`, `countLimit = 120`) and purges immediately on `DispatchSource.makeMemoryPressureSource` `.warning`/`.critical`.
3. **Adaptive Clean Inactive Tab Eviction (`TabManager`)**:
   - On `<= 9 GB` unified memory (8 GB M2), `maxResidentCleanDocuments = 3` (active tab + 2 MRU clean tabs). Opening 8 tabs evicts clean inactive `PDFDocument` objects automatically while strictly protecting any dirty tab (`isEdited == true`), reducing `app_open_8_tabs_and_switch` pre-eviction footprint from `430.77 MB` to `390.77 MB` in `tier-check`.
4. **Aligned Reusable OCR Scratch Buffer (`OCRService`)**:
   - Protected by zero-allocation `Synchronization.Mutex`, reusing 64-byte aligned RGBA pixel buffers across sequential page OCR runs instead of allocating/freeing fresh multi-megabyte `CGContext` backing stores each time (`ocr_accurate_page` footprint `186.14 MB -> 90.42–93.41 MB` prior to Neural Engine cache residency).
5. **Dirty `__DATA` Segment Reduction via `macOS 26.0` Target**:
   - Raising minimum deployment target eliminated compatibility stubs and dropped Mach-O `__DATA` size by **33.3%** vs Baseline (`98,304 B -> 65,536 B`).
