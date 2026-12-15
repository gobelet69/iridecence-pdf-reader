# Visual QA Parity Report (Phase III)

**Harness**: `benchmarks/phase3_visual_qa.sh` driving `VisualQAHarness.runComplete22StateSwiftVisualQA` across all four compiled bundles (`artifacts/baseline`, `artifacts/extreme`, `artifacts/extreme-v2`, `artifacts/extreme-v3`)  
**Outputs**: `qa/phase3-visual-qa/{baseline,extreme1,extreme2,extreme3}/*.png` & `window-layout.json` | **Summary JSON**: `benchmarks/results/phase3/visual_qa_phase3.json`

---

## 1. Methodology & Normalization Discovery
- Initial Visual QA captured `31` screens (`01..22` states + `19b`, `20b`, `21b` + `layout-{800,1024,1200}-{light,dark}`).
- First pass flagged dimension mismatches (`2446x1702`, `2400x1200`, `2892x1798`, `1800x1200`) and a ~10% tab-bar diff because macOS `cfprefsd` persists `UserDefaults` per bundle identifier (`com.iridecence.pdfreader{,.extreme,.extreme2,.extreme3}`), retaining `PrefDocumentTabsEnabled = 0` and earlier saved `MainWindowGeometry` frames for older bundles even under `HOME=` isolation.
- Re-ran the 4-way Visual QA with volatile Foundation `NSArgumentDomain` overrides (`-PrefDocumentTabsEnabled YES -ApplePersistenceIgnoreState YES "-NSWindow Frame MainWindowGeometry" "270 24 1200 600 0 0 1470 923 "`), leaving all persistent caches/preferences untouched and guaranteeing identical initial geometry and tab settings across all four apps.

---

## 2. Normalized Pixel & Layout Parity (`31 / 31` Screens)

- **`dim_match`**: **`31 / 31` (`100%`)** identical pixel dimensions across Baseline, Extreme I, Extreme II, and Extreme III.
- **`window-layout.json`**: Identical across all 4 versions (`failures = []`; `readerWidth` `335.5 / 543 / 719`, zoom `0.50833 / 0.82273 / 1.08939` at `800 / 1024 / 1200`).

### Pixel Diff Breakdown (`diff_pixels_gt4 / total_pixels %`)

| Screen Group | `Extreme III vs Extreme II` | `Extreme III vs Extreme I` | `Extreme III vs Baseline` | Explanation |
|---|---:|---:|---:|---|
| **`01-home-light`, `02-home-dark`** | **`0.000%`** | **`0.000%`** | **`0.000%`** | Pixel-identical |
| **`04..13` (Reader Light/Dark, Workspace, All 5 Sidebars, Multi-Tab Bar)** | **`0.000%`** | **`0.000%`** | **`0.000%`** | Pixel-identical across all 4 apps |
| **`18-document-info`, `19-ocr-running-hud`, `19b-ocr-result-panel`, `20/20b-settings`, `21-error-panel`** | **`0.000%`** | **`0.000%`** | **`0.000%`** | Pixel-identical across all 4 apps |
| **`16-palette-command-mode`** (`1240x814`) | **`0.000%`** (`MAE 0.000`) | **`0.000%`** | `97.033%` (`MAE 4.598`) | Baseline differs by uniform translucent Liquid Glass backdrop tint (`MAE 4.6/255`), visually inspected crisp |
| **`17-palette-workspace-search`** (`1240x734`) | **`0.000%`** (`MAE 0.000`) | **`0.000%`** | `94.684%` (`MAE 4.279`) | Same uniform translucent Liquid Glass backdrop delta vs Baseline |
| **`22-fullscreen-presentation-return`** | **`0.000%`** | `2.523%` | `2.523%` | Matches Extreme II pixel-for-pixel |
| **`layout-800-{light,dark}`**, **`layout-1200-light`** | **`0.000%`** | `0.000–0.456%` | `0.190–0.431%` | Exact match vs Extreme II; minor scrollbar fade vs older |
| **`layout-1024-{light,dark}`**, **`layout-1200-dark`** | `0.305–0.357%` | `0.350–0.357%` | `0.477–0.506%` | Overlay scroller fade animation timing |
| **`03-home-populated`**, **`14/15-palette-*`**, **`21b-debug-console`** | `0.346–2.729%` | `0.360–2.809%` | `0.393–2.609%` | Ephemeral temp UUID paths in `NSTemporaryDirectory()`, text cursor blink, log timestamps |

**Verdict**: **0 visual regressions** introduced in Iridescence PDF Reader Extreme III across Light Mode, Dark Mode, Liquid Glass, Home, Reader, Sidebars, Tabs, Palette, OCR, Settings, Error/Debug panels, Presentation Fullscreen return, and responsive window widths (`800/1024/1200`).
