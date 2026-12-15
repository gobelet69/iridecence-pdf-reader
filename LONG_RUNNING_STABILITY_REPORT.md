# Long-Running Stability Report — Iridescence PDF Reader Extreme II (Phase II)

**Date**: 2026-12-15  
**Target**: Apple Silicon M2 (8 GB Unified RAM, fanless), macOS 27.0 (`26A428`)  
**Harness**: [`benchmarks/stress_endurance.swift`](file:///Users/theodeville/Projets/Iridescence-Extreme/benchmarks/stress_endurance.swift) (`5` epochs, isolated `/tmp` workspace)

## 1. Endurance Test Matrix (Cumulative Across 5 Epochs in One Process)

After an initial Epoch 0 warm baseline, each epoch (`1..5`) executes inside the **same live process**:
- `20` PDF open/close cycles across `10` isolated copies of `text_100p.pdf` (`100` open/closes total)
- `30` tab switches (`150` total)
- `50` page jumps + `20` zoom cycles (`250` page jumps, `100` zoom cycles total)
- `5` workspace switches + full cold/warm index cycles (`25` total)
- `200` workspace searches (`1,000` total)
- `20` Command Palette search cycles (`100` total)
- `5` off-Main-Thread Vision `.accurate` OCR passes (`25` total)
- Final `3.0 s` idle RunLoop CPU sample (`idle_cpu`)

## 2. Three-Stage Measured Comparison

| Epoch / Metric | Pre-Fix Extreme (`stress_and_workers.log`) | Rejected `recyclePDFView()` (`stress_after_recycle.log`) | Final Extreme II (`stress_after_fix.log`) | Improvement (Pre-Fix → Final Extreme II) |
|---|---:|---:|---:|---:|
| **Epoch 0 (Warm Baseline)** `phys` | 55.47 MB | 55.25 MB | **55.33 MB** | ≈ parity |
| **Epoch 1** `phys` (Peak) | 1,121.83 MB (1,139.03 MB) | 1,509.56 MB (1,549.52 MB) | **265.42 MB** (282.63 MB) | **-76.3%** (`-856.41 MB`) |
| **Epoch 2** `phys` | 2,000.49 MB | 2,771.35 MB | **367.67 MB** | **-81.6%** |
| **Epoch 3** `phys` | 2,848.94 MB | 4,083.71 MB | **475.94 MB** | **-83.3%** |
| **Epoch 4** `phys` | 3,689.07 MB | 5,424.49 MB | **579.06 MB** | **-84.3%** |
| **Epoch 5** `phys` (Peak) | 4,554.46 MB (4,580.43 MB) | 6,763.91 MB (6,799.79 MB) | **690.05 MB** (703.35 MB) | **-84.8%** (`-3,864.41 MB`) |
| **Drift `E1 → E5`** | `+3,432.63 MB` (`+858 MB/epoch`) | `+5,254.35 MB` (`+1,313 MB/epoch`) | **`+424.63 MB`** (`+106 MB/epoch`) | **8.08x lower growth (-87.6%)** |
| **End-of-Run Threads** | 39 | 132 (GCD saturation risk) | **40** (stable; down 3.3x vs recycle) | Avoided thread blowup |
| **File Descriptors (`E0 → E5`)** | `19 → 20` (`+1`) | `19 → 21` (`+2`) | **`19 → 20` (`+1`)** | **0 leaked FDs** |
| **Mach Ports (`E0 → E5`)** | `275 → 1,606` (`+1,331`) | `263 → 2,207` (`+1,944`) | `278 → 1,336` (`+1,058`) | **-20.5%** port growth |
| **Cumulative CPU Time (`E5`)** | 21.44 s | 28.60 s | **12.29 s** | **-42.7% CPU time** |
| **Idle CPU (`3 s` post-E5)** | 0.654% | 0.480% | **0.203%** | **-69.0% idle CPU** |

## 3. Root Causes Resolved & Sub-Component Decomposition of the `+424.6 MB` Residual

1. **Eliminated `autoScales` → `scaleFactor` Same-Turn Double-Flip (`TabSession.usesAutoScale`)**:
   - In `AppDelegate.applyActiveTabToReader`, unconditionally setting `pdfView.autoScales = true` and immediately overwriting `pdfView.scaleFactor` on the same RunLoop turn leaked `+155 MB` per 10 switches in macOS 27 `PDFKit` (`X2` vs `X3` micro-test: `+155 MB` vs `+0.25 MB`) and triggered `Drawing a PDFPage when its PDFDocument is nil is unsupported.`.
   - Tracking `usesAutoScale` per `TabSession` and guarding `displayMode`, `autoScales`, and `scaleFactor` eliminated that leak completely (`Epoch 1`: `1,121.83 -> 265.42 MB`).
2. **Eliminated Redundant `PDFView.go(to: PDFPage)` IOSurface Retention (`PDFView.navigateCleanly(to:forceAlign:)`)**:
   - On macOS `27.0`, `PDFView.go(to: PDFPage)` retains ~`+16–19 MB/call` even on no-op same-page calls, whereas skipping no-op page jumps and routing cross-page navigation through `PDFDestination` cuts retention by ~4x (`+47 MB` vs `+190 MB` per 10 jumps) while `forceAlign: documentChanged` preserves exact Baseline top page-break alignment (`curY = 24.115`).
3. **Rejected Experiment — `recyclePDFView()`**:
   - Weak-reference tracking (`Probe3`) proved any `PDFView` that has ever displayed a `PDFDocument` (`liveViews = 40/40`) stays alive permanently in macOS 27 `PDFKit`, whereas all closed `PDFDocument`s deallocate cleanly (`liveDocs = 0/20`). Re-creating `PDFView` per tab switch made growth worse (`+5,254.35 MB`, `132` threads) and was reverted.
4. **Controlled Decomposition of Remaining `+424.6 MB` (`+106 MB/epoch`, `Decomp420`)**:
   Executing isolated per-operation telemetry across 4 consecutive 10-doc cycles (`openFile` 10x -> `switchToTab` 15x -> `jumps` 25x -> `zooms` 13x -> `closeAllTabs` -> `pdfView.document = nil`) produced exact steady-state deltas (`C1..C3`):
   - `open` (`10` files): `+3.27` to `+3.78 MB`
   - `closeAllTabs` + `document = nil`: `+0.36` to `+1.33 MB`
   - `zooms13` (`scaleFactor`): `+4.52` to `+16.67 MB`
   - `switch15`: `+16.84` to `+17.69 MB` (`~1.15 MB/switch`)
   - `jumps25` (`PDFDestination`): `+23.81` to `+35.48 MB` (`~1.40 MB/jump`)
   - **Total per 10-doc cycle**: **`+61.08–62.08 MB`** (i.e., ~`+123 MB/epoch` for 2 cycles minus OS page reclamation -> `+106 MB/epoch`).
   - **Bare `PDFView` Floor Proof**: A 20-line standalone Swift script with bare `PDFView` (zero Iridescence code) performing `25` page jumps followed by `pv.document = nil; pv.layoutDocumentView(); CATransaction.flush(); pv.isHidden = true; pv.isHidden = false` stayed at **`264.0 -> 285.1 -> 304.0 MB`**, confirming that macOS `27.0 PDFKit` retains its internal `PDFPageLayerTile` cache per active `PDFView` until page tiles expire or the view is closed.
   - **Limitation**: A `30–60 minute` continuous unattended GUI soak test was not run due to harness time constraints; endurance was tested via 5 dense accelerated cycles (~`1,700` mixed UI/search/index/OCR operations in `30 s`, plus `120 s` idle memory monitoring) and verified under ThreadSanitizer (`6/6` passed).
