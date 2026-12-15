# SECURITY AUDIT — Iridescence Reader Extreme

## 1. Threat Model & Native Code Boundaries
Introducing C11 (`IridescenceNativeCore`), `mmap`, POSIX filesystem APIs, and ARM64 assembly introduces memory-safety surfaces around:
- Untrusted/corrupt `IRIDX1` binary caches loaded from disk.
- Deep directory trees, symlink cycles, and >4,096-byte paths in filesystem enumeration.
- Unaligned buffers, 0/1-byte strings, page-boundary reads in SIMD & ARM64 assembly kernels.
- Concurrent workspace switching (`beginWorkspace` / cancellation) vs background indexing & search.
- Unsaved dirty tab preservation and `~/Documents/MASTER` read-only protection.

## 2. Hardening Controls Implemented
1. **Strict Defensive DoS Bounds (`AGENTS.md` Rule 3.2)**:
   - C parser/builder/scanner enforce `IR_MAX_ITEM_COUNT = 50_000`, `IR_MAX_PATH_LEN = 4_096`, `IR_MAX_PAGE_COUNT = 25_000`, `IR_MAX_PAGE_TEXT_LEN = 5_000_000`, and `IR_MAX_RECURSION_DEPTH = 25`.
   - Checked integer arithmetic (`__builtin_add_overflow`, `__builtin_mul_overflow`) guards slab allocations, page tables, and `IRIDX1` serialization size calculations.
2. **Fail-Closed Parsing & `mmap` Lifetime Isolation (`iridx_store.c`)**:
   - `ir_index_load_iridx1` / `ir_index_load_iridx1_mmap` validate `"IRIDX1"` magic, count caps, remaining buffer bounds BEFORE reading every `uint32_t`/`uint64_t`/slice, and strict UTF-8 validity (`ir_valid_utf8`) before exposing any slice. Errors cleanly `ir_index_clear` / `munmap`.
   - `fd` is closed immediately after `mmap(..., PROT_READ, MAP_PRIVATE, ...)`; cache writes materialize atomic `.tmp` files and `rename` safely without corrupting mapped read-only inodes.
   - `WorkspaceIndex.lock` serializes all `IrNativeIndex` reads/writes cleanly (`TSan` verified 0 data races).
3. **Bounds-Safe SIMD & ARM64 Assembly (`iridx_simd.c`, `iridx_neon_arm64.s`)**:
   - `ir_is_ascii_arm64` processes 64B only while `len >= 64`, 16B while `len >= 16`, then scalar tail — NEVER reads past `buf + len`.
   - `ir_neon_find_ci_arm64` checks `i <= (hlen - nlen) - 31` before loading `[i .. i+31]` and `[i+nlen-1 .. i+nlen-1+31]` — NEVER reads a single byte past `haystack + hlen`.
4. **Master Folder & Save-As Alias Guards Preserved**:
   - All `PDFOriginalSaveTests` (alias escape rejection, read-only save fallback, invalid PDF protection, external modification preservation, `~/Documents/MASTER` write guard) remain enforced and passing.

## 3. Sanitizer, Guard-Page & Fuzz Verification Matrix

| Check | Command | Cases / Iterations | Outcome | Log File |
|---|---|---:|---|---|
| **C ASan + UBSan + `PROT_NONE` Guard Pages** | `clang -fsanitize=address,undefined -fno-omit-frame-pointer -O1 -g benchmarks/native_microbench.c ...` | **8,198** boundary & alignment cases adjacent to `mprotect(..., PROT_NONE)` pages | **PASSED (0 ASan/UBSan/SIGSEGV)** | `benchmarks/results/security/c_asan_ubsan_guard.log` |
| **Swift + C AddressSanitizer (`--sanitize=address`)** | `swift test --sanitize=address --scratch-path /tmp/iridescence-extreme-asan` | **52** tests (incl. 200 mutated `IRIDX1` fuzz blobs & all truncated prefixes) | **PASSED (52/52, 0 errors)** | `benchmarks/results/security/swift_asan.log` |
| **Swift + C ThreadSanitizer (`--sanitize=thread`)** | `swift test --sanitize=thread --scratch-path /tmp/iridescence-extreme-tsan` | **52** tests (concurrent index/search/tab/UI transitions) | **PASSED (52/52, 0 races)** | `benchmarks/results/security/swift_tsan.log` |
| **Live Leak Check (`leaks`)** | `leaks <PID>` on Release `.app` opening `workspace_1000` | Full process heap scan | **0 app leaks** (414 small OS `AppIntents` framework leaks identical to Baseline) | `benchmarks/results/extreme-final/leaks.txt` |

## 4. Compiler Security Posture
- Zero global `-Ounchecked` or `-ffast-math`.
- ARC, stack checks, strict ObjC `objc_msgSend`, and macOS hardened runtime/signing preserved; separate `.dSYM` (`6.59 MB`) retained outside the executable.
