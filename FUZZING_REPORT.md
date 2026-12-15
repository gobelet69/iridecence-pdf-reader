# FUZZING REPORT — Native C, NEON, ARM64 Assembly & `IRIDX1` Store

**Fuzz Harness**: `benchmarks/fuzz_native.c`  
**Sanitizers**: `-fsanitize=address,undefined -fno-omit-frame-pointer` (Apple Clang `21.0.0`, `-Wall -Wextra -Werror`)  
**PRNG**: Deterministic `xorshift64` (`seed = 0x517cc1b727220a95`)

---

## 1. Guard-Page Boundary & Differential Testing (`GUARD_PAGE_ASM_SIMD`)

Using 3-page `mmap` arenas (`[PROT_NONE] [PROT_READ|PROT_WRITE] [PROT_NONE]`):
- **Targets**: `ir_is_ascii`, `ir_is_ascii_arm64`, `ir_neon_find_ci`, `ir_neon_find_ci_arm64`, `ir_neon_ascii_bloom256`, `ir_neon_ascii_bloom64`, `ir_bloom256_compute`, `ir_utf8_collapse_ws`.
- **Cases Covered**:
  - `24` buffer sizes (`0..1024`, covering every NEON 16/32/64 boundary and `+/- 1` byte misalignment) x `2` alignments (flush against upper `PROT_NONE` guard and flush against lower `PROT_NONE` guard) x `40` random payloads = `1,920` buffer states, cross-tested against `9` needle lengths (`1..37`) = `> 17,000` differential kernel invocations + NULL/zero-length safety checks.
- **Result**: **`GUARD_PAGE_ASM_SIMD: PASS`** (`0` segfaults, `0` ASan OOB accesses, `0` UBSan findings, `0` ASM/C/scalar mismatches, `0` Bloom false negatives). *(Note: an initial harness discrepancy in `ref_collapse_ws` leading/trailing space trimming caught that `ir_utf8_collapse_ws` intentionally trims outer whitespace; reference updated to match exact specification.)*

---

## 2. Format, `mmap`, Streaming & Search Fuzzing (`FUZZ_IRIDX1_50000_ITERS`)

- **Exhaustive byte-by-byte truncation**: Truncated valid 4-doc/8-page `IRIDX1` blob at **every** byte position `0 .. valid_len - 1` -> `ir_index_load_iridx1` cleanly returned `-1` on 100% of truncated inputs.
- **Streaming + `mmap` round-trip**: `IrStreamWriter` (`ir_stream_writer_open -> copy_doc -> finish`) -> `ir_index_load_iridx1_mmap` -> `ir_index_search_batch` (`8/8` hits returned cleanly).
- **50,000 Seeded Fuzz Iterations**:
  - Bit-flips (1..6 bit mutations on valid `IRIDX1` headers/lengths/strings).
  - Integer extremes (`UINT32_MAX`, `IR_MAX_PAGE_TEXT_LEN + 1` injected into 32-bit length prefixes).
  - Pure pseudo-random buffers (`0..4095` bytes), valid/invalid UTF-8 sequences, and `200` on-disk `ir_index_load_iridx1_mmap` parses over mutated files.
- **Result**: **`FUZZ_IRIDX1_50000_ITERS: PASS`** (`0` crashes, `0` ASan heap/stack/global buffer overflows, `0` leaks, `0` UBSan undefined shifts/overflows/unaligned accesses, `0` hangs).
