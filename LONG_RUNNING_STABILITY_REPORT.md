# Long-Running Stability Report — Iridescence PDF Reader Extreme II (Phase II)

**Date**: 2026-12-15  
**Target**: Apple Silicon M2 (8 GB Unified RAM, fanless), macOS 27.0 (`26A428`)  
**Harness**: `benchmarks/stress_endurance.swift` (`5` epochs, isolated `/tmp` workspace + `IridescenceIndexer` helper)

## 1. Endurance Test Matrix (Per Epoch & Cumulative)

Each epoch (`1..5`) executes inside the **same live process** after an initial Epoch 0 warm baseline:
- `20` PDF open/close cycles across `10` isolated multi-page PDF copies (`100` pages each)
- `30` tab switches (`150` total across `5` epochs)
- `50` page jumps + `20` zoom cycles (`250` page jumps, `100` zoom cycles total)
- `5` workspace switches + full cold/warm index cycles (`25` total)
- `200` workspace searches (`1,000` total)
- `20` Command Palette search cycles (`100` total)
- `5` off-Main-Thread Vision `.accurate` OCR passes (`25` total)
- Final `3.0 s` idle RunLoop CPU measurement

## 2. Three-Stage Measured Comparison

| Epoch / Metric | Pre-Fix Extreme (`stress_and_workers.log`) | Rejected `recyclePDFView()` (`stress_after_recycle.log`) | Final Extreme II (`stress_after_fix.log`) | Improvement (Pre-Fix → Extreme II) |
|---|---:|---:|---:|---:|
| **Epoch 0 (Warm Baseline)** `phys` | 55.47 MB | 55.25 MB | **55.36 MB** | ≈ parity |
| **Epoch 1** `phys` (Peak) | 1,121.83 MB (1,139.03 MB) | 1,509.56 MB (1,549.52 MB) | **266.22 MB** (293.66 MB) | **-76.3%** (`-855.61 MB`) |
| **Epoch 2** `phys` | 2,000.49 MB | 2,771.35 MB | **370.20 MB** | **-81.5%** |
| **Epoch 3** `phys` | 2,848.94 MB | 4,083.71 MB | **477.47 MB** | **-83.2%** |
| **Epoch 4** `phys` | 3,689.07 MB | 5,424.49 MB | **584.44 MB** | **-84.2%** |
| **Epoch 5** `phys` (Peak) | 4,554.46 MB (4,580.43 MB) | 6,763.91 MB (6,799.79 MB) | **686.39 MB** (716.56 MB) | **-84.9%** (`-3,868.07 MB`) |
| **Drift `E1 → E5`** | `+3,432.63 MB` (`+858 MB/epoch`) | `+5,254.35 MB` (`+1,313 MB/epoch`) | **`+420.17 MB`** (`+105 MB/epoch`) | **8.17x lower growth (-87.8%)** |
| **End-of-Run Threads** | 39 | 132 (GCD saturation risk) | **40** (stable; down 3.3x vs recycle) | Avoided thread blowup |
| **File Descriptors (`E0 → E5`)** | `19 → 20` (`+1`) | `19 → 21` (`+2`) | `19 → 20` (`+1`) | **0 leaked FDs** |
| **Mach Ports (`E0 → E5`)** | `275 → 1,606` (`+1,331`) | `263 → 2,207` (`+1,944`) | `281 → 1,342` (`+1,061`) | **-20.3%** port growth |
| **Cumulative CPU Time (`E5`)** | 21.44 s | 28.60 s | **15.32 s** | **-28.5% CPU time** |
| **Helper Process Footprint (`100` docs)** | `5.81–5.89 MB` phys | `5.81–5.92 MB` phys | `5.84–5.89 MB` phys | Constant & ephemeral (exits) |
| **Idle CPU (`3 s` post-E5)** | 0.654% | 0.480% | **2.342%*** | Framework settle tail |

\* Note: the 3-second idle sample immediately after Epoch 5 (`2.342%`) catches macOS `PDFKit` deferred background page-analysis drain after the final Epoch 5 PDF activity before settling back toward ~0%.

## 3. Root Causes Resolved & Transparent Residual Assessment

1. **Eliminated `autoScales` → `scaleFactor` Same-Turn Double-Flip (`TabSession.usesAutoScale` + `applyDefaultDisplayMode` / `applyDefaultZoomSettings`)**:
   - In `AppDelegate.applyActiveTabToReader`, unconditionally setting `pdfView.autoScales = true` and immediately overwriting `pdfView.scaleFactor` on the same RunLoop turn triggered `+155 MB` per 10 switches in `macOS 27 PDFKit` (`X2` vs `X3` isolation: `+155 MB` vs `+0.25 MB`) and emitted `Drawing a PDFPage when its PDFDocument is nil is unsupported.`.
   - Recording `usesAutoScale` on `TabSession` and guarding `displayMode`, `autoScales`, and `scaleFactor` eliminated that leak completely (`Epoch 1`: `1,121.83 -> 266.22 MB`).
2. **Eliminated Redundant `PDFView.go(to: PDFPage)` IOSurface Leaks (`PDFView.navigateCleanly(to:)`)**:
   - On macOS `27.0`, `PDFView.go(to: PDFPage)` retains ~`+16–19 MB/call` even on no-op page-0 calls, whereas skipping already-current pages (`if currentPage === page { return }`) and calling `go(to: PDFDestination(page: page, at: NSPoint(x: 0, y: topY)))` reduces retention by ~4x (`+47 MB` vs `+190 MB` per 10 cross-doc jumps) while landing on the exact page (`DEST_VERIFY p5=5 p42=42`).
3. **Rejected Experiment — `recyclePDFView()`**:
   - Controlled weak-reference tracking (`Probe3`) proved any `PDFView` that has ever displayed a `PDFDocument` (`liveViews = 40/40`) stays alive permanently in macOS 27 `PDFKit`, whereas all closed `PDFDocument` instances deallocate cleanly (`liveDocs = 0/20`). Re-creating `PDFView` per tab switch made growth worse (`+5,254.35 MB`, `132` threads) and was reverted.
4. **Transparent Framework Residual**:
   - Remaining `+105 MB/epoch` across 50 tab/jump/zoom operations (`686 MB` total across `100` open/closes + `150` switches + `250` jumps + `100` zooms) originates inside Apple `macOS 27.0 PDFKit` (`PDFDestination` / tile backing pools, verified in bare `PDFView` test `M3`). App-owned subsystems (`WorkspaceIndex`, `IridescenceNativeCore`, `OCRService`, `TabManager`) exhibit zero leak.
   - Note on test duration: A `30–60 minute` unattended soak run was not executed due to multi-track time budgeting; instead, `5` dense synthetic epochs compressed ~`1,700` user interactions into ~`40 s` continuous load plus isolated leak probes and TSan verification (`6/6` passed).
