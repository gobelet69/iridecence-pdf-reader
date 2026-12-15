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
- **Stage 1 (Setup & Baseline)**: `DONE`
  - [x] Branch `experimental/extreme-adaptive-efficiency` and tag `phase3-start` created at `e0d3109`.
  - [x] Artifact checksums & original repo state (`b7989c2`, clean) recorded.
  - [x] `PHASE3_HANDOFF.md`, `PHASE3_TASKS.md`, and 17 Phase III skills created.
  - [x] Environment snapshot (`environment_baseline.json`), `58/58` Swift tests passed, and Extreme II baseline reproduced.
- **Stage 2 (P0 Deep Investigations)**: `IN PROGRESS`
  - [ ] Step 2.1: Apple Silicon ISA & macOS 26+ static compatibility audit.
  - [ ] Step 2.2: Deep PDFKit / IOSurface / Mach-port root-cause investigation.
  - [ ] Step 2.3: Hybrid renderer A–E evaluation (PDFKit Opt, CoreGraphics, Metal, Virtualized, Helper cost).
  - [ ] Step 2.4: OCR breakdown & idle CPU/wakeups diagnosis.
- **Stages 3–6 (Implementation, Hardening, Verification, Final Delivery)**: `PENDING PLAN REVIEW` after Stage 2.

## 4. Latest Validated Results (Phase III Local Baseline on `e0d3109`)
- **Host Env**: Apple M2 (4P+4E, 8 GB RAM), macOS `27.0` (`26A428`), Swift `6.4.4`, Clang `21.0.0`, AC Power (90%), `powermetrics` requires root (unavailable without sudo).
- **Tests**: `58/58` Swift tests pass.
- **Profiles A–E (median of 3 runs)**: A=`43.95 ms`, B=`1048.57 ms`, C_cold=`7980.54 ms`, C_warm=`57.29 ms`, C_search3=`1.97 ms`, C_phys=`148.08 MB`, C_peak=`167.27 MB`, D=`537.53 ms`, HomePhys=`167.03 MB`, E=`48.46 ms`.
- **Endurance 5-epoch**: E0=`55.33 MB` → E1=`262.38 MB` → E5=`689.11 MB` (`+426.73 MB` E1→E5, peak `714.83 MB`, threads `14→41`, ports `261→1337`, `idle_cpu=2.904%`).
- **Native microbench**: `is_ascii_c_neon` (`93.6 GB/s` @ 64K) > `is_ascii_arm64_asm` (`85.7 GB/s`); `find_ci_decoy_c_neon` (`1.33 GB/s`) > `find_ci_decoy_arm64_asm` (`1.18 GB/s`).

## 5. Rejected Experiments
*(None yet in Phase III; inherited Phase II rejections include `recyclePDFView()` which caused `+5,254 MB` growth and `132` threads.)*

## 6. Open Problems
1. Residual `+424.63 MB` 5-epoch endurance growth (`+106 MB/epoch`) and `+1,058` Mach port growth in `PDFKit` (`PDFView` navigation/zoom/tab switch).
2. M2-specific compiler flags (`-mcpu=apple-m2`) in `Package.swift`, `build_extreme_v2.sh`, `Iridescence.xcodeproj` must be audited for M1+ ISA safety.
3. Static fixed thresholds (`maxResidentCleanDocuments`, `24 MB` thumbnail cache, `4 MB / 8 PDFs` helper threshold, fixed worker caps) need `HardwareCapabilities` + `AdaptiveResourcePolicy`.
4. OCR latency (`78.12 ms` vs Original `68.72 ms`) and idle CPU (`0.203%` + `usleep(10_000)` helper wait loop).
5. Missing real energy profiling, UI frame pacing (p50/p95/p99), thermal adaptation, and multi-hour endurance verification.

## 7. Next Exact Action
Run Step 2.1 (`benchmarks/phase3_isa_audit.sh`) for Apple Silicon M1–M5+ ISA portability and macOS 26+ static compatibility audit, then Steps 2.2–2.4.

## 8. Resume Commands
```bash
cd ~/Projets/Iridescence-Extreme
git status -sb && git log -n 3 --oneline
cat PHASE3_HANDOFF.md
swift test --scratch-path /tmp/iridescence-p3-test
```
