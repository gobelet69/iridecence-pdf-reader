# Iridescence Reader — Deep Code Cleanup & Engineering Audit

**Branch:** `beta` (starting from `2b54d76`, post-`v3.0.0-beta.1`)  
**Audit Completion Commit:** `ed0418c` (6 engineering commits + this report)  
**Target Platform:** Apple Silicon ARM64, macOS 26.0+, Swift 6.2 / C11 / ARM64 Assembly  
**External Dependencies:** `Sparkle` `2.11.0` (1 remote SPM dependency)

---

## 1. Executive Summary

This engineering audit and cleanup pass reviewed the entire Iridescence Reader codebase (`36` source files / `20,512` LOC at baseline, `9` test files / `3,099` LOC) while freezing all feature and UI/UX changes. Every proposed change was verified in code and classified by risk (`SAFE`, `LOW RISK`, `MEDIUM RISK`, `HIGH RISK`, `NOT RECOMMENDED`). Only `SAFE` and validated `LOW RISK` improvements were implemented across six small, independently reversible commits, while medium- and high-risk refactorings were documented without modifying behavior.

**Key outcomes:**
- **Eliminated 3 latent crash/leak/race hazards** without altering user-visible behavior:
  1. Moved the recursive `32 KB` `attr_buf` stack array in `ir_fs_scan.c` to a single `IrScanCtx` heap buffer, preventing deterministic stack overflow on 512 KB GCD/Swift Concurrency worker threads at depth ~15–25.
  2. Fixed `IrStreamWriter` / FD / `.tmp` file handle leak on indexing cancellation in `WorkspaceIndex.streamUpdateAndReloadNative`, orphaned `.tmp` cleanup in `IridescenceIndexer` early exits, and broken-pipe `NSFileHandleOperationException` crashes on helper stdin writes.
  3. Fixed a concurrent `CVPixelBuffer` scratch-pool return-before-use race in `OCRService.recognizeText`, retain cycle + missing `deinit` in `AppDelegate.memoryPressureSource`, and missing `PDFDocumentDelegate` cleanup in `PDFSearchController`.
- **Removed redundant work & main-thread I/O overhead**:
  - Eliminated triple `BookmarksInspectorController.reload()` (including full-PDF annotation scans) on tab switches and bookmark/annotation updates.
  - Replaced `TabSession.document` comparisons with `TabSession.loadedDocument` at 5 call sites so evicted tabs are never synchronously parsed from disk right before closing.
  - Gated closed-window observer updates in `DebugConsoleController` and `SettingsWindowController`, removed redundant `UIConstants.canonicalPath` (`realpath()`) and `strdup()` calls, and moved dead 64-bit `queryBloom` computation into the `#else` branch.
- **Removed verified dead code & consolidated duplicated logic**:
  - Removed unused `SwiftUI` linkage in `Package.swift`, 3 unused imports, 5 dead private/internal symbols, and 15 zero-reference unused `public` symbols.
  - Consolidated `SettingsManager` default dictionaries, `ICloudCoordinator` placeholder filename helpers, shared `ReaderAppearance.cachedTemplateSymbol`, `CommandPaletteController` file/command ranking + workspace match mapping, and `WorkspaceIndex` native cache reset/serialization helpers.
- **Verification**: All **80/80 XCTest cases** (74 existing + 6 new targeted regression tests), clean Release SwiftPM build (**0 warnings**), `build_app.sh`, and `scripts/verify.sh` passed with zero regressions.

---

## 2. Initial Codebase Assessment (Baseline at `2b54d76`)

### 2.1 Architecture Overview
Iridescence Reader is a native macOS 26.0+ AppKit/PDFKit application built around three layers:
1. **`IridescenceApp` + `IridescenceCore` (Swift 6)**: AppKit window/split-view orchestration (`AppDelegate`, `TabManager`), PDFKit rendering/navigation/annotations/search (`PDFPageThumbnailController`, `PDFOutlineController`, `PDFSearchController`, `AnnotationsManager`), Apple Vision OCR (`OCRService`), Workspace & iCloud coordination (`WorkspaceModel`, `WorkspaceOutlineController`, `WorkspaceIndex`), Command Palette (`CommandPaletteController`), Settings & Sparkle 2 updates (`SettingsManager`, `SettingsWindowController`, `SoftwareUpdateManager`), and Home hub (`HomeScreenController`).
2. **`IridescenceIndexer` (Swift 6 CLI helper)**: Ephemeral out-of-process worker binary (`Contents/Helpers/IridescenceIndexer`) that reads a JSON manifest on `stdin` and streams `IRIDX1` records via `IridescenceNativeCore`.
3. **`IridescenceNativeCore` (C11 + ARM64 ASM)**: Directory traversal (`ir_fs_scan.c` via Darwin `getattrlistbulk` + `fdopendir` fallback), `mmap` `IRIDX1` index + streaming writer (`iridx_store.c`), 256-bit bigram Bloom filters + NEON substring scan (`iridx_simd.c`), and ARM64 assembly ASCII/search kernels (`iridx_neon_arm64.s`).

### 2.2 Baseline Metrics (`2b54d76`)
- **Source files**: `36` (`20,512` total LOC: `29` files in `IridescenceCore`, `1` in `IridescenceApp`, `1` in `IridescenceIndexer`, `5` in `IridescenceNativeCore`).
- **Test files**: `9` (`3,099` LOC), `74` tests passing (`0` failures).
- **Dependencies**: `1` external SPM package (`Sparkle` `2.11.0`).
- **Compiler warnings (clean Release SPM build)**: `0`.
- **Build artifacts**: `Iridecence PDF Reader.app` (`7,132 KB` / `7.0 MB`), `Iridescence` (`2,598,976` bytes), `IridescenceIndexer` (`118,736` bytes).
- **Working tree**: Clean on branch `beta` (`2b54d76`).

---

## 3. Complete Inventory of Findings & Risk Classification

### 3.1 Safety, Concurrency & Resource Lifetime Findings

| ID | Component & Location | Finding & Evidence | Risk | Action Taken |
|---|---|---|---|---|
| **R-01** | `Sources/IridescenceNativeCore/ir_fs_scan.c:176,202,433` | `ir_walk_dir` allocated `uint8_t attr_buf[32768]` on stack in a recursive walk up to depth `25` (~832 KB worst case > 512 KB GCD/Swift worker thread stack limit). | **SAFE** (fix) | **Implemented (`ce7639e`)**: Allocated once in `IrScanCtx` for `ir_fs_scan_pdfs`. |
| **R-02** | `Sources/IridescenceNativeCore/ir_fs_scan.c:390-396` | `fdopendir` fallback lacked `NULL` check on `lf.logical_lower` after `ir_dup_lower`. | **SAFE** | **Implemented (`ce7639e`)**: Added `if (!lf.logical_lower)` cleanup guard. |
| **R-03** | `Sources/IridescenceNativeCore/iridx_store.c:241-248` | `ir_index_add_doc` skipped `memcpy` when `plen > 0 && page_ptrs[p] == NULL`, then hashed uninitialized slab bytes. | **SAFE** | **Implemented (`ce7639e`)**: Rejected `plen > 0 && (!page_ptrs || !page_ptrs[p])` upfront. |
| **R-04** | `Sources/IridescenceCore/WorkspaceIndex.swift:1759,1930-1946` | `streamUpdateAndReloadNative` set `finished = true` unconditionally after `lock.withLock`, skipping `ir_stream_writer_abort` and leaking writer/FD/`.tmp` if cancelled right before `ir_stream_writer_finish`. | **SAFE** | **Implemented (`5f6408b`)**: Set `finishInvoked = true` only when `ir_stream_writer_finish` is invoked. |
| **R-05** | `Sources/IridescenceCore/WorkspaceIndex.swift:1723` | `stdinPipe.fileHandleForWriting.write(jsonData)` used deprecated ObjC `-writeData:` (uncatchable `NSFileHandleOperationException` on broken pipe). | **SAFE** | **Implemented (`5f6408b`)**: Replaced with `try write(contentsOf:)` + clean termination. |
| **R-06** | `Sources/IridescenceCore/WorkspaceIndex.swift:1300` | Read `unreferencedNativeDocs` outside `lock` inside `@unchecked Sendable` `WorkspaceIndex`. | **SAFE** | **Implemented (`5f6408b`)**: Guarded read with `lock.withLock`. |
| **R-07** | `Sources/IridescenceCore/WorkspaceIndex.swift:1856`, `IridescenceIndexer.swift:196` | Truncating pages above `maxPageTextLength` via `utf8.prefix(...)` could cut multi-byte UTF-8 sequences mid-codepoint, failing `ir_valid_utf8` on reload. | **SAFE** | **Implemented (`5f6408b`)**: Added `utf8SafePrefixLength` / `appendUTF8Safe` boundary guard. |
| **R-08** | `Sources/IridescenceIndexer/IridescenceIndexer.swift:56-61,74,86,89,248,255` | Direct `exit()` calls bypassed `defer { ir_stream_writer_abort(writer) }`, leaving `.tmp` files on `SIGTERM`/0-doc/error exits. | **SAFE** | **Implemented (`5f6408b`)**: Extracted `run() -> Int32` and called `exit(run())` once. |
| **R-09** | `Sources/IridescenceCore/OCRService.swift:138-147,210` | `defer` returned `CVPixelBuffer` to `scratchMutex` at end of `if let pb` block *before* `handler.perform([request])`, creating a race under concurrent OCR. | **SAFE** | **Implemented (`5f6408b`)**: Hoisted pool return `defer` to outer `autoreleasepool` scope. |
| **R-10** | `Sources/IridescenceCore/AppDelegate.swift:258,633-652` | `memoryPressureSource` handler captured `source` strongly (retain cycle) and `AppDelegate` lacked `deinit` cleanup. | **SAFE** | **Implemented (`5f6408b`)**: Weakened `[weak self, weak source]` and added `deinit`. |
| **R-11** | `Sources/IridescenceCore/PDFSearchController.swift:172,234,377-402` | Never cleared `activeSearchDocument.delegate`, lacked `deinit`, and assumed main thread unconditionally in `PDFDocumentDelegate`. | **SAFE** | **Implemented (`5f6408b`)**: Cleared delegate, added `deinit`, guarded main-thread dispatch. |
| **R-12** | `Sources/IridescenceCore/HardwareCapabilities.swift:121`, `AdaptiveResourcePolicy.swift:39` | Redundant `@unchecked Sendable` annotations where all fields are already `Sendable`. | **SAFE** | **Implemented (`5f6408b`)**: Narrowed to `Sendable`. |
| **R-13** | `Sources/IridescenceCore/BookmarksManager.swift:40,77-131` | `@unchecked Sendable` class performs unlocked UserDefaults read-modify-write sequences (currently `@MainActor`-only in app). | **LOW RISK** | Deferred (no multi-thread callers exist today; document for future lock/isolation). |
| **R-14** | `Sources/IridescenceCore/PDFPageThumbnailController.swift:144-148` | `static nonisolated(unsafe)` worker buffer/CGPDF cache shared across controller instances. | **MEDIUM RISK** | Documented in §11 (single main reader window in production; moving to instance storage needs careful lifetime verification). |
| **R-15** | `Sources/IridescenceCore/AppDelegate.swift:2288-2291` | `nonisolated(unsafe) let unsafePage = page` passes live `PDFPage` to `Task.detached` for OCR rasterization. | **MEDIUM RISK** | Documented in §11 (must preserve unsaved annotations and page rotation/cropBox). |
| **R-16** | `Sources/IridescenceCore/WorkspaceModel.swift:350-397` | `ICloudDownloadManager` polls `PDFDocument(url:)` + `stat` on `@MainActor` every 250ms while an iCloud download is active. | **MEDIUM RISK** | Documented in §11. |

### 3.2 Performance-Oriented Findings

| ID | Component & Location | Finding & Evidence | Risk | Action Taken |
|---|---|---|---|---|
| **P-01** | `Sources/IridescenceCore/AppDelegate.swift:1632-1634,1711-1735`, `BookmarksInspectorController.swift:29-33,109-144` | `reload` called up to 3× back-to-back per tab switch / annotation update (`reload` -> `filterMode.didSet` -> `reload`). | **SAFE** | **Implemented (`7132e93`)**: Guarded `didSet`, added `setCurrentPath` & `reload(forPath:filterMode:)`. |
| **P-02** | `Sources/IridescenceCore/AppDelegate.swift:1160,1173,1360,1520,1553` | `pdfView.document === active.document` invoked `ensureDocumentLoaded()`, parsing evicted PDFs synchronously from disk right before closing/saving state. | **SAFE** | **Implemented (`7132e93`)**: Switched all 5 identity checks to `loadedDocument`. |
| **P-03** | `Sources/IridescenceCore/DebugConsoleController.swift:117-121`, `SettingsWindowController.swift:1497-1503` | Closed Debug Console rebuilt 2,000-line log text on every log event; closed Settings re-ran `syncIndexControls()`/`syncUpdateControls()` on every progress/update notification. | **SAFE** | **Implemented (`7132e93`)**: Guarded observer callbacks with `window?.isVisible == true`. |
| **P-04** | `Sources/IridescenceCore/AppDelegate.swift:1913-1921` | `applyRuntimeSettings()` rescanned the workspace outline and refreshed the hidden Home Screen on every unrelated settings toggle. | **SAFE** | **Implemented (`7132e93`)**: Rescan workspace only when `showHiddenFiles` changed; refresh Home only when `.home` is active. |
| **P-05** | `Sources/IridescenceCore/SettingsWindowController.swift:189-195` | `MonochromeSegmentedControl.segmentWidths` recomputed `NSString.size(withAttributes:)` on every draw/mouse event. | **SAFE** | **Implemented (`7132e93`)**: Precomputed `segmentWidths` in `init`. |
| **P-06** | `Sources/IridescenceCore/WorkspaceIndex.swift:2253-2254` | Computed 64-bit `queryBloom` (`computeFoldedBloom64`) on every `search()` even though only `#else` fallback read it. | **SAFE** | **Implemented (`7132e93`)**: Moved inside `#else`. |
| **P-07** | `Sources/IridescenceCore/BookmarksManager.swift:61-131` | Re-ran `UIConstants.canonicalPath($0.pdfPath)` (`realpath()`) on already-canonicalized `BookmarkEntry.pdfPath` fields (including O(N²) in `migrateBookmarks`). | **SAFE** | **Implemented (`7132e93`)**: Compared `entry.pdfPath` directly. |
| **P-08** | `Sources/IridescenceCore/WorkspaceOutlineController.swift:315,450-453` | `applyActiveDownloadStates` ran `canonicalLogicalKey` when `sessions.isEmpty`; `isActiveDocument` ran `realpath()` for every visible row. | **SAFE** | **Implemented (`7132e93`)**: Added `guard !sessions.isEmpty` and `fastStandardizedLogicalPath` fast check before `canonicalPath`. |
| **P-09** | `Sources/IridescenceCore/TabManager.swift:221,503-505` | `removeTab` recomputed `canonicalPath(info.path)` inside `removeAll`; `buildTabPill` created a throwaway `NSImage(systemSymbolName: "xmark")` before setting `cachedCloseSymbol`. | **SAFE** | **Implemented (`7132e93`)**: Hoisted `canonicalRemovedPath`; passed `cachedCloseSymbol` directly. |
| **P-10** | `Sources/IridescenceNativeCore/ir_fs_scan.c:112,311,389,422` | `IrLocalFile.raw_name = strdup(name)` allocated/freed on every scanned PDF and never read. | **SAFE** | **Implemented (`ce7639e`)**: Removed `raw_name`. |
| **P-11** | `Sources/IridescenceNativeCore/iridx_store.c:56,329,345` | `ir_valid_utf8` and `ir_neon_ascii_bloom256` both scanned page text; non-ASCII pages were scanned a second time only to fail ASCII check. | **SAFE** | **Implemented (`ce7639e`)**: Returned `out_is_ascii` from `ir_valid_utf8` and skipped `ir_neon_ascii_bloom256` on non-ASCII pages. |
| **P-12** | `Sources/IridescenceCore/HardwareCapabilities.swift:318` | `MTLCreateSystemDefaultDevice()` runs during cold launch while `gpuName`/`gpuRecommendedMaxWorkingSetBytes` are only read by tests. | **MEDIUM RISK** | Documented in §11. |
| **P-13** | `Sources/IridescenceCore/AppDelegate.swift:1224-1227,2308-2312` | `openFolder` and `Cmd+P` (`quickOpen`) re-scan workspace PDFs independently from `WorkspaceIndex`. | **LOW/MEDIUM RISK** | Documented in §11 (requires careful cache invalidation on filesystem watcher events). |
| **P-14** | `Sources/IridescenceCore/WorkspaceIndex.swift:2236-2369` | `search()` holds `self.lock` across Foundation ICU `range(of:)` verification. | **MEDIUM RISK** | Documented in §11. |
| **P-15** | `Sources/IridescenceCore/PDFSearchController.swift:406-408` | No debounce on `controlTextDidChange`. | **LOW RISK** | Documented in §11 (verify existing synchronous search tests before adding debounce). |

### 3.3 Dead Code, Unused Imports & Build Hygiene Findings

| ID | Location | Item | Risk | Action Taken |
|---|---|---|---|---|
| **D-01** | `Package.swift:44` | `.linkedFramework("SwiftUI")` (`0` SwiftUI references in repo). | **SAFE** | **Implemented (`85c11bc`)**: Removed. |
| **D-02** | `BookmarksManager.swift:2`, `WorkspaceModel.swift:1`, `PerformanceSignposts.swift:1` | Unused `import PDFKit`, `import AppKit`, `import Foundation`. | **SAFE** | **Implemented (`85c11bc`)**: Removed. |
| **D-03** | `AppDelegate.swift:1908`, `HomeScreenController.swift:211`, `DebugConsoleController.swift:11,70`, `WorkspaceOutlineController.swift:32,370`, `WorkspaceModel.swift:665,701` | Dead private/local symbols (`applyDefaultDisplayAndZoomSettings`, `sidebarHover`, `pauseButton`, `directoryFileDescriptor`, `placeholderSet`). | **SAFE** | **Implemented (`85c11bc`)**: Removed. |
| **D-04** | 10 files in `Sources/IridescenceCore/` | 15 zero-reference `public` symbols (`DocumentEmblemView`, `AppLogger.allLogsString`, 7 unused `UIConstants`, `AppDelegate.thumbnailView`, `SoftwareUpdateManager.onStateChanged`/`isUpdateOperationInProgress`, `WorkspaceOutlineController.onRequestICloudDownload`, `CommandPaletteController.footerLabel`, `WorkspaceIndex.magicHeader`, `ICloudCoordinator.startDownload`, `ICloudDownloadManager.session`/`cancelDownloadMonitoring`/`resetAllSessions`, `WorkspaceNode.isLoading`, `HomeDocumentEntry.lastReadTime`). | **LOW RISK** | **Implemented (`85c11bc`)**: Removed after repo-wide grep across `Sources/`, `Tests/`, `benchmarks/`, `scripts/`. |
| **D-05** | `.gitignore:62` | Duplicate `dist/` entry. | **SAFE** | **Implemented (`85c11bc`)**: Removed duplicate. |
| **D-06** | `Iridescence.xcodeproj/project.pbxproj:315,340` | `OTHER_CFLAGS` lacked `-fno-math-errno` present in `Package.swift:32`. | **LOW RISK** | **Implemented (`85c11bc`)**: Added `-fno-math-errno` to `Release` and `UpdateTesting`. |
| **D-07** | `WorkspaceIndex.swift` (`#else` fallback, ~400 LOC), `SettingsKeys.liquidGlass`, `ir_set_prefer_arm64_asm`, legacy `IRIDESCENCE_VISUAL_QA*` 19-shot wrapper | Unreachable/legacy code kept for build flexibility or backward compatibility. | **LOW/MEDIUM RISK** | Preserved & documented in §11. |
| **D-08** | `qa/` (123 MB), `docs/screenshots/` (27 MB), `benchmarks/.../time_profiler.trace/`, `build_extreme*.sh` | Historical Phase 1–3 artifacts and legacy scripts. | **LOW/MEDIUM RISK** | Preserved & documented in §10–11. |

### 3.4 Code Duplication & Consolidation Findings

| ID | Files | Consolidation | Risk | Action Taken |
|---|---|---|---|---|
| **C-01** | `SettingsManager.swift` | Unified `registerDefaults()` and `restoreAllDefaults()` onto `defaultPreferenceValues()`. | **SAFE** | **Implemented (`5fcf607`)**. |
| **C-02** | `WorkspaceModel.swift` | Extracted `ICloudCoordinator.isPlaceholderFilename(_:)` and `logicalFilename(for:)`. | **SAFE** | **Implemented (`5fcf607`)**. |
| **C-03** | `IridescenceDesignSystem.swift`, `CommandPaletteController.swift`, `HomeScreenController.swift`, `WorkspaceOutlineController.swift` | Consolidated 3 duplicated template SF Symbol caches into `ReaderAppearance.cachedTemplateSymbol(_:)`. | **SAFE** | **Implemented (`5fcf607`)**. |
| **C-04** | `CommandPaletteController.swift` | Extracted `rankFilesAndCommands(query:preindexed:checkCancellation:)` and `mapWorkspaceMatches(_:)` shared by `updateSearch` and `controlTextDidChange`. | **SAFE** | **Implemented (`5fcf607`)**. |
| **C-05** | `WorkspaceIndex.swift` | Extracted `resetNativeCachesLocked()` (3 call sites) and `serializeNativeSubsetLocked()` (2 call sites). | **SAFE** | **Implemented (`5fcf607`)**. |
| **C-06** | `WindowGeometry.swift` | Aligned `WindowKind.palette` width (`620.0` -> `UIConstants.paletteWidth = 760.0`). | **SAFE** | **Implemented (`5fcf607`)**. |

---

## 4. Commits Implemented

| Commit | Message | Scope |
|---|---|---|
| `ce7639e` | `fix(native): move 32KB scan buffer off stack, drop unused raw_name alloc, and harden C guards` | `ir_fs_scan.c`, `iridx_store.c` |
| `5f6408b` | `fix(reliability): fix stream writer cancel leak, OCR scratch race, helper tmp cleanup, and observer safety` | `WorkspaceIndex.swift`, `IridescenceIndexer.swift`, `OCRService.swift`, `AppDelegate.swift`, `PDFSearchController.swift`, `HardwareCapabilities.swift`, `AdaptiveResourcePolicy.swift` |
| `7132e93` | `perf(core): remove redundant reloads, hidden-window update storms, and repeated realpath/stat calls` | `BookmarksInspectorController.swift`, `AppDelegate.swift`, `DebugConsoleController.swift`, `SettingsWindowController.swift`, `WorkspaceIndex.swift`, `BookmarksManager.swift`, `WorkspaceOutlineController.swift`, `TabManager.swift` |
| `85c11bc` | `refactor(cleanup): remove verified dead code, unused imports, unused SwiftUI link, and align C flags` | `Package.swift`, `.gitignore`, `project.pbxproj`, 13 Swift files |
| `5fcf607` | `refactor(consolidate): deduplicate palette ranking, settings defaults, iCloud filename helpers, symbol cache, and native index resets` | `SettingsManager.swift`, `WorkspaceModel.swift`, `IridescenceDesignSystem.swift`, `HomeScreenController.swift`, `WorkspaceOutlineController.swift`, `CommandPaletteController.swift`, `WorkspaceIndex.swift`, `WindowGeometry.swift` |
| `ed0418c` | `test(audit): add regression tests for deep scan stack safety, native null guards, concurrent OCR scratch, UTF-8 truncation, and tab/inspector cleanup` | `Tests/IridescenceTests/AuditRegressionTests.swift` |

---

## 5. Regression Tests Performed

All **80 tests** across **10 test suites** ran after the final code commit (`ed0418c`) via both `swift test --scratch-path /tmp/pdf-test` and `./scripts/verify.sh` with **0 failures** and **0 skipped assertions**:
- `AuditRegressionTests` (**6/6 passed**):
  1. `testDeepDirectoryScanSurvives20LevelsOnBackgroundTask` — verifies 20-level deep directory scan on `Task.detached` (512 KB stack) succeeds cleanly.
  2. `testNativeAddDocRejectsNullPagePointerWithNonZeroLength` — verifies `ir_index_add_doc` returns `-1` when `page_ptrs[0] == nil` and `page_lens[0] > 0`.
  3. `testOCRConcurrentScratchBufferSafety` — executes concurrent `OCRService.recognizeText` tasks across synthetic PDF pages via `withThrowingTaskGroup`.
  4. `testUTF8SafeTruncationPreservesValidUTF8` — verifies `WorkspaceIndex.utf8SafePrefixLength` produces valid UTF-8 across every byte boundary `0...N` on accented, CJK, and emoji strings.
  5. `testSettingsManagerDefaultsAndRestoreStayInSync` — verifies all 21 keys in `SettingsManager.defaultPreferenceValues()` match `restoreAllDefaults()`.
  6. `testBookmarksInspectorSingleReloadAndEvictedTabClose` — verifies `BookmarksInspectorController.reload(forPath:filterMode:)` and clean eviction/removal in `TabManager`.
- All **74 pre-existing tests** across `ExtremeEngineTests` (5), `HomeScreenLayoutTests` (3), `IridescenceTests` (37), `Phase2HardeningTests` (5), `Phase3AdaptiveTests` (6), `SoftwareUpdateTests` (6), `WorkspaceHeaderTests` (2), `WorkspaceIndexSettingsTests` (4), and `PDFOriginalSaveTests` (6) passed with **0 failures**.

---

## 6. Before-and-After Metrics Comparison

All measurements were executed on the same Apple Silicon machine under identical configurations (`Release` build, isolated `/tmp` `HOME`/`CFFIXED_USER_HOME`/`IRIDESCENCE_QA_CACHE_DIR`, fixtures at `/tmp/iridescence-extreme-fixtures`).

| Metric | Before (`2b54d76`) | After (`ed0418c`) | Delta / Notes |
|---|---:|---:|---|
| **Source files (`Sources/`)** | 36 | 36 | Unchanged |
| **Source LOC (`Sources/`)** | 20,512 | 20,498 | `-14` LOC (`+411` hardening/tests-support vs `-425` dead/dup removals) |
| **Test files (`Tests/`)** | 9 | 10 | `+1` (`AuditRegressionTests.swift`) |
| **Test LOC (`Tests/`)** | 3,099 | 3,270 | `+171` LOC |
| **External SPM dependencies** | 1 (`Sparkle 2.11.0`) | 1 (`Sparkle 2.11.0`) | Removed unused `SwiftUI` system framework link |
| **Compiler warnings (`swift build -c release`)** | 0 | 0 | Clean |
| **Tests passing (`swift test`)** | 74 / 74 | 80 / 80 | `+6` regression tests, 0 failures |
| **Clean SPM Release build** | `29.35s` (`real 35.87s`) | `27.22s` (`real 32.73s`) | `-7.3%` (within normal build/cache variance) |
| **`build_app.sh` Release bundle size** | `7,132 KB` | `7,120 KB` | `-12 KB` |
| **`Iridescence` Release binary** | `2,598,976 B` | `2,588,112 B` | `-10,864 B` (`-0.42%`) |
| **`IridescenceIndexer` Release binary** | `118,736 B` | `118,560 B` | `-176 B` |
| **Cold startup (`IRIDESCENCE_LAUNCH_BENCH_EXIT=1`, 5 runs)** | median `439.91 ms` (349.17–1003.78) | median `357.58 ms` (350.35–1339.59) | Cold launch run #1 reflects dyld cache; warm runs `349–440` vs `350–374 ms` |
| **Idle footprint (`footprint` after 5s settle)** | `34 MB` | `32 MB` | `-2 MB` |
| **Idle CPU% & wakeups (`top -l 3 -s 2`)** | `0.0% CPU`, `0` `IDLEW` | `0.0% CPU`, `1` `IDLEW` | Effectively zero idle activity |

### Representative `ExtremeBench` Workload Comparison (Medians in `ms`)

| Workload | Before (ms) | After (ms) | Delta | Notes |
|---|---:|---:|---:|---|
| `fs_scan_workspace_100` | `0.4846` | `0.3949` | `-18.51%` | Removed per-file `strdup`/`free` (`raw_name`) + stack `attr_buf` |
| `fs_scan_workspace_1000` | `2.6500` | `1.7772` | `-32.94%` | Consistent speedup across all directory sizes |
| `fs_scan_workspace_10000` | `18.2932` | `11.9747` | `-34.54%` | `-6.32 ms` on 10,000-file workspace scan |
| `index_cold_build_1000` | `135.4555` | `120.2310` | `-11.24%` | Single-pass ASCII validation + index consolidation |
| `index_warm_reload_1000` | `35.1389` | `32.5183` | `-7.46%` | Single ASCII pass during `mmap` `IRIDX1` parse |
| `search_ascii_hit_1000docs` | `0.1514` | `0.1191` | `-21.33%` | Moved unused 64-bit `queryBloom` out of native search path |
| `search_unicode_diacritic_1000docs` | `0.1589` | `0.1178` | `-25.87%` | Same; sub-ms microbenchmarks have ~18–30% CV |
| `search_ascii_hit_5000docs` | `0.1879` | `0.1673` | `-10.96%` | Within sub-ms thermal/cache variance |
| `palette_updateSearch_10000paths` | `1.0926` | `1.0100` | `-7.56%` | Within variance |
| `pdf_open_text_500p.pdf` | `0.2329` | `0.1979` | `-15.03%` | PDFKit internal cache/variance |
| `ui_thumbnail_120rows_main_thread` | `14.5609` | `12.4048` | `-14.81%` | Baseline CV `17.33%` |
| `ocr_accurate_page` | `99.3568` | `130.1043` | `+30.95%` | Single non-paired run; Vision/ANE baseline CV was `34.30%` (noise) |
| `app_open_8_tabs_and_switch` | `450.1151` | `432.4280` | `-3.93%` | Single-sample GUI test |

> **Variability note**: Only the `fs_scan_workspace_*` (`-17%` to `-35%`) and `index_warm_reload_1000` (`-7.5%`) / `index_cold_build_1000` (`-11.2%`) improvements directly correspond to eliminated per-item allocations and redundant scans across multiple samples (`CV < 10%`). Sub-millisecond microbenchmark deltas and single-run Vision/GUI deltas fall within normal run-to-run variance.

---

## 7. Remaining Technical Debt & Deferred Improvements (Not Implemented)

### 7.1 Medium / High-Risk Refactorings Documented for Future Consideration
1. **Large File Decomposition (`MEDIUM/LOW RISK`)**:
   - `AppDelegate.swift` (`2,735` LOC), `WorkspaceIndex.swift` (`2,535` LOC), and `SettingsWindowController.swift` (`1,593` LOC) remain large monolithic files. Splitting via Swift extensions (`AppDelegate+TabsAndDocuments.swift`, `WorkspaceIndex+Search.swift`, `SettingsControls.swift`) requires syncing `PBXFileReference`/`PBXBuildFile` in `Iridescence.xcodeproj/project.pbxproj`.
2. **Thread-Safe PDF Rasterization for OCR (`MEDIUM RISK`)**:
   - `AppDelegate.swift:2288` hands a live `PDFPage` to `Task.detached` for OCR. Creating a dedicated `CGPDFDocument(url)` inside `OCRService` for URL-backed pages (mirroring `PDFPageThumbnailController`) avoids sharing `PDFPage` with `PDFView`, while keeping `PDFPage.draw` fallback for unsaved in-memory edits.
3. **Separate `snapshotLock` vs Index Lock in `WorkspaceIndex` (`MEDIUM RISK`)**:
   - Splitting `statusSnapshot` onto a dedicated lock prevents long ICU search loops from blocking UI status reads.
4. **Per-Instance `PDFPageThumbnailController` Worker State (`LOW/MEDIUM RISK`)**:
   - Replace static `workerURL`/`workerCGPDF`/`workerScratchPtr` with instance-owned state freed in `deinit` if multi-window support is added.
5. **Lazy Metal Probing (`LOW/MEDIUM RISK`)**:
   - `HardwareCapabilities.probeStaticProfile()` calls `MTLCreateSystemDefaultDevice()` at startup even though `gpuName` / `gpuRecommendedMaxWorkingSetBytes` are not consumed outside tests.
6. **Workspace PDF List Sharing (`LOW/MEDIUM RISK`)**:
   - Share the scanned file list between `WorkspaceIndex` and `CommandPaletteController` (`paletteWorkspaceFiles`) to avoid scanning the directory tree twice on folder open and `Cmd+P`.
7. **Unreachable `#else` Pure-Swift Fallback in `WorkspaceIndex.swift` (~400 LOC) (`MEDIUM RISK`)**:
   - Kept intact because non-C builds could theoretically be re-enabled; removable if `IridescenceNativeCore` is declared permanently mandatory.
8. **Duplicate `IndexerManifest` / PDF Streaming Between `WorkspaceIndex` and `IridescenceIndexer` (`MEDIUM RISK`)**:
   - Extracting a zero-UI shared SPM target (`IridescenceIndexShared`) would remove duplication without linking `AppKit`/`Sparkle` into `IridescenceIndexer`, but requires `Package.swift` + `Iridescence.xcodeproj` target updates.
9. **UI & UX Micro-Fixes Discovered (`LOW RISK`, deferred to preserve zero-UX-change constraint)**:
   - `⇧⌘O` shortcut collision between `Open Workspace Folder…` and `OCR Current Page` (`AppDelegate.swift:2545,2641`).
   - Double-click on folder in `WorkspaceOutlineController` expanding then immediately collapsing (`WorkspaceOutlineController.swift:605-613`).
   - `CommandPaletteController` / `SettingsWindowController` top divider `cgColor` layers not refreshing on live Light/Dark switch.
10. **Xcode Project Target Parity & Repository Binary Bloat (`LOW/MEDIUM RISK`)**:
    - `Iridescence.xcodeproj` lacks `IridescenceIndexer` and `IridescenceTests` targets (handled via SwiftPM in `build_app.sh`).
    - Broken legacy `build_extreme*.sh` scripts (do not embed `Sparkle.framework`), unused `AppIcon.icns`, and ~164 MB of git-tracked historical QA screenshots (`qa/`, `docs/screenshots/`, `.trace`) remain in the repository.

### 7.2 Unverified Behaviors & Testing Limitations
- **Interactive GUI & Visual Appearance**: Automated tests ran headless (`NSApplication.shared.setActivationPolicy(.prohibited)`), and `scripts/visual_qa.sh` was not re-run in this pass; live AppKit mouse/trackpad/ProMotion scrolling and Sparkle UI dialogs remain verified by inspection and prior QA baselines rather than interactive manual testing.
- **Sanitizers (`ASan`/`TSan`)**: Not re-executed in this pass (`swift test` + `scripts/verify.sh` + `ExtremeBench` ran in standard Debug/Release configurations); prior Phase II/III sanitizer runs remain documented in `CONCURRENCY_AUDIT.md` and `RESOURCE_LEAK_REPORT.md`.
- **iCloud Eviction & Real Network Sparkle Updates**: Verified only via mocked `ICloudProviderBackend` and unit/configuration tests, not against live Apple iCloud Drive servers or live GitHub Pages appcast endpoints.

---

## 8. Final Independent Git Diff Review

- Inspected `git log --oneline 2b54d76..HEAD` (6 focused commits: `ce7639e`, `5f6408b`, `7132e93`, `85c11bc`, `5fcf607`, `ed0418c`) and `git diff --stat 2b54d76..HEAD` (`29` files changed, `582` insertions, `427` deletions).
- Verified zero stray `print(`, `NSLog`, `try!`, `TODO`, `FIXME`, or unintended changes in `Sources/`, zero modifications to `~/Documents/MASTER` or `benchmarks/results/`, and `0` compiler warnings in both Debug (`swift test`) and Release (`swift build -c release` + `./build_app.sh`).
