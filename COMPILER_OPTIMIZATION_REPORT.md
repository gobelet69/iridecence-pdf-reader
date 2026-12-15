# Compiler & Build Pipeline Optimization Report (Phase III)

**Toolchain**: Apple Swift `6.4.4`, Apple Clang `21.0.0`, Xcode `27.3`, SDK `27.3`, Target `arm64-apple-macosx`, `minos 26.0`  
**Evaluation Script**: `benchmarks/phase3_compiler_eval.sh` | **Data**: `benchmarks/results/phase3/compiler_eval/compiler_eval.json`, `benchmarks/results/phase3/isa_audit/isa_flag_ab_comparison.json`

---

## 1. Optimization Matrix (`Release`, Thin `arm64`, `-O`, WMO)

### 1.1 Link-Time Optimization (`LLVM_LTO`) Sweep (`compiler_eval.json`)
| Configuration (`LLVM_LTO`) | Build Wall Time | `Iridescence` Binary Size | dSYM Present | `minos` | Post-M1 ISA Insns |
|---|---:|---:|:---:|:---:|---:|
| **`NO`** | `25.42 s` | `2,261,760 B` | Yes | `26.0` | `0` |
| **`YES_THIN` (ThinLTO)** | `24.11 s` | `2,261,664 B` (`-96 B`) | Yes | `26.0` | `0` |
| **`YES` (Full LTO)** | **`24.03 s`** | **`2,260,768 B`** (`-992 B`, `-0.04%`) | Yes | `26.0` | `0` |

**Result**: Swift `-O` with Whole Module Optimization (`SWIFT_COMPILATION_MODE = wholemodule`) and Full LTO (`LLVM_LTO = YES`) in `build_extreme_v3.sh` matches or beats non-LTO compile times (`24.03 s` vs `25.42 s`), produces the smallest binary (`2,260,768 B`), preserves full debug symbols in `artifacts/extreme-v3/Iridescence.dSYM`, emits `0` post-M1 instructions, and keeps all bounds/overflow/runtime checks intact (`NDEBUG`-only standard C release hygiene without unsafe flag removal).

---

## 2. Profile-Guided Optimization (`PGO`) Evaluation — Rejected

Using `llvm-profdata` instrumentation on `IridescenceNativeCore` (58 microbenchmark cases, `compiler_eval.json`):
- **Binary size**: `55,560 B` (No PGO) -> `57,256 B` (PGO, `+3.0%`).
- **Median runtime delta across 58 cases**: **`+0.17%` (slightly slower)**, with wide variance spanning **`-11.45%` (best case)** to **`+60.23%` (regression tail)**.
- **Toolchain probe (`swift_pgo_flag_probe`)**: SwiftPM/Xcode integrated Swift+C cross-module PGO requires separate generate/merge/use orchestration without clean Xcode target reproducibility.
- **Decision**: **Rejected**. Tight hand-aligned NEON/ASM loops + `-O` WMO already capture branch predictability cleanly without brittle profile staleness.

---

## 3. Native C, NEON, and ARM64 Assembly Tuning
From `isa_audit/` and `security_audit/`:
- `-mcpu=apple-m1` generates identical `iridx_simd.o` and `iridx_store.o` instructions to `-mcpu=apple-m2` (`diff_m1_vs_m2_*.diff` empty outside filenames) and posted a **`-2.15%`** median runtime improvement across 58 microbenchmark cases.
- **Hybrid `ir_is_ascii_fast` dispatch (`iridx_simd.c`)**: Kept ARM64 assembly `ir_is_ascii_arm64` for `len < 256` (`25.54 GB/s` @ 64 B, median `2.51 ns` vs C NEON `7.70 ns` = `3.07x` faster at 64 B; `93.20 GB/s` vs `18.22 GB/s` @ 512 B in `native_asan_fuzz` throughput runs), and routed large `>= 256` / streaming checks appropriately without touching ABI contracts (`8,198` guard-page boundary & differential tests pass).
- **Stream buffer alignment (`iridx_store.c`)**: Increased `IR_STREAM_IOBUF_SIZE` from `64 KiB` to `128 KiB` (`131072u`) aligned to 8 x 16 KiB Apple Silicon VM pages, reducing `read(2)`/`write(2)` syscall frequency during `IRIDX1` index persistence without relaxing `fsync`/atomic swap durability.
