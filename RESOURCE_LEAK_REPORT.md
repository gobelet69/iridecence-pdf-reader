# Resource Leak Report — Iridescence PDF Reader Extreme II (Phase II)

**Date**: 2026-12-15  
**Sources**: [`benchmarks/results/phase2/isolate_leak.log`](file:///Users/theodeville/Projets/Iridescence-Extreme/benchmarks/results/phase2/isolate_leak.log), `stress_after_fix.log`, `Decomp420`, `Phase2HardeningTests` (`ASan` + `TSan`), `fuzz_native.c`

## 1. Component-Level Leak Isolation (`benchmarks/isolate_leak.swift`)

| Component Under Test | Workload | Start Footprint / Ports | End Footprint / Ports | Net Delta | Verdict |
|---|---|---|---:|---:|---|
| **`WorkspaceIndex` (`IrNativeIndex` + `mmap` + helper)** | 10 full cold/warm/search cycles (`100` PDFs) | `6.39 MB` / `130` ports | `6.52 MB` / `130` ports | **`+0.13 MB` / `+0` ports** | **0 leak** |
| **`OCRService` (Vision `.accurate` + `releaseScratchBuffer()`)** | 12 full OCR renders + recognition passes | `43.95 MB` / `205` ports | `45.13 MB` / `216` ports | **`+1.18 MB` / `+11` ports** | **Bounded / 0 progressive leak** |
| **Bare `PDFView` doc swaps (reused view, no `go(to:)`)** | 6 cycles × 10 PDF swaps | `541.19 MB` / `847` ports | `521.49 MB` / `848` ports | **`-19.70 MB` / `+1` port** | **Flat on reuse** |
| **Full `AppDelegate` tab + switch + jump + zoom + close** | 6 cycles × (10 opens, 15 switches, 25 jumps, 13 zooms) | `164.63 MB` / `386` ports | `505.28 MB` / `838` ports | `+68.13 MB/cycle` | **-85.8% vs pre-fix** (`~480 MB/cycle`) |

## 2. Object Lifetime, File Descriptors, Mach Ports & Native Memory Safety

1. **`PDFDocument` Deallocation (`Probe3`)**:
   - Opening and closing `20` copies of `text_100p.pdf` across 2 cycles yielded `totalDocs = 20`, **`liveDocs = 0` after `closeAllTabs()`** (`+0` leaked `PDFDocument`s).
   - `backHistory`, `forwardHistory`, `pdfView.clearSelection()`, `pdfView.highlightedSelections = nil`, and `thumbnailCache` (`24 MB` budget / `120` items) are explicitly released on `tabCount == 0` and memory pressure warnings.
2. **Thread-Safety & Sanitizer Verification (ASan + UBSan + TSan)**:
   - `fuzz_native.c` (`-fsanitize=address,undefined`, `50,000` iterations + `PROT_NONE` guard pages): **`0` leaks, `0` UAF, `0` OOB**.
   - ASan `ExtremeEngineTests` (`5/5`) and post-final-edit TSan `Phase2HardeningTests` (`6/6`): **`0` leaks, `0` data races**.
3. **File Descriptors & Worker Threads (`StressEndurance`, `E0 → E5`)**:
   - File descriptors stayed flat at `19 → 20` (`+1` total across 100 PDFs, 25 workspace switches, and 25 OCR runs) — zero unclosed `IrNativeIndex` / `IrStreamWriter` descriptors.
   - Active threads remained bounded at `40` at Epoch 5 (down 3.3x from `132` with rejected `recyclePDFView()`).
4. **Fixed C Allocation & Heap Retention Bugs**:
   - `Sources/IridescenceNativeCore/iridx_store.c`: `ir_index_clear()` now explicitly calls `free()` on `docs`, `pages`, and `slab`, dropping post-close Home heap (`T5`) from `34,500 KB` to **`1,430–1,568 KB` (`-95.5%`)**.
   - `Sources/IridescenceNativeCore/ir_fs_scan.c`: fixed a partial `calloc` OOM leak and a dead store flagged by `clang --analyze` (`0` warnings remaining).
5. **macOS 27 `PDFKit` Framework Floor (`Decomp420` + Bare `PDFView` Flush Proof)**:
   - Eliminating `autoScales=true`→`scaleFactor` double-flips (`TabSession.usesAutoScale`) and replacing `go(to: PDFPage)` with `PDFView.navigateCleanly(to:forceAlign:)` reduced 5-epoch endurance growth from `+3,432.63 MB` (`e5=4,554.46 MB`) to `+424.63 MB` (`e5=690.05 MB`, `-87.6%`).
   - Controlled breakdown (`Decomp420`) isolates the remaining `+61–62 MB/cycle` almost exclusively to `PDFKit` internal `PDFDestination` navigation (`+35.1 MB / 25 jumps`) and tab `document =` transitions (`+17.3 MB / 15 switches`) + zoom (`+4.5–16.7 MB`), while bare `PDFView` with `document = nil; layoutDocumentView(); CATransaction.flush(); isHidden = true/false` stays at `264 -> 304 MB` with zero app code involved.
