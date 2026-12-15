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
- **Stage 2 (P0 Deep Investigations)**: `DONE` (`0bd340f`)
- **Stage 3 (Core Adaptive Architecture, TabBar/Mach-Port, OCR, Event-Driven Helper)**: `DONE`
  - [x] Portable `-mcpu=apple-m1` flags (`Package.swift`, `project.pbxproj`) + `ir_is_ascii_fast` dispatch (`len < 256` ASM, `>= 256` C+NEON) + 128 KB stream buffer.
  - [x] `HardwareCapabilities`, `AdaptiveResourcePolicy`, `PerformanceSignposts` (`OSSignposter`).
  - [x] `TabBarView` in-place pill reuse & cached SF Symbols + `TabManager` protected active doc eviction + `PDFPageThumbnailController` reusable scratch buffer & visibility skip + `AppDelegate` `lastSavedReadingPositions` dedup & zoom/scale guards.
  - [x] `OCRService` reusable grayscale `CVPixelBuffer` (`OneComponent8`) with COW fallback.
  - [x] `WorkspaceIndex` event-driven helper IPC (`DispatchSemaphore` + `terminationHandler`, zero polling) + `batchPauseMs` thermal throttling in `IridescenceIndexer`.
  - [x] `63/63` Swift tests pass (`58` existing + `5` `Phase3AdaptiveTests`), `xcodebuild` Release passes.
- **Stages 4–6 (Compiler/LTO/PGO, Security/Fuzzing, Fluidity/Energy/Endurance, Competitor/Visual QA, Extreme III Bundle & Reports)**: `PENDING PLAN REVIEW`

## 4. Latest Validated Results (Stage 3 vs Stage 1 Baseline `e0d3109`)
- **Tests**: `63/63` Swift tests pass; `xcodebuild -configuration Release ARCHS=arm64` exits 0.
- **Profiles A–E (median of 3 runs)**:
  - Profile A: `43.95ms` → **`24.30ms`** (`-44.7%`)
  - Profile B (Student Multi-Tab): `1048.57ms` → **`306.16ms`** (`3.42x` faster)
  - Profile C cold / warm / 3-search: `7980.54ms` → **`6796.73ms`** (`-14.8%`); `57.29ms` → **`40.88ms`** (`-28.6%`); `1.97ms` → **`0.70ms`** (`2.8x` faster)
  - Profile C RAM post-cold / peak: `148.08 / 167.27 MB` → **`136.24 / 160.22 MB`**
  - Profile D (Sustained Reuse) / HomePhys: `537.53ms` → **`416.60ms`** (`-22.5%`); `167.03 MB` → **`156.33 MB`**
  - Profile E: `48.46ms` → **`42.14ms`** (`-13.0%`)
- **Endurance 5-Epoch**:
  - `E1→E5` drift: `+426.73 MB` → **`+327.75 MB`** (`-23.2%`), peak `714.83 MB` → **`586.70 MB`** (`-17.9%`), CPU `22.47s` → **`15.12s`** (`-32.7%`)
  - Mach ports delta: `+1,076` → **`+286`** (`-73.4%`!)
  - `open_switch_close` bisect: `+114.97 MB / +686 ports` → **`+26.63 MB / +81 ports`** (`-76.8%` RAM, `-88.2%` ports)
  - Post-E5 Idle CPU: `2.904%` → **`0.521%`** (`-82.1%`)
- **Paired OCR (`text_100p.pdf` p0, 3x7 rounds)**: Extreme II median `64.15ms` → Stage 3 median **`59.12ms`** (`-7.8%`, `143` chars exact match).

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
