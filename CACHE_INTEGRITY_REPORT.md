# CACHE INTEGRITY & CRASH CONSISTENCY REPORT

**Format**: `IRIDX1` (`Sources/IridescenceNativeCore/iridx_store.c` + `WorkspaceIndex.swift`)  
**Storage Location**: Isolated per-workspace directory (`SHA256(canonicalRoot).bin` under `~/Library/Application Support/.../workspace_indexes/` or `IRIDESCENCE_QA_CACHE_DIR/workspace_indexes/`).  
**Validation Suite**: `benchmarks/test_cache_integrity.swift` + `benchmarks/fuzz_native.c`

---

## 1. Crash-Safe Atomic Publication Protocol

Both in-process **Architecture A** (`IrStreamWriter`) and out-of-process **Architecture B** (`IridescenceIndexer`) implement strict atomic write-then-rename semantics:
1. Open temporary sibling file `*.tmp` with `O_RDWR | O_CREAT | O_TRUNC`, mode `0600` (same directory/APFS volume as `.bin` for atomic POSIX `rename()`).
2. Write 10-byte `IRIDX1` header with placeholder `doc_count = 0`, then stream every document directly via 64 KB `setvbuf` buffer (checking overflow & bounds limits on every field).
3. In `ir_stream_writer_finish()`: `fflush(fp)` -> seek byte `6` -> write final `doc_count` -> `fflush(fp)` -> `fsync(fd)` -> `fclose(fp)` -> POSIX `rename(tmp_path, final_path)`.
4. **Architecture B post-publish check**: `IridescenceIndexer` verifies the published `.bin` header, bounds, and UTF-8 validity via `ir_index_load_iridx1_mmap()` before exiting `0`; if validation fails, unlinks the cache and returns non-zero so caller rebuilds safely.
5. **Signal & Cancellation Cleanup**: `SIGTERM` / `SIGINT` handlers in `IridescenceIndexer` abort worker loops immediately and `defer { ir_stream_writer_abort(writer) }` closes `FILE *` and `unlink()`s `.tmp`.

---

## 2. Empirical Integrity Verification (`benchmarks/test_cache_integrity.swift`)

All 6 crash/mutation scenarios executed cleanly against the compiled engine + `IridescenceIndexer` helper (`CACHE_INTEGRITY_ALL_TESTS: PASS`):

1. **Cold Build Verification**: Generated `SHA256(canonicalRoot).bin` atomically; immediate `search("TokenAlphaInitial")` succeeded cleanly.
2. **Same-Size Modification Detection**: Replaced `pdfA` text (`"TokenAlphaInitial"` -> `"TokenAlphaUpdated"`, identical byte length) with bumped `mtime`; re-indexing detected `mtime` delta, invalidated old entry, rebuilt cache cleanly (`TokenAlphaUpdated` present, `TokenAlphaInitial` gone).
3. **Truncated `.bin` Recovery**: Truncated cache file to 50% size -> `WorkspaceIndex` safely rejected partial `mmap`, triggered clean rebuild without crashing (`TokenAlphaUpdated` restored).
4. **Corrupt / Garbage Header Recovery**: Overwrote `.bin` with `"GARBAGE_CORRUPT_HEADER_1234567890"` -> cleanly rejected and rebuilt (`TokenBetaInitial` restored).
5. **Rename & Stale Path Removal**: Moved `beta.pdf` -> `gamma_renamed.pdf` -> re-index purged old path and returned hits under `gamma_renamed.pdf`.
6. **Stream Abort & Helper `SIGTERM` Interruption**: Interrupted `IrStreamWriter` (`ir_stream_writer_abort`) AND killed `IridescenceIndexer` mid-parse (`SIGTERM` after 15 ms across 25 PDFs): verified `0` leftover `.tmp` files after clean abort AND pre-existing `.bin` stayed `100%` intact (`IRIDX1` header preserved) with seamless recovery on subsequent open.
