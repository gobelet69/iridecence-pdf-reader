# Resource Leak Report — Iridescence PDF Reader Extreme II (Phase II)

**Date**: 2026-12-15  
**Sources**: `benchmarks/results/phase2/isolate_leak.log`, `stress_after_fix.log`, `tests Phase2HardeningTests` & `ASan/TSan`

## 1. Component-Level Leak Isolation (`benchmarks/isolate_leak.swift`)

| Component Under Test | Iterations | Start Footprint / Ports | End Footprint / Ports | Net Delta | Verdict |
|---|---:|---|---|---:|---|
| **`WorkspaceIndex` (C `IrNativeIndex` + `mmap` + `IridescenceIndexer`)** | 10 full cold/warm/search cycles (`100` PDFs) | `6.39 MB` / `130` ports | `6.52 MB` / `130` ports | **`+0.13 MB` / `+0` ports** | **0 leak** |
| **`OCRService` (Vision `.accurate` + `releaseScratchBuffer()`)** | 12 full OCR renders + recognition passes | `43.95 MB` / `205` ports | `45.13 MB` / `216` ports | **`+1.18 MB` / `+11` ports** | **Bounded / 0 progressive leak** |
| **Bare `PDFView` doc swaps (no `go(to:)`, reused view)** | 6 cycles × 10 PDF swaps | `541.19 MB` / `847` ports | `521.49 MB` / `848` ports | **`-19.70 MB` / `+1` port** | **Flat on reuse** |
| **Full `AppDelegate` tab + switch + jump + zoom + closeAllTabs** | 6 cycles × (10 opens, 15 switches, 25 jumps, 13 zooms) | `164.63 MB` / `386` ports | `505.28 MB` / `838` ports | `+68.13 MB/cycle` | **-85.8% vs pre-fix** (`~480 MB/cycle`) |

## 2. Object Lifetime, File Descriptors & Mach Ports

1. **`PDFDocument` Liveness (`Probe3`)**:
   - Across `2` cycles opening and closing `20` copies of `text_100p.pdf`, `totalDocs = 20`, **`liveDocs = 0` after `closeAllTabs()`** (`+0` leaked `PDFDocument` instances in `TabManager`, `AppDelegate`, `PDFPageThumbnailController`, or `PDFOutlineController`).
   - `backHistory` and `forwardHistory` (array of page indices) and `pdfView.clearSelection()` / `pdfView.highlightedSelections = nil` are cleared when `tabManager.tabCount == 0` and on tab switch, preventing stale `PDFSelection` retentions.
2. **Thread-Safety & Data Races (TSan & ASan)**:
   - ASan (`ExtremeEngineTests`, `5/5`) + `-fsanitize=address,undefined` C/ASM harness (`benchmarks/fuzz_native.c`, `50,000` fuzz iterations + `PROT_NONE` guard pages): **0 leaks / 0 UAF / 0 double frees**.
   - TSan (`Phase2HardeningTests`, `6/6` post-final edit): **0 data races**, validating workspace-switch cancellation, concurrent search cancellation, 25-tab state preservation & dirty-tab eviction protection, and thumbnail cache clearance.
3. **File Descriptors & Worker Threads (`StressEndurance`, `E0 → E5`)**:
   - File descriptors: `19 → 20` (`+1` total across 5 epochs / 100 PDFs / 25 workspace switches / 25 OCR runs) — **`IrNativeIndex` `close()`/`munmap()` leak-free**.
   - Threads: bounded at `40` at Epoch 5 (down from `132` with rejected `recyclePDFView()`).
   - Cache hygiene: `ThumbnailCache` (`24 MB` cost budget, `120` max count) cleared explicitly on `tabCount == 0` and `DispatchSourceMemoryPressure` `.warning`/`.critical`.
4. **C Engine `calloc` / Partial OOM Resource Leak Fixed**:
   - Static analysis (`clang --analyze`) caught a partial allocation leak in `Sources/IridescenceNativeCore/ir_fs_scan.c` on realloc/calloc OOM and a dead store; both were fixed (`0` compiler/analyzer warnings across C files).
5. **macOS 27 `PDFKit` Internal Behavior Documented**:
   - Controlled Swift runtime checks showed `A1 bare PDFView` with no document deallocates (`0/5` live), whereas `A2 PDFView` after having any `PDFDocument` assigned remains alive (`5/5` live in `PDFKit` internal CoreAnimation/PDFDocumentView structures), making `recyclePDFView()` harmful (`+5,254 MB`).
   - Micro-ablation (`X2` vs `X3` + `M3`) proved `autoScales=true` immediately followed by `scaleFactor=...` leaked `+155 MB / 10 switches` and `go(to: PDFPage)` leaked `+16–19 MB / call`; eliminating both in `AppDelegate` & `TabSession` yielded an **8.17x improvement** in multi-epoch endurance memory growth.
