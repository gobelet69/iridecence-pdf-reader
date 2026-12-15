# NATIVE SECURITY AUDIT — C11 Storage, Scanner & SIMD Engine

**Audited Modules**:
- `Sources/IridescenceNativeCore/include/iridescence_native.h`
- `Sources/IridescenceNativeCore/iridx_store.c`
- `Sources/IridescenceNativeCore/iridx_simd.c`
- `Sources/IridescenceNativeCore/ir_fs_scan.c`

---

## 1. Static Analysis & Compiler Hardening

Executed Apple Clang `21.0.0` Static Analyzer (`clang --analyze`) + maximum strict warnings (`-Wall -Wextra -Wconversion -Wshadow -Wformat=2 -Werror -std=c11 -mcpu=apple-m2`):

- **Initial Analyzer Findings (Fixed)**:
  1. `ir_fs_scan.c:248`: dead increment `field += sizeof(data_len)` at end of `ATTR_FILE_DATALENGTH` block (`[deadcode.DeadStores]`). **Fixed** by removing unused tail increment.
  2. `ir_fs_scan.c:28-30` & `452-453`: in `ir_dir_set_init()`, if the first `calloc(cap, sizeof(IrDirID))` succeeded and the second `calloc(cap, sizeof(uint8_t))` failed on OOM, returning `false` without freeing `s->entries` leaked (`[unix.Malloc]`). **Fixed** with immediate cleanup on partial `calloc` failure.
- **Post-Fix Analyzer Status**: **0 warnings / 0 errors** across all C translation units (`ir_fs_scan.c`, `iridx_simd.c`, `iridx_store.c`).

---

## 2. Memory Safety & Integer/Bounds Verification

| Threat Surface | Mechanism in Extreme II | Verification |
|---|---|---|
| **Truncated / Corrupt `IRIDX1`** | Strict remaining-byte checks (`need <= blob_len - off` avoiding unsigned wraparound) before every `ir_read_u32_le` / `ir_read_u64_le` / UTF-8 scan | Verified at **every byte offset `0..valid_len-1`** + 50,000 ASan/UBSan fuzz iterations (`PASS`) |
| **Integer Overflow on Size Calc** | `__builtin_add_overflow` & `__builtin_mul_overflow` in `ir_ensure_pages`, `ir_ensure_slab`, `ir_index_add_doc`, `ir_index_serialize_subset_iridx1` | Strict DoS clamps (`IR_MAX_ITEM_COUNT = 50000`, `IR_MAX_PATH_LEN = 4096`, `IR_MAX_PAGE_COUNT = 25000`, `IR_MAX_PAGE_TEXT_LEN = 5000000`) |
| **Invalid UTF-8 in Cached Blobs** | `ir_valid_utf8()` (fast-path `ir_is_ascii_arm64` NEON + strict scalar RFC 3629 surrogate/overlong/range validator) rejects invalid UTF-8 before indexing descriptors | Exercised via 50k ASan/UBSan random byte & bit-flip fuzzing (`PASS`) |
| **Zero-Copy `mmap` Lifetime** | `mmap(..., PROT_READ, MAP_PRIVATE, ...)` closes `fd` immediately after `mmap`; unmaps cleanly inside `ir_unmap_file()` on `ir_index_clear` / `ir_index_destroy` serialized under `WorkspaceIndex.lock` | Checked under `PROT_READ` isolation + crash/reopen stress |
| **Streaming Write Lifetime & Atomicity** | `IrStreamWriter` opens `.tmp` (`0600`, `O_RDWR \| O_CREAT \| O_TRUNC`), patches header `doc_count` + `fflush` + `fsync` + `fclose` BEFORE atomic `rename()`; aborts & unlinks `.tmp` on any partial error or signal | Verified via `SIGKILL`/`SIGTERM` interruption tests & ASan |
| **Swift <-> C Pointer Lifetimes** | Every `UnsafeBufferPointer` (`flatScratch`, `pathBytes`, `activeIndices`, `needleBytes`) spans ONLY the synchronous C call; C does NOT retain raw Swift pointers (copies into `slab` or writes directly to `FILE *` inside call) | Audited & tested under Swift + C ASan |
