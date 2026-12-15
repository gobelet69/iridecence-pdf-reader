# PDFKit Rendering & Memory Retention Investigation (Phase III)

**Investigation Harness**: `phase3_pdfkit_probe.swift`, `phase3_leak_bisect.swift`, `phase3_pdfkit_rootcause.swift`  
**Host Framework**: `/System/Library/Frameworks/PDFKit.framework/Versions/A/PDFKit` (`current version 1537.2.4`) on macOS `27.0 (26A428)`  
**Data Sources**: `benchmarks/results/phase3/pdfkit_investigation/*`, `benchmarks/results/phase3/endurance/student_vmmap_35s.txt`, `benchmarks/results/phase3/stage3_eval/leak_bisect_stage3.txt`

---

## 1. Objective
Extreme II retained `+424.63 MB` (`+426.73 MB` reproduced baseline) across a 5-epoch endurance stress harness and `1,337` Mach ports (`+1,076` delta). Phase III isolated every subsystem (`WorkspaceIndex`, `OCRService`, `PDFDocument` open/close, `TabManager`/`TabBarView` switching, `PDFPageThumbnailController`, `PDFView` page jumps/zooms, AppKit `NSWindow` backing) to distinguish **true leaks**, **app-level UI churn**, **bounded caches**, and **system PDFKit `IOSurface` retention**.

---

## 2. Subsystem Isolation & Root-Cause Bisection

### 2.1 Subsystem Isolation (`pdfkit_investigation/leak_bisect.txt` & `rootcause.json`)
- **`ws_only`**: `-0.50 MB`, `+1` port -> Clean.
- **`ocr_only`**: `+6.75 MB`, `+5` ports -> Bounded (`Vision`/Metal model warm).
- **`open_close_only`** (pure `PDFDocument` churn): `+29.53 MB`, `+2` ports -> Bounded minor CoreFoundation/CG PDF overhead.
- **`open_switch_close` (Extreme II baseline)**: **`+114.97 MB`, `+686` Mach ports** -> **Critical app defect found**.
  - `switch_default` vs `switch_no_force_align` proved **`+100.05 MB` & `+723` ports** collapsed to `+2` ports when skipping repeated toolbar/chrome/tab-pill view rebuilds (`vmmap` / `heap` inspection: `50,110 CUIRenditionKey`, `6,139 NSSymbolImageRep / CUINamedVectorGlyph`, `1,552` CoreAnimation regions, `Malloc Small = 110–123 MB`).
- **Stage 3 Fix Effect (`leak_bisect_stage3.txt`)**: After `TabBarView` in-place pill reuse and cached SF symbols, `open_switch_close` dropped to **`+26.63 MB` / `+81` ports** (`-76.8%` RAM, `-88.2%` Mach ports).

### 2.2 Continuous Navigation & Zoom Growth (`bare_pdfview` vs `AppDelegate`)
Controlled 5-epoch bisection (`pdfkit_investigation/rootcause.json`):

| Mode (5 epochs) | E1 Phys (MB) | ELast Phys (MB) | `dPhys E1->ELast` | `dPorts` | Threads (E1->ELast) |
|---|---:|---:|---:|---:|---:|
| `baseline_appdelegate` | `132.86` | `392.89` | **`+260.03 MB`** | `+57` | `18 -> 33` |
| `bare_pdfview_same_loop` (zero Iridescence chrome) | `156.13` | `549.70` | **`+393.58 MB`** | `+41` | `19 -> 33` |
| `appdelegate_no_autoscales_flip` | `141.95` | `392.41` | `+250.45 MB` | `+61` | `17 -> 32` |
| `appdelegate_no_thumbs` | `128.88` | `388.39` | `+259.52 MB` | `+61` | `18 -> 34` |
| `appdelegate_scroll_nav` | `167.16` | `547.63` | `+380.47 MB` | `+63` | `17 -> 33` |

Crucially, **bare `PDFView` alone grew MORE (`+393.58 MB`) than full `AppDelegate` (`+260.03 MB`)** under the exact same page jumps/zooms, confirming the remaining tile footprint originates inside Apple `PDFKit`!

### 2.3 `vmmap` Proof Under Endurance (`endurance/student_vmmap_35s.txt`)
Inspecting a live accelerated student run at `35s` (`phys_footprint = 1.4 GB`):
- **`IOSurface`**: **`1.2 GB` virtual / `1.2 GB` resident / `1.2 GB` swapped / `1.2 GB` `NONVOL`** across `306` regions!
- **`IOAccelerator (graphics)`**: `17.0 MB` resident / `17.0 MB` `NONVOL` (`158` regions).
- **`Malloc Small`**: `7,248 KB` (`~7.1 MB`) resident!

Because `PDFPageLayerTile` marks backing `IOSurface` allocations **non-volatile (`NONVOL`)**, XNU's compressor/pager cannot evict or purge those backing tiles when idle until the `PDFView` / document session is closed or window backing releases. Notably, even though Apple `PDFKit` compresses (`1.2G swapped` = compressed in macOS accounting or zram/swap) inactive tiles, physical/dirty footprint stays elevated while the same `PDFView` churns pages continuously.

### 2.4 Secondary Finding: `PDFPageAnalyzerV2` Background ANE Scan
In `ocr_idle/idle_sample_5s.txt` and `fluidity_energy/idle_footprint_s3_reader.txt`, macOS `PDFKit` schedules `__31-[PDFView visiblePagesChanged:]_block_invoke` -> `PDFPageAnalyzerV2` -> `VNRecognizeDocumentsRequestRevision1` (`com.apple.anef.p4`, adding `26 MB` neural footprint and temporary CPU bursts `20–30s` after page display). Once finished (`~60–75s`), CPU returns to **`0.026–0.041%`**. This behavior is internal to macOS `27.0` `PDFKit` (`Live Text` / document analysis) and cannot be disabled cleanly without losing expected macOS PDF text selection/Live Text semantics or touching private SPI (`_displays...` avoided per Phase III rules).

### 2.5 Minor Known Warning
The console message `Drawing a PDFPage when its PDFDocument is nil is unsupported.` still fires once during synthetic `StressEndurance` stress cycling when `AppDelegate` detaches pages asynchronously during rapid loop teardown; it caused zero crashes, zero data loss, and zero visual defects across `63/63` unit tests and `31/31` Visual QA screens.
