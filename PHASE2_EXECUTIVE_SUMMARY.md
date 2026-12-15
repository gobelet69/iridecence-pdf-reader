# IRIDESCENCE PDF READER EXTREME II — PHASE II EXECUTIVE SUMMARY

**Date**: 2026-12-15  
**Target Machine**: MacBook Air M2 (2022, fanless 4P+4E, 8 GB Unified RAM), macOS `27.0` (`26A428`), Xcode `27.2` / Swift `6.4.2` / Apple Clang `21.0.0`  
**Branch**: `experimental/extreme-hardening` (clone: `/Users/theodeville/Projets/Iridescence-Extreme`)  
**Shipped Application**: `/Users/theodeville/Projets/Iridescence-Extreme/artifacts/extreme-v2/Iridescence PDF Reader Extreme II.app` (`com.iridecence.pdfreader.extreme2`, URL scheme `iridescence-reader-extreme2`)

---

## 1. Mission Outcome

Phase II audited every Phase I claim, diagnosed and fixed the critical real-world cold-indexing and endurance memory anomalies, eliminated silent Unicode search and UI-cache correctness bugs, hardened C/ARM64/Swift concurrency safety under sanitizers and fuzzing, tuned fanless M2 performance across all 5 user profiles (`A–E`), and delivered **Iridescence PDF Reader Extreme II** cleanly isolated from the untouched Baseline and original repository.

### Headline Metrics (`Extreme I` → `Extreme II` & vs `Original`)

| Metric | Original (`ef4c5da`) | Extreme I (`702ac33`) | **Extreme II (`extreme-v2`)** | Delta |
|---|---:|---:|---:|---|
| **Global Performance Score** *(Original = 100)* | 100.00 | 271.30 | **390.19** | **+43.8% vs Extreme I** |
| **Real-World Score (No Microbenchmarks)** | 100.00 | 173.70 | **304.12** | **+75.1% vs Extreme I** |
| **Cold Index GUI Peak (`300` heavy PDFs / `8.3k` pp)** | 86.99 MB | 122.30 MB | **37.97 MB** *(7.4–7.7 MB parse)* | **-69.0% vs Extreme I** |
| **Post-Close Home Heap (`DefaultMallocZone` alloc)** | 8,103 KB | **34,500 KB** | **1,430 KB** *(1,539K in 120s)* | **-95.9% vs Extreme I** |
| **Profile C Post-Cold / Peak (`300` heavy PDFs)** | 536.56 / 536.56 MB | 580.45 / 631.60 MB | **152.03 / 181.99 MB** | **-71.2% peak vs Extreme I** |
| **Profile D Post-Prolonged Home Recovery RAM** | 677.19 MB | 598.92 MB | **170.80 MB** | **-71.5% vs Extreme I** |
| **Endurance 5-Epoch Growth (`100` open/close, `150` tabs, `250` jumps)** | *(4,368 MB ISO)* | `+3,432.63 MB` (`4,580 MB` pk) | **`+424.63 MB` (`703 MB` pk)** | **-87.6% growth (-84.6% peak)** |
| **Profile B Student Multi-Tab Workflow** | 1,103.36 ms | 1,756.50 ms | **730.93 ms** | **2.40x faster than Extreme I** |
| **Paired Cold Index (`300` heavy PDFs, `nominal` M2)** | 16,696.62 ms | 4,731.64 ms *(80.5 MB GUI)* | **4,754.08 ms** *(7.33 MB GUI)* | **Parity speed @ -90.9% GUI RAM** |
| **Paired Cold Index (`1,000` PDFs, `nominal` M2)** | 656.80 ms | 115.88 ms | **117.06 ms** | **5.61x vs Original** |
| **Search Miss (`5,000` docs) / Unicode False Negatives** | 395.45 ms / 0 FN | 0.115 ms / **52 FN** | **0.129 ms / 0 FN** | **Fixed all 52 Unicode FN** |
| **Same-Session Visual QA Parity (`31` screens)** | Ref (`0` fail) | `17/31` identical (`0` fail) | **`15/31` B, `20/31` E1 (`0` fail)** | **100% layout & design parity** |

---

## 2. Critical P0/P1 Bugs Discovered & Fixed

1. **P0 Cold-Indexing Heap Explosion (Reproduced real-world 927 MB anomaly)**:
   - **Causes**: `ir_index_clear()` never called `free()` on `docs`/`pages`/`slab` (`34.5 MB` pinned); non-streaming `parsePDFEntriesInParallel` + `ownedBuffers` + `realloc(slab)` doubled heap and left `17` empty Small magazines (`68 MB` virt); CoreGraphics `PageLayout::getOrderedLayout` allocated `47.3 MB` directly in the GUI process (`heap`/`malloc_history` confirmed).
   - **Resolution**: Implemented **Architecture A** (`IrStreamWriter` streaming C writer, `ir_index_clear` `free()`, per-page `autoreleasepool`, immediate `ir_index_load_iridx1_mmap`) + **Architecture B** (ephemeral `Contents/Helpers/IridescenceIndexer` subprocess for `toParse.count >= 8 && totalBytes >= 4 MB`, `4` workers in isolated helper heap, exiting immediately on finish; tiny `< 4 MB` batches run in-process via Arch A with zero spawn overhead).
2. **P0 macOS 27 `PDFView` Viewport & Endurance Leaks**:
   - **Causes**: Unconditionally toggling `pdfView.autoScales = true` and overwriting `pdfView.scaleFactor` in the same RunLoop turn inside `applyActiveTabToReader` leaked `+155 MB` per 10 tab switches; `PDFView.go(to: PDFPage)` retained `+16–19 MB/call` of `IOSurface`/`PDFPageLayerTile` cache even on no-op page-0 jumps.
   - **Resolution**: Added `TabSession.usesAutoScale`, separated `applyDefaultDisplayMode` / `applyDefaultZoomSettings`, and replaced `go(to: PDFPage)` with `PDFView.navigateCleanly(to:forceAlign:)` (`if !forceAlign && currentPage === page { return }`, using `PDFDestination` while keeping `forceAlign: documentChanged` so newly opened documents maintain Baseline's exact `24.115pt` top page-break alignment).
3. **P0 Unicode Search False Negatives (`52` cases)**:
   - Queries `"ẞ"`, `"ﬁ"`, `"ﬀ"`, and `"ﬁa"` failed via `Bloom256` because compatibility folding expands `ﬁ -> "fi"` / `ẞ -> "ss"` differently from Apple ICU `.diacriticInsensitive`. Fixed cleanly via `queryBloomEligible` guard (`0` false negatives across `432` query/scope checks).
4. **P1 Bugs & C Static Analysis Fixes**:
   - Fixed stale `CommandPaletteController.PaletteFileIndexCache` (was comparing only `count/first/last`, now checks `rawFiles == cachedRawFiles`).
   - Fixed partial `calloc` OOM leak and dead store in `Sources/IridescenceNativeCore/ir_fs_scan.c` (`0` warnings under `-Wall -Wextra -Werror` and `clang --analyze`).

---

## 3. Validation Summary

- **Tests**: `58 / 58` XCTests pass (`Phase2HardeningTests`, `ExtremeEngineTests`, `PDFOriginalSaveTests`, `IridescenceTests`, `HomeScreenLayoutTests`, `WorkspaceHeaderTests`); `6 / 6` TSan pass (`0` data races); `5 / 5` ASan pass; `432` Unicode differential checks (`0` FN / `0` FP); Cache crash-consistency suite pass.
- **Fuzzing**: `50,000` seeded `IRIDX1` mutations + exhaustive byte-by-byte truncation + `200` corrupted `mmap` loads + `PROT_NONE` guard-page differential verification of every C/SIMD/ARM64 assembly kernel (`0` crashes, `0` ASan/UBSan hits).
- **Verification & Isolation**: `./scripts/verify.sh` passed cleanly (`All verification gates passed successfully!`, isolated temp `BUILD_DIR`/`APP_BUNDLE`); original repository (`/Users/theodeville/Projets/Iridescence/iridecence-pdf-reader`) clean at `b7989c2`; `/Applications/*` and `~/Documents/MASTER` completely untouched.
