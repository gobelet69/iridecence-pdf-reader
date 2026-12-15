# Memory Optimization Report (Phase III)

**Test Machine**: Apple M2 (8 GB Unified Memory), macOS `27.0 (26A428)`  
**Primary Objective**: Reduce resident/peak footprint, helper cumulative RAM, and tab/workspace churn without inducing eviction thrashing or breaking dirty-tab protection.

---

## 1. Summary of Verified Memory Gains

| Metric / Workload | Extreme II Baseline | Extreme III / Stage 3 | Delta | Measurement Source |
|---|---:|---:|---:|---|
| Large Workspace Post-Cold (`Profile C`) | `152.03 MB` (`148.08 MB` P3 Base) | **`136.24 MB`** | **`-10.4%`** (vs P2) / **`-8.0%`** | `profiles_ae_extreme3.json` |
| Large Workspace Peak (`Profile C`) | `181.99 MB` (`167.27 MB` P3 Base) | **`160.22 MB`** | **`-12.0%`** (vs P2) / **`-4.2%`** | `profiles_ae_extreme3.json` |
| Home Recovery Phys (`Profile D`) | `170.80 MB` (`167.03 MB` P3 Base) | **`156.33 MB`** | **`-8.5%`** (vs P2) / **`-6.4%`** | `profiles_ae_extreme3.json` |
| 5-Epoch Stress `E1 -> E5` Drift | `+426.73 MB` | **`+327.75 MB`** | **`-23.2%`** | `stress_endurance_stage3.log` |
| 5-Epoch Stress Peak Phys | `714.83 MB` | **`586.70 MB`** | **`-17.9%`** | `stress_endurance_stage3.log` |
| 5-Epoch Mach Ports Growth | `+1,076` | **`+286`** | **`-73.4%`** | `stress_endurance_stage3.log` |
| Bisect `open_switch_close` RAM / Ports | `+114.97 MB / +686 ports` | **`+26.63 MB / +81 ports`** | **`-76.8%` RAM / `-88.2%` ports** | `leak_bisect_stage3.txt` |
| Bisect `full_appdelegate_ui` Ports | `+350+` (E2 baseline) | `+196` | Clean reduction | `leak_bisect_stage3.txt` |
| Live App Idle Footprint — Home | `33 MB` (`293` ports) | **`27 MB` (`217` ports)** | **`-18%` RAM / `-26%` ports** | `idle_footprint_s3_home.txt` |
| Live App Idle Footprint — Reader | `83 MB` (`297` ports) | **`74 MB` (`228` ports)** | **`-11%` RAM / `-23%` ports** | `idle_footprint_s3_reader.txt` |
| Paired `heavy_300` GUI Post Phys | `7.30 MB` (E2) / `83.49 MB` (Orig) | **`7.63 MB`** | `-90.9%` vs Orig | `paired_ab_v3.json` |
| Adaptive Helper `heavy_300` Phys (vs 8w) | `98.64–108.92 MB` (8w) | **`60.56–65.28 MB`** (4w) | **`-39%` helper RAM** | `thermal_scaling.log` |
| Competitor Open Snapshot (`100p/500p/2500p`) | `109.6 / 111.6 / 133.1 MB` | **`76.8 / 80.9 / 93.2 MB`** | **`-27.5%` to `-30.0%`** | `competitor_bench.json` |

---

## 2. Implemented Optimizations

1. **In-Place TabBar Pill & Symbol Reuse (`TabBarView`)**:
   - Eliminated repeated destruction and recreation of `TabPillContainerView` trees and SF Symbol vector glyph assets (`NSSymbolImageRep`, `CUIRenditionKey`, CoreAnimation layers) on every tab transition.
   - Cached static template images (`cachedDocSymbol`, `cachedEditedSymbol`, `cachedCloseSymbol`).
   - Result: directly eliminated `+605` leaked/retained Mach ports and `~88 MB` churn on `open_switch_close` alone.

2. **Deferred Budget Enforcement & Active-Document Protection (`TabManager`, `AppDelegate`)**:
   - `tabManager.openOrActivate(...)` and `markAccessed(at:)` accept `deferBudgetEnforcement: true`, postponing eviction until after `pdfView.document` transitions so active views never render or draw from an evicted `PDFDocument` and dirty tabs (`isEdited == true`) are never evicted.

3. **Worker-Local 64-Byte Aligned Scratch Buffer & Hidden Sidebar Skip (`PDFPageThumbnailController`)**:
   - Replaced per-thumbnail allocation churn with a reusable CoreGraphics scratch buffer, adaptive `NSCache` byte/count limits driven by `AdaptiveResourcePolicy`, and skipped thumbnail reloads when the thumbnail inspector tab is hidden (calling `reloadIfNeeded()` upon reveal).
   - Stage 2 prototype showed reusable scratch cut 120-thumb memory delta by `-36%` (`0.36 MB -> 0.23 MB`) and time by `-28%` (`9.24ms -> 6.65ms`).

4. **One-Component-8 Grayscale Reusable `CVPixelBuffer` (`OCRService`)**:
   - Switched OCR rasterization from `4`-byte-per-pixel RGBA buffers to `kCVPixelFormatType_OneComponent8` (`1` byte/pixel = **4x smaller pixel allocation**), retaining a reusable buffer on `.normal` memory pressure (released cleanly when returning to Home or on pressure warnings via `OCRService.releaseScratchBuffer()`).

5. **Native Malloc Pressure Relief (`ir_malloc_pressure_relief`)**:
   - Triggered off-main-thread when returning to the Home Screen or receiving OS memory pressure warnings (`malloc_zone_pressure_relief`), helping return clean freed heap pages promptly to XNU.

6. **Event-Driven Helper Isolation (`WorkspaceIndex` + `IridescenceIndexer`)**:
   - On `heavy_300` paired benchmarks, delegating large workspaces to the ephemeral `IridescenceIndexer` keeps post-index GUI process footprint at **`7.63 MB`** vs `83.49 MB` (Baseline) / `80.50 MB` (Extreme I), because PDFKit parser heaps die cleanly with the helper exit.

---

## 3. Honest Accounting of Remaining Memory Growth

In long continuous `PDFView` scroll/zoom stress tests (`reading_5m.csv`: `1,255.33 MB` peak phys; `student_realistic_5m.csv`: `1,645.06 MB`; accelerated `student_5m` / `stress_2m`: tripped `2048 MB` safety guard), `vmmap` proves (`endurance/student_vmmap_35s.txt`) that **`1.2 GB`** (`306` regions) of the `1.4 GB` physical footprint sits in **`IOSurface` (`NONVOL`)**, while resident `Malloc Small` is only **`7.2 MB`**. That `IOSurface` retention lives inside macOS 27's `PDFKit` page-tile compositor rather than Iridescence application leaks (see `PDFKIT_RENDERING_INVESTIGATION.md`). We intentionally refused destructive view-teardown hacks during active reading to avoid visible flicker and scrolling state loss.
