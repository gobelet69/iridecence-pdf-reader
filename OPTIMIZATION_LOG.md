# OPTIMIZATION LOG — Iridescence Reader Extreme

Chronological engineering log of accepted optimizations, each backed by tests and measured before/after benchmarks on Apple M2 (macOS 27.0 / `26A428`).

## Stage 1 — Baseline (`baseline-ref` = `ef4c5da36bfac7cee4467447214e129e20a7eb70`)
- Untouched reference compiled in Release (`Iridescence PDF Reader Baseline.app`, `1,856,752` B).
- `swift test`: 47/47 passed in `7.294s`.
- Live `vmmap`: `Physical footprint: 89.6M`, peak `116.6M`, `263,942` malloc nodes.

## Stage 2 — Pure Swift 6 Algorithmic & Memory Pass (`stage-swift-opt` = `2747848`)
1. **Path & Metadata Hot Paths (`UIConstants.swift`, `WorkspaceModel.swift`)**:
   - Replaced repeated `URL.resolvingSymlinksInPath()`/`standardizedFileURL` Foundation allocations with POSIX `realpath` + `fastStandardizedLogicalPath` and `fastLastPathComponent` / `fastFileStem`.
   - Rewrote `WorkspaceNode.collectAllPDFEntries` & `scanImmediateChildren` using POSIX `opendir`/`readdir`/`fstatat` + `dev+ino` cycle detection; trimmed `SystemICloudProviderBackend.inspectSystemStatus` to `stat`/`lstat` + `access`.
   - **Measured Impact**: `fs_scan_workspace_10000` `2,401.43 ms -> 113.86 ms` (**21.1x**); `fs_scan_workspace_5000` `1,199.36 -> 38.18 ms` (**31.4x**).
2. **`WorkspaceIndex` Algorithmic Overhaul (`WorkspaceIndex.swift`)**:
   - Precomputed file metadata & sorted entry snapshot (`sortedEntriesCache`).
   - Two-pass `serialize` writing directly into single pre-sized `Data` buffer; zero-copy `withUnsafeBytes` `deserialize`.
   - 64-bit ASCII bigram Bloom prefilter + branchless UTF-8 case-insensitive byte search + single-pass `buildSnippet` + bounded parallel PDF indexing (`<= 4` workers).
   - **Measured Impact**: `index_serialize_80mb_cap` `8.60 -> 0.302 ms` (**28.5x**); `index_cold_build_1000` `734.83 -> 136.28 ms` (**5.4x**); `search_miss_fullscan_5000docs` `395.45 -> 13.78 ms` (**28.7x**); `perf/phase2 index switch_back phys_footprint` `128.9 -> 15.0 MB` (**-88.3%**).
3. **UI, Command Palette, Thumbnails, OCR & Tabs**:
   - `CommandPaletteController`: Off-main `Task.detached` `PaletteFileIndexCache`, ASCII byte scorer, bounded top-50 heap, mask & icon caches, and `NSTableView` cell reuse. `palette_updateSearch_10000paths` `254.17 -> 1.084 ms` (**234x**); `key_handler` `43–72 µs` on `@MainActor`.
   - `PDFPageThumbnailController`: Asynchronous off-main worker-local `CGPDFDocument` rendering (no cross-thread `PDFDocument` sharing), `NSCache` `24 MB` / `120`-item budget + `DispatchSource` memory-pressure eviction, and row reuse. Eliminated `28.2 MB` synchronous main-thread `bitmap_bytes` spike in `phase2 text-500` (`thumbnail_fill` `35.51 -> 15.56 ms`).
   - `OCRService`: `autoreleasepool` + reusable 64B-aligned scratch pixel buffer (`ocr_accurate_page` footprint `186.14 -> 90.42 MB`).
   - `TabManager` / `AppDelegate`: Lazy `TabSession._document` loading, `TabBarView` snapshot diff skip, adaptive clean inactive-tab eviction, isolated `Extreme` bundle ID & `iridescence-reader-extreme` URL scheme.
   - **Verified**: `47/47` tests passed.

## Stage 3 — Native C11 + NEON SIMD + `mmap` (`stage-native-c-simd` = `65976fe`)
1. **Darwin `getattrlistbulk` Filesystem Scanner (`Sources/IridescenceNativeCore/ir_fs_scan.c`)**:
   - Replaced per-file `readdir` + `fstatat` Swift loops with 32 KB kernel-batched `getattrlistbulk` syscalls and C `IrDirSet`.
   - **Measured Impact**: `fs_scan_workspace_10000` `113.86 -> 11.83 ms` (**9.6x vs Swift-opt**, **202.9x vs Baseline**); `fs_scan_workspace_1000` `8.85 -> 1.50 ms` (**163x vs Baseline**).
2. **Contiguous C Slab + Zero-Copy `mmap` `IRIDX1` Store (`Sources/IridescenceNativeCore/iridx_store.c`)**:
   - Maps `.bin` cache files via `mmap(PROT_READ, MAP_PRIVATE)` using bit-63 tagged offsets (`IR_OFFSET_MMAP_BIT`), lazily materializing Swift strings only on access/hit.
   - Added cursor-resumable `ir_index_search_batch` and `ir_utf8_collapse_ws`.
   - **Measured Impact**: `index_warm_reload_1000` `46.89 -> 36.83 ms` (then `30.75 ms` with 256-bit Bloom & M2); `phase2 index search_misses_x8` `3.14 -> 1.80 ms`.
3. **ARM64 NEON + Assembly Kernels (`iridx_simd.c`, `iridx_neon_arm64.s`)**:
   - Built `ir_neon_find_ci` (16B NEON case-insensitive search reaching `15.5 GB/s`, **13.7x faster than `libc strcasestr`**) and `ir_is_ascii_arm64` (64B `ldp`+`umaxv` leaf ASM reaching **110.8–123.1 GB/s**).
   - Verified 8,198 `PROT_NONE` guard-page & alignment edge cases + 47/47 XCTest pass.

## Stage 4 — Hybrid Extreme Final & Apple M2 Specialization (`stage-extreme-final` = `702ac33`)
1. **256-bit Golden-Ratio Bigram Bloom Filter + O(1) Flat Lookup (`IrBloom256`, `entriesByDocIdx`)**:
   - Eliminated 64-bit Bloom saturation on 200+ byte pages and removed per-search 5,000-entry `Dictionary` allocation.
   - Switched internal `ir_is_ascii` calls on ARM64 to `ir_is_ascii_arm64` (+10% to +36% faster ASCII checks) and `WorkspaceIndex` scope prefix checks to UTF-8 byte `starts(with:)`.
   - **Measured Impact**: `search_miss_fullscan_5000docs` `13.26 -> 0.1153 ms` (**3,430x vs Baseline**); `search_tail_hit_5000docs` `25.35 -> 0.1156 ms` (**3,516x vs Baseline**); `search_unicode_diacritic_5000docs` `1.41 -> 0.1660 ms` (**67.2x vs Baseline**).
2. **Aggressive 8 GB Tab Memory Budget (`TabManager.swift`)**:
   - Tightened `maxResidentCleanDocuments` on `<= 9 GB` machines from `6` to `3` (active + 2 MRU clean tabs; never evicting dirty tabs). Reduced `app_open_8_tabs_and_switch` `tier-check` footprint from `430.77 MB` (`native-c-simd`) to `390.77 MB` (final live workspace footprint `33.4 MB` vs `89.6 MB` Baseline).
3. **3-Tier Compatibility & Hardware Specialization (`macOS 26.0`, `arm64`, `-mcpu=apple-m2`, ThinLTO, `Synchronization.Mutex`)**:
   - Raising deployment target to `macOS 26.0` reduced `__DATA` dirty segment by **20%** (`81,920 B -> 65,536 B`, final Extreme `65,536 B` vs Baseline `98,304 B` = **-33.3%**) and enabled `Synchronization.Mutex` (`4.78 ns/op` vs `NSLock` `7.09 ns/op`, **32.6% faster**, p95 `4.92 vs 13.70 ns`).
   - ThinLTO (`YES_THIN`) + `DEAD_CODE_STRIPPING=YES` + `-O3 -mcpu=apple-m2` (with separate `6.59 MB` `.dSYM`) delivered fastest overall latency across `ExtremeBench` and **-36.0% warm app launch time** (`386.94 ms -> 247.57 ms`).
   - Verified 52/52 tests pass (`ExtremeTests` + `ExtremeEngineTests`) cleanly under Debug, Release, ASan, UBSan, TSan, Visual QA, and `./scripts/verify.sh`.
