# PHASE 1 BENCHMARK VALIDATION & CRITICAL AUDIT

**Scope**: Critical audit of Phase I claims (`81d0c6d`, `BENCHMARKS.md`, `FINAL_PERFORMANCE_REPORT.md`) against commit `ef4c5da` (`baseline-ref`), the original repository `/Users/theodeville/Projets/Iridescence/iridecence-pdf-reader` (`b7989c2`), and Phase I Extreme (`702ac33`).

---

## 1. Reference Commit Verification (`ef4c5da` vs Original Repo `b7989c2`)

Inspected `/Users/theodeville/Projets/Iridescence/iridecence-pdf-reader` (`HEAD b7989c2`) read-only:
- `diff -u` on `Sources/IridescenceCore/WorkspaceIndex.swift` (`b7989c2` vs `ef4c5da`): **0 lines changed** (100% identical indexing, serialization, search, and cache formats).
- `diff -u` on `Sources/IridescenceCore/WorkspaceModel.swift` (`b7989c2` vs `ef4c5da`): **0 lines changed** (100% identical traversal, depth cap, symlink cycle detection, and iCloud attribute handling).
- Earlier `Sources/` diff between `ef4c5da` and `b7989c2` confirmed only 3 minor UI layout tweaks (`AppDelegate.swift`, `IridescenceDesignSystem.swift`, `PDFPageThumbnailController.swift`), making `ef4c5da` functionally equivalent to `b7989c2` for filesystem, indexing, search, OCR, and memory benchmarks.

---

## 2. Audit of Extreme Speedups (`BENCHMARKS.md` & `benchmarks/ExtremeBench/main.swift`)

Inspected `benchmarks/ExtremeBench/main.swift` line by line and executed fresh diagnostic harness `benchmarks/validate_phase1.swift`:

### A. Search Miss (`395.45 ms -> 0.1153 ms`, 3,430x) & Unicode Search (`4.12 ms -> 0.1660 ms`)
- **What Phase I actually measured** (`ExtremeBench/main.swift:217-236`):
  - Executed `warmup: 2, reps: 10` on the **exact same query string** (`"ZZZZ_NON_EXISTENT_NEEDLE_42"`, `"evaluation"`, `"UNIQUE_SENTINEL_OMEGA"`) inside a pre-populated in-memory `WorkspaceIndex` with synthetic 4-page documents.
  - Because `warmup: 2` initialized Foundation ICU folding/collation tables and faulted all C `IrPageDesc` structs + `256`-bit Bloom words into L2/DRAM cache before timed iterations began, Phase I measured **pure hot-cache steady-state throughput**.
- **Independent Cold vs Warm Audit (`validate_phase1.swift`, 5,000 docs x 4 pages)**:
  - **True cold first Unicode miss** (fresh process, ICU folding initialization + first-touch page faults): **`43.189 ms`** (still ~9x faster than Baseline `395.45 ms`, NOT `0.115 ms`).
  - **Warm repeat miss (same query)**: **`0.252 ms`**.
  - **Warm novel miss (new query)**: **`0.167 ms`**.
  - **True cold first ASCII miss**: **`1.207 ms`**.
- **Early-exit bias in hit benchmarks**:
  - `search_ascii_hit_5000docs` (`"cryptanalyse"`) and `search_unicode_diacritic_5000docs` (`"evaluation"`) terminate as soon as `maxResults == 50` is reached (~100 pages scanned out of 20,000 pages). Only `search_miss_fullscan_5000docs` and `search_tail_hit_5000docs` exercise full 20,000-page traversal.
- **Correctness status**: Equivalence on French accents/NFD/case hold for ASCII/Latin patterns tested, but exhaustive cross-script Unicode & Bloom false-negative auditing was NOT yet performed in Phase I (addressed in Phase II Track 2).

### B. Filesystem Scan (`fs_scan_workspace_10000`: `2401.43 ms -> 11.13 ms`, 215.8x)
- **What Phase I actually measured** (`ExtremeBench/main.swift:146-157`):
  - `warmup: 1, reps: 3` after Python fixture generation in `/tmp`, meaning kernel vnode/namecache/APFS metadata blocks were hot in RAM.
  - Even with hot VFS cache, `getattrlistbulk` reduces syscalls (~1 bulk call per directory buffer vs `FileManager.enumerator` Objective-C `NSURL` + `resourceValues` allocations per entry), making the ~215x in-memory VFS gain genuine for repeated scans, while cold disk I/O narrows the ratio depending on SSD latency.
- **Equivalence audit**: Both Baseline and Extreme pass `workspace_edge` (depth cap <= 25), `workspace_cycles` (symlink cycle detection), and `workspace_icloud` (simulated `.icloud` placeholder counts: 3 total / 2 local). Subtle APFS edge cases (hidden ancestors, permission-denied subdirectories, >25-depth edge bounds, sort tie-breaking) require dedicated equivalence tests (Phase II Track 4).

### C. Command Palette (`palette_updateSearch_10000paths`: `254.17 ms -> 1.065 ms`, 238.7x)
- **Mechanism verified in `CommandPaletteController.swift:98-147` & `695-746`**:
  - `PaletteFileIndexCache` builds normalized `PreindexedPaletteFile` entries **synchronously** on the first call (absorbed by `warmup: 1` in `ExtremeBench`), explaining why reps 1..7 measured ~1.065 ms while `CV = 70.20%` (`129.27%` at 1,000 paths) reflected cache population outliers.
  - Steady-state keystrokes genuinely achieve ~1.0 ms (ASCII byte pre-lowercased match + `topKInsert(k: 50)` vs Baseline's O(N) `URL.standardizedFileURL` + full sort per keystroke).
- **Bug discovered during Phase II audit**: `PaletteFileIndexCache.entries(for:)` (`CommandPaletteController.swift:105-107`) validates cache hit using ONLY `count`, `first`, and `last` (`rawFiles.count == cachedRawFiles.count && rawFiles.first == cachedRawFiles.first && rawFiles.last == cachedRawFiles.last`). Any workspace mutation changing interior paths without altering count/first/last returns **stale results**. Tracked as P1 fix for Extreme II.

### D. Thumbnail Fill (`ui_thumbnail_120rows_main_thread`: `20.75 ms -> 12.03 ms`, 1.73x)
- **Critical async submission discrepancy**:
  - Baseline rendered 120 `212x272` PDF thumbnails synchronously on the Main Thread inside `tableView(_:viewFor:row:)`.
  - Extreme I offloaded rasterization to an async background queue, so `ExtremeBench` measured **Main-Thread view setup + task dispatch only** (`12.03 ms` in Phase I; `15.850 ms` in `validate_phase1.swift`), returning empty `NSImageView` placeholders before rendering finished.
  - **True end-to-end async completion (`validate_phase1.swift`)**: **`26.546 ms`** wall time until all `120/120` thumbnails appear.
  - Main-Thread responsiveness win is real (zero synchronous rasterization blocking scroll frames), while end-to-end pixel completion is ~26.5 ms rather than 12.0 ms.

### E. Index Cold Build (`index_cold_build_1000`: `734.83 ms -> 103.81 ms`, 7.1x)
- Phase I `workspace_1000` fixtures contain **1-page tiny synthetic PDFs** (`1,000 pages` total).
- On dense multi-page workspaces (`/tmp/iridescence-phase2-heavy-ws`, 300 PDFs / 8,300 pages), `PDFDocument(url:)` + `page(at:)` + CoreGraphics text extraction dominates CPU and heap footprint, causing the severe post-indexing RAM anomaly audited in Phase II Track 1.

---

## 3. Summary Verdict on Phase I Claims

| Metric Category | Phase I Headline | Audit Verdict |
|---|---|---|
| Warm FS Scan (10k files) | 215.8x (11.13 ms) | **Verified** for hot VFS `getattrlistbulk` vs `FileManager`; cold-disk & edge-case parity audited in Phase II. |
| Warm Search Miss (5k docs) | 3,430x (0.115 ms) | **Misleading if read as cold latency**: warm same-query microbench; true **cold first Unicode miss is 43.19 ms** (`~9x` faster than 395.5 ms). |
| Warm Search Unicode Hit | 24.8x (0.166 ms) | **Hot-cache + early-exit at 50 hits**; needs exhaustive zero-false-negative Unicode oracle audit. |
| Command Palette Search (10k) | 238.7x (1.07 ms) | **Real warm keystroke gain**, but cold call absorbed in warmup AND `PaletteFileIndexCache` has a **count/first/last stale-cache bug**. |
| Thumbnail 120 Rows | 1.73x (12.03 ms) | **Measures Main-Thread submit only**, not render completion (**26.55 ms** async complete). |
| Indexing Memory Lifecycle | Not captured after cold session | **Critical Gap (P0)**: `ExtremeBench` did not profile post-cold-index retention/fragmentation in a persistent process. |
