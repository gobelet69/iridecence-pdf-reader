# REJECTED EXPERIMENTS — Iridescence Reader Extreme

All evaluated architectures and optimizations that failed our acceptance criteria (`>= 5%` reproducible benefit without functional, visual, or security regressions) are documented here alongside exact measured evidence.

## 1. SQLite FTS5 (`unicode61` & `trigram` Tokenizers) as Primary Search Index
- **Hypothesis**: SQLite FTS5 might beat in-memory/mmap linear SIMD scanning via inverted posting lists on 1,000–5,000 documents.
- **Harness**: `/Users/theodeville/Projets/Iridescence-Extreme/benchmarks/fts5_eval/fts5_bench.c` (`1,000` docs x `5` pages, `benchmarks/results/fts5-eval/fts5_bench.csv`).
- **Measured Comparison**:

| Engine / Tokenizer | Build+Persist Time | Disk Size | `hit_common_50` | `diacritic_resume` | `substring_midword` (`"plement"`) | Functional Verdict |
|---|---:|---:|---:|---:|---:|---|
| **`IrNativeIndex` (NEON)** | **1.426 ms** | **1.57 MB** | **0.0010 ms** | **0.1500 ms** | **0.0013 ms** (Exact) | **100% Exact** |
| SQLite `FTS5 (unicode61)` | 20.609 ms (14.4x slower) | 2.75 MB (1.75x) | 0.0703 ms (70x slower) | 0.0557 ms | **0 hits (BROKEN)** | Fails arbitrary substrings |
| SQLite `FTS5 (trigram)` | 98.269 ms (68.7x slower) | 9.11 MB (5.8x) | 0.1498 ms (150x slower) | **0 hits (BROKEN)** | 0.0857 ms (66x slower) | Fails diacritics (`resume` vs `résumé`) |

- **Rejection Reason**: Both FTS5 built-in tokenizers violate Iridescence search semantics (`unicode61` cannot match mid-word substrings like `"plement"`, `trigram` misses diacritic-folded matches without a complex custom tokenizer), while taking **14.4x–68.7x longer to build** and consuming **1.75x–5.8x more disk space** than `IRIDX1` + `mmap` + `IrBloom256`.

## 2. Accelerate `vImageScale_ARGB8888` & Metal `MPSImageLanczosScale` for Thumbnailing
- **Hypothesis**: High-res PDF rasterization once + GPU/Accelerate downsampling to thumbnail size (`160x208`) might outperform CoreGraphics vector rasterization at thumbnail size.
- **Harness**: `/Users/theodeville/Projets/Iridescence-Extreme/benchmarks/gpu_vimage_eval.swift` (`vector_50p.pdf`, `benchmarks/results/gpu-vimage-eval/gpu_vimage_eval.csv`).
- **Measured Comparison (median over 25 runs)**:
  - `Direct CGPDFPage -> 160x208`: **0.350 ms**
  - `CGContext downscale (1224 -> 160)`: **0.026 ms**
  - `vImageScale_ARGB8888 (kvImageHighQualityResampling)`: **1.004 ms** (**2.87x slower** than direct `CGPDFPage`, **38.6x slower** than `CGContext`)
  - `MPSImageLanczosScale` (Metal GPU command buffer): **0.906 ms** (**2.59x slower** than direct `CGPDFPage`)
- **Rejection Reason**: At thumbnail dimensions (`160x208`), GPU texture upload + command buffer scheduling (`0.906 ms`) and CPU resampling setup (`1.004 ms`) exceed the entire cost of directly rasterizing vector commands via CoreGraphics (`0.350 ms`). Keeping `CGPDFPage` direct rasterization into `CGContext` on worker queues is both faster and avoids extra intermediate pixel buffers.

## 3. Hand-Written ARM64 Assembly Substring Search (`_ir_neon_find_ci_arm64`) as Primary Search Kernel
- **Hypothesis**: Unrolling `ir_neon_find_ci` to 32 bytes/iteration in hand-written ARM64 assembly (`Sources/IridescenceNativeCore/iridx_neon_arm64.s`) with single horizontal reduction per 32 bytes would substantially outperform Clang `-O3 -mcpu=apple-m2` NEON C intrinsics (`ir_neon_find_ci`).
- **Harness**: `benchmarks/native_microbench.c` (`benchmarks/results/native-c-simd/microbench_m2.csv`).
- **Measured Comparison (`65,536` bytes, `nlen = 8`)**:
  - Clean miss (`align = 0`): C+NEON `4,441.17 ns` (`14.76 GB/s`) vs ARM64 ASM `4,217.89 ns` (`15.54 GB/s`) -> **+5.0% gain** (`4,318.22 vs 4,120.19 ns` aligned+3 = **+4.6%**).
  - Worst-case high-decoy buffer (`rhrhrh...`): C+NEON `43,203.19 ns` (`1.52 GB/s`) vs ARM64 ASM `49,856.33 ns` (`1.31 GB/s`) -> **-13.3% regression** (ASM loop re-evaluated `rbit+clz` on nibble bit clearing instead of holding shifted `tz`).
- **Decision**:
  - **Rejected `_ir_neon_find_ci_arm64` as default search kernel** (`g_prefer_arm64_asm` stays `false`, keeping C+NEON intrinsics primary for maintainability and superior decoy throughput, only <5% gap on pure misses).
  - **Accepted `_ir_is_ascii_arm64` as internal ASCII validator** because Clang's auto-vectorized scalar tail loop inflated `ir_is_ascii` code size and cost latency on 64B–64KB PDF page slices (`64B`: C+NEON `2.73 ns` vs ASM `2.01 ns` = **+26.4%**; `65KB`: `641.06 -> 593.94 ns` = **+7.4%**; peak **110.8–116.6 GB/s** uninstrumented / **123.15 GB/s** ASan run). Both ASM routines remain tested against 8,198 `PROT_NONE` guard-page boundary checks.

## 4. Swift `-Osize` Whole-Binary Size Optimization (`tier3_apple_m2_Osize`)
- **Hypothesis**: Compiling all Swift code with `-Osize` could improve L1i cache hit rates on Apple M2 enough to offset reduced inlining while shrinking the binary.
- **Harness**: `benchmarks/run_tier_matrix.sh` (`benchmarks/results/tiers/tier_comparison.csv`).
- **Measured Comparison vs `tier3_apple_m2_O` (`-O`)**:
  - Segment `__TEXT`: `-Osize` shrank `__TEXT` from `983,040 B` to `835,584 B` (**-15.0%**), though final Mach-O total file size grew slightly (`2,054,592 -> 2,121,808 B` due to metadata/linkedit).
  - Latency regressions under `-Osize`: `fs_scan_10k` `12.31 -> 13.30 ms` (**+8.0% slower**), `app_open_8_tabs` `478.28 -> 490.11 ms` (**+2.5% slower**), `index_cold_build_1000` `109.23 -> 110.12 ms`.
- **Rejection Reason**: `-O` delivers consistently lower end-to-end runtime latency across critical paths with minimal disk delta.
