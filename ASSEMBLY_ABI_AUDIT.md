# ASSEMBLY ABI AUDIT — Apple ARM64 (`iridx_neon_arm64.s`)

**File Audited**: `Sources/IridescenceNativeCore/iridx_neon_arm64.s` (463 lines, guarded by `#if defined(__aarch64__)`)  
**Exported Functions**:
1. `_ir_is_ascii_arm64(const uint8_t *buf /*x0*/, size_t len /*x1*/)` (lines 9–64)
2. `_ir_neon_find_ci_arm64(const uint8_t *haystack /*x0*/, size_t hlen /*x1*/, const uint8_t *needle_lower /*x2*/, size_t nlen /*x3*/)` (lines 76–462)

---

## 1. Apple ARM64 (AAPCS64 + Darwin) Compliance Checklist

| ABI Rule | Verification Result | Audited Lines |
|---|---|---|
| **Platform-reserved register `x18`** | **PASS** — Never referenced anywhere in file | Lines 1–463 |
| **Callee-saved GPRs (`x19–x28`, `x29`/`fp`, `x30`/`lr`)** | **PASS** — Pure leaf functions; uses only caller-saved `x0–x15` | Lines 11–63, 78–461 |
| **Callee-saved SIMD/FP (`d8–d15` / low 64 bits of `v8–v15`)** | **PASS** — Uses only caller-saved `v0–v7` and `v16–v20` (`v8–v15` completely untouched) | Lines 20–42, 88–457 |
| **Stack pointer alignment & red zone** | **PASS** — Zero stack frame, zero `sp` modification, zero stack spills | Lines 12, 79 |
| **CFI unwind metadata & alignment** | **PASS** — `.p2align 4` (`16 B`), `.cfi_startproc` / `.cfi_endproc`, Darwin `__TEXT,__text` | Lines 2, 10–12, 64, 77–79, 462 |
| **Return value width (`int` vs `ssize_t`)** | **PASS** — `ir_is_ascii_arm64` returns `w0` (`1`/`0`), `ir_neon_find_ci_arm64` returns signed 64-bit `x0` (`offset` or `-1`) | Lines 58–63, 227, 265, 303, 349, 436, 460 |
| **LTO / ThinLTO Symbol Visibility** | **PASS** — `.globl _ir_*` C-mangled Darwin symbols assemble cleanly alongside `-flto=thin` C objects | Tested in `build_extreme.sh` / `build_extreme_v2.sh` |

---

## 2. Memory Bounds & Guard-Page Verification

- **`_ir_is_ascii_arm64`**:
  - NULL (`cbz x0`) or zero-length (`cbz x1`) returns `1` immediately without dereference (lines 13–14).
  - 64-byte NEON loop runs ONLY while `len >= 64` (lines 16–31), 16-byte loop while `len >= 16` (lines 33–44), scalar byte tail for `0..15` (lines 46–55).
- **`_ir_neon_find_ci_arm64`**:
  - NULL checks on `haystack`, `needle_lower`, `nlen == 0`, and `hlen < nlen` (`b.lo`) all return `-1` cleanly before any load (lines 80–84).
  - `L_find_loop32`: guards `i <= (hlen - nlen) - 31`, so `ldp q2, q3, [x10]` at `i + (nlen - 1)` reads at most index `(hlen - nlen - 31) + (nlen - 1) + 31 = hlen - 1`. **Never reads 1 byte past `haystack + hlen`!** (lines 108–152).
  - `L_find_loop16`: guards `i <= (hlen - nlen) - 15`, reading at most `hlen - 1` (lines 155–184).
  - Note on `L_nlen1_check32` (`add x9, x8, #32; cmp x9, x1` at line 369): sound for all realistic allocations (`hlen < SIZE_MAX - 32`, well below ARM64 48-bit virtual address cap and enforced `IR_MAX_PAGE_TEXT_LEN = 5,000,000`).
- **Empirical Verification (`benchmarks/fuzz_native.c`, ASan+UBSan)**:
  Both kernels passed `GUARD_PAGE_ASM_SIMD: PASS` right-aligned and left-aligned directly against `PROT_NONE` guard pages across lengths `{0, 1, 2, 3, 4, 7, 8, 15, 16, 17, 31, 32, 33, 47, 63, 64, 65, 95, 127, 128, 129, 255, 511, 1024}` and needle lengths `1..37` with 100% bit-exact agreement against C & scalar references.
