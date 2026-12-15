# PHASE III HANDOFF — Iridescence PDF Reader Extreme III

**Last Updated**: 2026-12-15  
**Repository**: `/Users/theodeville/Projets/Iridescence-Extreme`  
**Branch**: `experimental/extreme-adaptive-efficiency`  
**Base Commit / Tag**: `e0d3109` (`phase3-start`, Extreme II)  
**Target Artifact**: `artifacts/extreme-v3/Iridescence PDF Reader Extreme III.app` (`com.iridecence.pdfreader.extreme3`, `iridescence-reader-extreme3`)

---

## 1. Objectives
Build **Iridescence PDF Reader Extreme III**, an adaptive Apple Silicon (M1–M5+, Standard/Pro/Max/Ultra, ARM64 native, macOS 26.0+) evolution of Extreme II optimizing real-world responsiveness, memory efficiency across 8–64+ GB Macs, endurance stability, UI frame pacing, energy efficiency, thermal adaptation, security, and maintainability.

## 2. Absolute Constraints
- **Zero regressions**: Preserve all features, visual identity, accessibility, PDF integrity, annotations, bookmarks, and search recall (`0` false negatives).
- **Portability**: ARM64 native, macOS 26.0+ deployment target, zero Intel/Rosetta, zero M2-only assumptions or unguarded post-M1 ISA instructions; dynamic capability detection via public APIs only.
- **Isolation**: Never modify `/Users/theodeville/Projets/Iridescence/iridecence-pdf-reader`, `~/Documents/MASTER`, `/Applications/*`, global system config, or `artifacts/{baseline,extreme,extreme-v2}`. Never `git push`.
- **Clean security/privacy**: Zero private APIs in final build, zero telemetry, zero permanent daemons, zero sudo/permission bypasses. Keep Swift scratch paths in `/tmp`.

## 3. Task Status Summary
- **Stage 1 (Setup & Baseline)**: `DONE` (`526e542`)
- **Stage 2 (P0 Deep Investigations)**: `DONE`
  - [x] Step 2.1: Apple Silicon ISA & macOS 26+ static compatibility audit.
  - [x] Step 2.2 / 2.2b: Deep PDFKit / IOSurface / Mach-port root-cause bisection.
  - [x] Step 2.3: Hybrid renderer A–E evaluation (PDFKit Opt, CoreGraphics, Metal, Virtualized, Helper cost sweep).
  - [x] Step 2.4: OCR breakdown & 30s idle CPU/wakeups diagnosis.
- **Stages 3–6 (Implementation, Hardening, Verification, Final Delivery)**: `PENDING PLAN REVIEW`

## 4. Latest Validated Results (Stages 1 & 2)
- **Host Env**: Apple M2 (4P+4E, 8 GB RAM), macOS `27.0` (`26A428`), Swift `6.4.4`, Clang `21.0.0`, AC Power (90%), `powermetrics` requires root (unavailable without sudo).
- **Stage 1 Baseline (`e0d3109`)**: `58/58` Swift tests pass. Profiles A–E (median of 3): A=`43.95ms`, B=`1048.57ms`, C_cold=`7980.54ms`, C_warm=`57.29ms`, C_search3=`1.97ms`, C_phys=`148.08MB`, C_peak=`167.27MB`, D=`537.53ms`, HomePhys=`167.03MB`, E=`48.46ms`. 5-epoch endurance: `+426.73MB` (`262.38 -> 689.11MB`, peak `714.83MB`, ports `261 -> 1337`, `idle_cpu=2.904%`).
- **Step 2.1 ISA & macOS 26+ Audit**: `Iridescence` (`213,522` lines) & `IridescenceIndexer` (`10,422` lines) are thin `arm64`, `minos 26.0`, `sdk 27.2`, `0` post-M1 instructions, `0` suspicious private symbols. `-mcpu=apple-m1` produces identical `iridx_simd.o` / `iridx_store.o` codegen vs `-mcpu=apple-m2` with `-2.15%` median runtime delta across 58 microbench cases. `is_ascii_c_neon` (`93.6 GB/s`) > `is_ascii_arm64_asm` (`85.7 GB/s`); `find_ci_decoy_c_neon` (`1.33 GB/s`) > `find_ci_decoy_arm64_asm` (`1.18 GB/s`).
- **Step 2.2 / 2.2b PDFKit & Mach-Port Root Cause**:
  - `phase3_leak_bisect.swift` (5 epochs): `ws_only` (`-0.50 MB, +1 port`), `ocr_only` (`+6.75 MB, +5 ports`), `open_close_only` (`+29.53 MB, +2 ports`), `open_switch_close` (`+114.97 MB, +686 ports`), `single_doc_nav_zoom` (`+297.63 MB, +97 ports, +16 threads`).
  - `phase3_pdfkit_rootcause.swift`: `switch_default` (`+100.05 MB, +723 ports`) vs `switch_keep_docs_loaded` (`+254.70 MB, +66 ports`) vs `switch_no_force_align` (`+125.97 MB, +2 ports`!). `vmmap`/`heap` at E3/E5 show `IOSurface` = `200.5–286.1 MB` (`64–84` regions), `Malloc Small` = `110–123 MB` (`50,110 CUIRenditionKey`, `6,139 NSSymbolImageRep/CUINamedVectorGlyph` from repeated `TabBarView.rebuild` / toolbar updates), and `leaks` reports `NSXPCConnection` / `dispatch_mach_t` cycles.
- **Step 2.3 Hybrid Renderer A–E**:
  - **Arch A (PDFKit Opt)**: `p50=1.45ms, p95=2.74ms, p99=4.42ms`, `phys_end=555.88MB, peak=1127.33MB, ports=+31`.
  - **Arch B (CoreGraphics)**: 50 full pages @ 2x `p50=0.70ms, p95=1.11ms, +9.27MB, +9 ports`; 120 thumbs `fresh=9.24ms (+0.36MB)` vs `reusable_scratch=6.65ms (+0.23MB)` (`-28%`). Lacks PDFKit selection/annotations/forms/accessibility for main canvas.
  - **Arch C (Metal `MTLTexture`)**: `p50=1.56ms, p95=2.35ms, +26.1MB, +24 ports` — slower & heavier than CoreGraphics.
  - **Arch D (Virtualized Cancel)**: Skipped `32/119` stale renders, `-25.6%` CPU (`0.234s -> 0.174s`).
  - **Arch E (Helper Cost)**: Helper spawn+init costs `~230ms` (`tiny_5`: `176.6ms` in-proc vs `406.5ms` helper; `small_15`: `353.3ms` vs `412.0ms`; `ws_1000`: `144.3ms` vs `197.0ms`; `heavy_300`: `9336ms` in-proc vs `5594ms` helper). Helper worker sweep on `heavy_300`: `1w=18.6s/22MB`, `2w=9.0s/28MB`, `4w=5.04s/62MB` (optimal knee), `6w=4.50s/65MB`, `8w=4.23s/112MB`.
- **Step 2.4 OCR & Idle**:
  - **OCR**: `v4_cvpixelbuffer_gray8` (`OneComponent8` reusable `CVPixelBuffer`) is the **only** variant with `exact_text_match_v0 = true` across all 3 fixtures (EN `69.00ms` vs Extreme II `82.95ms` = `-16.8%`; FR `96.59ms` vs `105.35ms`; Scanned `178.07ms` vs `185.17ms` v0) and 4x less pixel memory.
  - **Idle 30s**: `0.0%` CPU for `0–15s`, then spikes (`14.5%–28.1%`) at `20–30s` traced via `sample` to `PDFView visiblePagesChanged:` -> `PDFPageAnalyzerV2` -> `VNRecognizeDocumentsRequestRevision1` (`com.apple.anef.p4`, `26 MB` neural peak). Also `WorkspaceIndex.swift:1010` uses `usleep(10_000)` polling during helper wait.

## 5. Rejected Experiments (Stage 2 Evaluations)
- **Metal full-page texture blit (Arch C)**: Slower (`1.56ms` vs `0.70ms` CoreGraphics) and higher memory/Mach ports (`+26.1 MB`, `+24 ports`) for static PDF tiles.
- **Full-canvas CoreGraphics replacement of PDFView (Arch B)**: Unacceptable functional gaps (no native text selection, annotations, AcroForms, links, accessibility); adopt Arch B **only** for offscreen thumbnails/OCR.
- **8-worker indexing on 8 GB M2**: Nearly doubles helper RAM (`112 MB` vs `62 MB`) for minimal wall-time gain (`4.23s` vs `5.04s`).

## 6. Open Problems
1. `TabBarView` + `AppDelegate` tab switching (`open_switch_close`) generates `+723` Mach ports & `6,139` `NSSymbolImageRep` allocations; `PDFView` continuous navigation+zoom retains `200–286 MB` of `IOSurface` tiles.
2. `PDFPageAnalyzerV2` triggers delayed ANE/Vision CPU spikes (`14.5–28.1%`) on idle PDFView pages (`idle_cpu=2.904%` in StressEndurance).
3. `WorkspaceIndex.swift:1010` polls helper subprocess with `usleep(10_000)`.

## 7. Next Exact Action
Hand back to Planning Model for Cycle 3 plan covering `HardwareCapabilities`, `AdaptiveResourcePolicy`, `TabBarView`/navigation/Mach-port fixes, OCR `CVPixelBuffer` grayscale upgrade, event-driven helper IPC, adaptive indexing thresholds, compiler/LTO/PGO & C/NEON/ASM evaluation, security/fuzzing/sanitizers, endurance (5m–8h), competitor benchmarks, Visual QA, Extreme III bundle, and reports.

## 8. Resume Commands
```bash
cd ~/Projets/Iridescence-Extreme
git status -sb && git log -n 3 --oneline
cat PHASE3_HANDOFF.md
swift test --scratch-path /tmp/iridescence-p3-test
```
