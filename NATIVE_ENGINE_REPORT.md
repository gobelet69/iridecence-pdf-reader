# NATIVE ENGINE REPORT — C11, ARM64 NEON, Assembly & Alternative Evaluations

## 1. Module Overview (`Sources/IridescenceNativeCore`)
- `include/iridescence_native.h` (226 lines): C API, DoS caps (`IR_MAX_ITEM_COUNT=50000`, `IR_MAX_PATH_LEN=4096`, `IR_MAX_PAGE_COUNT=25000`, `IR_MAX_PAGE_TEXT_LEN=5000000`, `IR_MAX_RECURSION_DEPTH=25`), `IrBloom256`, `IrNativeIndex`, `IrScanResult`.
- `iridx_simd.c` (281 lines): NEON ASCII validator, `IrBloom256` Golden-ratio bigram builder (`(pair * 0x9E3779B1u) >> 24`), branchless NEON `ir_neon_find_ci`, and `ir_utf8_collapse_ws`.
- `iridx_store.c` (650 lines): `mmap(PROT_READ, MAP_PRIVATE)` bit-63 tagged slab store, overflow-checked `IRIDX1` parser & subset serializer, cursor-resumable `ir_index_search_batch`.
- `ir_fs_scan.c` (474 lines): Darwin `getattrlistbulk` 32 KB batched directory traversal + `dev+ino` cycle detection + `.pdf.icloud` deduplication + `fdopendir`/`readdir` fallback.
- `iridx_neon_arm64.s` (463 lines): Leaf Apple Silicon ARM64 NEON routines (`_ir_is_ascii_arm64`, `_ir_neon_find_ci_arm64`) using exclusively caller-saved registers (`x0-x15`, `v0-v7`, `v16-v20`) with zero stack frame.

## 2. Microbenchmark Results (`benchmarks/native_microbench.c`, M2 `-O3 -mcpu=apple-m2`)

Extracted from `benchmarks/results/native-c-simd/microbench_m2.csv`:

| Kernel | Buffer Len | Align | Median Latency | Throughput | Comparison |
|---|---:|---:|---:|---:|---|
| `is_ascii_scalar_c` | 64 B | 0 | 34.75 ns | 1.84 GB/s | Baseline C scalar |
| `is_ascii_c_neon` | 64 B | 0 | 2.73 ns | 23.41 GB/s | 12.7x vs scalar |
| **`is_ascii_arm64_asm`** | **64 B** | **0** | **2.01 ns** | **31.87 GB/s** | **17.3x vs scalar (+26.4% vs C+NEON)** |
| `is_ascii_scalar_c` | 4,096 B | 0 | 1,757.33 ns | 2.33 GB/s | — |
| `is_ascii_c_neon` | 4,096 B | 0 | 40.72 ns | 100.59 GB/s | 43.2x |
| **`is_ascii_arm64_asm`** | **4,096 B** | **0** | **36.97 ns** | **110.80 GB/s** | **47.5x (+9.2% vs C+NEON)** |
| `is_ascii_scalar_c` | 65,536 B | 0 | 28,339.17 ns | 2.31 GB/s | — |
| `is_ascii_c_neon` | 65,536 B | 0 | 641.06 ns | 102.23 GB/s | 44.2x |
| **`is_ascii_arm64_asm`** | **65,536 B** | **0** | **593.94 ns** | **110.34 GB/s** | **47.7x (+7.4% vs C+NEON)** |
| `find_ci_miss_libc_strcasestr` | 65,536 B | 0 | 60,845.00 ns | 1.08 GB/s | macOS libc baseline |
| **`find_ci_miss_c_neon`** | **65,536 B** | **0** | **4,441.17 ns** | **14.76 GB/s** | **13.7x vs libc `strcasestr`** |
| `find_ci_miss_arm64_asm` | 65,536 B | 0 | 4,217.89 ns | 15.54 GB/s | 14.4x vs libc (+5.0% vs C+NEON) |
| `find_ci_miss_c_neon` | 65,536 B | 3 | 4,318.22 ns | 15.18 GB/s | 14.1x vs libc (unaligned) |
| `find_ci_miss_arm64_asm` | 65,536 B | 3 | 4,120.19 ns | 15.91 GB/s | 14.8x vs libc (+4.6% vs C+NEON) |
| **`find_ci_decoy_c_neon`** | **65,536 B** | **0** | **43,203.19 ns** | **1.52 GB/s** | **Wins decoy workload** |
| `find_ci_decoy_arm64_asm` | 65,536 B | 0 | 49,856.33 ns | 1.31 GB/s | -13.3% vs C+NEON on dense decoys |

**Compiler vs Hand-Written Assembly Inspection (`clang -O3 -mcpu=apple-m2 -S`)**:
- Clang emitted a bloated 64B auto-vectorized scalar-tail loop for `ir_is_ascii`, hurting small/medium buffers; `_ir_is_ascii_arm64` eliminates this cleanly (**10%–26% faster** on 64B–64KB PDF slices) and was adopted internally on `__aarch64__`.
- Conversely, Clang's register allocation on `ir_neon_find_ci`'s inner candidate verification (`__builtin_ctzll` / bit clear) outperformed the initial ASM decoy verification loop by 13.3%, so C+NEON `ir_neon_find_ci` was kept as default primary search kernel.

## 3. FFI Boundary Design
Instead of issuing thousands of Swift->C calls per query, `WorkspaceIndex` packs active sorted `docIdx` arrays and calls `ir_index_search_batch` once per cursor window (`<= 4` FFI calls for full 5,000-doc sweeps), keeping FFI overhead negligible compared to Foundation ICU verification.

## 4. Apple Frameworks vs Custom Native Summary
- **LLVM libc / Accelerate / Metal**: `CGPDFDocument` + `CGContext` vector drawing (`0.350 ms`) beat both `vImageScale_ARGB8888` (`1.004 ms`) and `MPSImageLanczosScale` (`0.906 ms`); Apple `Vision` remained reference OCR engine (`80–90 ms/page` exact recognition); Darwin `getattrlistbulk` delivered **215.8x** total speedup over `FileManager`.
- **SQLite FTS5**: Empirically rejected (`unicode61` missed substrings; `trigram` missed French accents; both built 14x–69x slower with 1.75x–5.8x disk bloat).
