# MEMORY ALLOCATION PROFILE — `MallocStackLogging` & `heap` Investigation

**Target Fixture**: `/tmp/iridescence-phase2-heavy-ws` (`300` multi-page PDFs, `8,300` pages)  
**Tools Used**: `MallocStackLogging=lite`, `/usr/bin/heap -s -showSizes`, `/usr/bin/malloc_history -allBySize`, `/usr/bin/vmmap -summary`

---

## 1. Live Mid-Index Heap Breakdown (`extreme1` commit `702ac33`, `T2` Cold Index)

Captured during active `parsePDFEntriesInParallel` via `MallocStackLogging=lite` (`benchmarks/results/mem_lifecycle_extreme1/msl_heap.txt` & `msl_history.txt`):

- **Total live nodes mid-index**: `54,009` malloc nodes = **`64,170,544 bytes` (`61.20 MB`)** live across 5 zones (`Physical footprint: 83.3 MB`).
- **Top verified allocation sites (`malloc_history -allBySize` & `heap -showSizes`)**:
  1. **`47,333,376 bytes` (`45.14 MB`, 73.8% of live heap)** inside Apple `CoreGraphics` from `-[PDFPage string] -> CGPDFPageCopyString -> CG::PDFPageCore::copyPageLayout() -> PageLayout::PageLayout -> PageLayout::getOrderedLayout(...)`:
     - `176` calls (`avg 147,456 B`): `25,952,256 B` (`std::allocator<CGRect>::allocate_at_least`)
     - `435` calls (`avg 49,152 B`): `21,381,120 B` (`PageLayout::getOrderedLayout` temporary geometry vectors & line arrays)
  2. **`36,110,336 bytes` (`mmap`)** from `PDFDocument(url:) -> _LSApplicationCheckIn -> libicucore.A.dylib uprv_mapFile` (ICU timezone/locale tables faulted in AppKit/PDFKit background worker).
  3. **`9,653,760 bytes` (`9.21 MB`)** (`2,240` + `722` calls): `Swift.StringStorage` allocated by `String._unconditionallyBridgeFromObjectiveC(_:) -> _fromLargeUTF8Repairing` converting `-[PDFPage string]` `NSString` results to Swift `String`s and accumulating them in `ParallelParseState.parsed`.
  4. **`2,342,912 bytes` (`mmap`)** in `libFontParser.dylib` (`TFileDataReference::Map`) mapping embedded PDF font resources.

---

## 2. Post-Cold Retention (`extreme1` commit `702ac33`, `T3` & `T5`)

Captured after `indexWorkspaceDirectory` returned (`benchmarks/results/mem_lifecycle_extreme1/extreme1_T3_heap.txt` & `vmmap`):

- **`10,418` surviving nodes = `36,098,896 bytes` (`34.43 MB`)**:
  - `2,417` `non-object` allocations = **`35,158,592 bytes`**:
    - `32,768 KB [1]` (`32.0 MB`) single allocation: `IrNativeIndex.slab` (`realloc` doubled to 32 MB in `ir_index_add_doc`).
    - `1,024 KB [1]` (`1.0 MB`): `IrNativeIndex.pages` (`8,300 * sizeof(IrPageDesc)` = ~531 KB rounded into 1 MB realloc capacity).
    - `28,800 B` (`300` objects @ `96 B`): `WorkspaceIndex.NativeDocEntry`.
    - `89,104 B` (`928` objects): `Swift.StringStorage` (paths).
- **Empty Magazine Fragmentation (`extreme1_T3_post_cold_0s_vmmap.txt`)**:
  - `Malloc Large`: `32.0 MB` + `Malloc Large (empty)`: **`24.0 MB`** (`24.0 MB` resident dirty from intermediate `16 MB` `realloc` slab + temporary serialization `malloc`).
  - `Malloc Small`: `52.0 MB` virtual (`22.1 MB` dirty) across `19` regions + `Malloc Small (empty)`: **`68.0 MB` virtual / `57.8 MB` resident / `16.8 MB` dirty across `17` empty magazines**.
- **After Workspace Close (`T5_after_close_home`)**:
  - Because `ir_index_clear()` zeroed `doc_count`/`slab_used` without `free()`, **`34.5 MB` stayed live** and fragmented across `42` regions (`161.6 MB` virtual `DefaultMallocZone`, `49.2 MB` swapped/compressed).

---

## 3. Extreme II Resolution Profile

Combining **Architecture B** (ephemeral `IridescenceIndexer` subprocess for `>= 8` PDFs) + **Architecture A** (per-page `autoreleasepool`, zero-`[IndexedDocument]` `IrStreamWriter`, immediate `mmap` reload, and full `free()` in `ir_index_clear()`):
- **Eliminates `100%` (`47.3 MB`) of CoreGraphics `PageLayout` & FontParser allocations** from the GUI process during batch cold indexing (`HELPER_STATS` peak `46.78 MB` cleanly freed on helper `exit(0)`).
- **Reduces GUI live heap after workspace close (`T5`) from `34,500 KB` to `1,430 KB` (`-95.9%`)**.
- **Reduces GUI `Malloc Small (empty)` regions from `17` (`68.0 MB` virt) to `8–9` (`32–36 MB` virt)**.
- **Eliminates intermediate `ownedBuffers` and `malloc(total)` serialization copies** in `WorkspaceIndex` and `iridx_store.c`.
