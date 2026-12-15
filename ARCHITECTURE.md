# ARCHITECTURE — Iridescence Reader Extreme

**Branch:** `experimental/extreme-performance`  
**Reference Commit (`baseline-ref`):** `ef4c5da36bfac7cee4467447214e129e20a7eb70`  
**Target Platform:** Apple Silicon ARM64 (`Apple M2`, macOS 26.0+, Swift 6.2 / C11 / ARM64 Assembly)

## 1. High-Level Layered Hybrid Architecture

Iridescence Reader Extreme combines three specialized layers without breaking Apple AppKit / PDFKit / Vision safety invariants:

```
┌────────────────────────────────────────────────────────────────────────┐
│                       AppKit UI & Orchestration (Swift 6)              │
│  AppDelegate · CommandPalette · HomeScreen · WorkspaceOutline ·        │
│  PDFPageThumbnailController · PDFSearchController · OCRService         │
│  • Differential table reloads + NSView cell reuse (`makeView`)         │
│  • O(1) main-thread UI + off-main background work (`Task.detached`)    │
│  • Adaptive clean-tab eviction (`maxResidentCleanDocuments = 3`)       │
│  • macOS 15+/26+ `Synchronization.Mutex` on hot pools (`4.78 ns`)      │
└───────────────────────────────┬────────────────────────────────────────┘
                                │ Batched FFI (few calls per search/scan)
┌───────────────────────────────▼────────────────────────────────────────┐
│                    IridescenceNativeCore (C11 + NEON)                  │
│  • `ir_fs_scan_pdfs` (`ir_fs_scan.c`): Darwin `getattrlistbulk` +      │
│    `fstatat` + `dev+ino` symlink cycle table                           │
│  • `IrNativeIndex` (`iridx_store.c`): bit-63 tagged `mmap(PROT_READ,   │
│    MAP_PRIVATE)` read-only cache + contiguous mutable UTF-8 slab       │
│  • `IrBloom256` (`iridx_simd.c`): Golden-ratio 256-bit bigram Bloom    │
│  • `ir_neon_find_ci` (`iridx_simd.c`): Branchless 16B NEON case-fold   │
│  • `ir_utf8_collapse_ws`: Zero-allocation C snippet formatter          │
└───────────────────────────────┬────────────────────────────────────────┘
                                │ Leaf kernel dispatch (ASCII check)
┌───────────────────────────────▼────────────────────────────────────────┐
│                 Apple M2 ARM64 Assembly (`iridx_neon_arm64.s`)         │
│  • `_ir_is_ascii_arm64`: 64B `ldp`+`umaxv` leaf kernel (`110–123 GB/s`)│
│  • `_ir_neon_find_ci_arm64`: 32B unrolled leaf substring kernel        │
│    (retained & tested via 8,198 guard-page checks; C+NEON kept primary)│
└────────────────────────────────────────────────────────────────────────┘
```

## 2. Final Source Code Proportion

Measured via `wc -l` across `Sources/`:

| Language / Component | Files | Lines of Code | Share |
|---|---:|---:|---:|
| Swift (`Sources/IridescenceCore/*.swift`, `Sources/IridescenceApp/main.swift`) | 26 | 13,706 | 86.75% |
| C11 (`Sources/IridescenceNativeCore/*.c`, `include/*.h`) | 4 | 1,631 | 10.32% |
| ARM64 Assembly (`Sources/IridescenceNativeCore/iridx_neon_arm64.s`) | 1 | 463 | 2.93% |
| C++ / Metal | 0 | 0 | 0.00% |
| **Total (`Sources/`)** | **31** | **15,800** | **100.00%** |

## 3. Data & Execution Flows

### 3.1 Filesystem Traversal & Workspace Synchronization
1. `WorkspaceNode.collectAllPDFEntries` invokes `ir_fs_scan_pdfs` (`Sources/IridescenceNativeCore/ir_fs_scan.c`).
2. Each directory opens via `O_RDONLY | O_DIRECTORY | O_CLOEXEC`, records `(st_dev, st_ino)` in an open-addressed hash table for O(1) symlink cycle prevention, and batches child metadata via Darwin `getattrlistbulk(ATTR_CMN_NAME | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_FILE_DATALENGTH)`. Falls back automatically to `fdopendir` + `readdir` + `fstatat` when `ENOTSUP`/`EINVAL` occurs.
3. Deduplicates shadowed `.filename.pdf.icloud` placeholders against materialized files in O(N), respects depth <= 25 and count <= 50,000, and returns one contiguous C result array to Swift.

### 3.2 `IRIDX1` Index Storage & Zero-Copy `mmap`
- On warm workspace load (`WorkspaceIndex.loadNativeCacheFile`), `ir_index_load_iridx1_mmap` opens the SHA-256-keyed `.bin` cache (`O_RDONLY`), maps it via `mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0)`, issues `madvise(..., MADV_SEQUENTIAL)` for single-pass magic/UTF-8/DoS validation and `IrBloom256` computation, then closes `fd`.
- Document paths and page UTF-8 slices point directly into `mmap_base` tagged with bit 63 (`IR_OFFSET_MMAP_BIT = 1ULL << 63`). Newly parsed or updated PDFs append into the contiguous heap `slab` (bit 63 clear). Both coexist transparently until `ir_index_clear` unmaps `mmap_base`.
- Full Swift `[String]` arrays are never eagerly allocated in RAM; `IndexedDocument` is materialized lazily only when requested by `document(forPath:)` or `allDocuments()`.

### 3.3 Full-Text Search Pipeline
1. Query normalization runs once per search (`trimmed`, ASCII detection, `foldedQuery`, Golden-ratio 256-bit `IrBloom256`).
2. `scope` matching uses precomputed `logicalPathTrimmedUTF8` byte slices (`Array<UInt8>.starts(with:)`) and flat `entriesByDocIdx` lookup (O(1) array indexing).
3. One batched FFI call (`ir_index_search_batch`) scans active sorted document indices across a cursor (`start_doc_pos`, `start_page_pos`):
   - **Bloom prefilter**: 4-word bitwise subset test `(pg->bloom.w[k] & q.w[k]) == q.w[k]` skips >99% of non-matching pages in ~3 instructions.
   - **ASCII fast path**: `ir_neon_find_ci` executes branchless NEON lowercase + first/last byte filtering (up to `15.5 GB/s`). Confirmed ASCII hits return offsets to Swift where `buildASCIISliceSnippet` formats only the ~100-byte window around the match via `ir_utf8_collapse_ws`.
   - **Unicode / Diacritic path**: Non-ASCII pages or queries return candidates (`needs_icu_verify = 1`) for exact `String.range(of:options:[.caseInsensitive, .diacriticInsensitive])` verification, lazily caching folded `IrBloom256` back via `ir_index_set_page_bloom256`.

### 3.4 Isolation Guarantees
- Bundle Identifier: `com.iridecence.pdfreader.extreme`
- URL Scheme: `iridescence-reader-extreme`
- Dynamic Cache Directory: `~/Library/Caches/<BundleIdentifier>/` (or `IRIDESCENCE_QA_CACHE_DIR`)
- Build Artifacts: `artifacts/baseline/` vs `artifacts/extreme/` + `Iridescence.dSYM`
- Separate `/tmp/iridescence-extreme-*` SwiftPM scratch directories and synthetic test fixtures.
