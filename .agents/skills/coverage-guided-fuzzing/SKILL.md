---
name: coverage-guided-fuzzing
description: Fuzz IRIDX1 parsers, native C/NEON/ASM kernels, and malformed inputs with ASan/UBSan/TSan and guard pages.
---
# Coverage-Guided Fuzzing
1. Test `ir_index_load_iridx1`, `ir_index_load_iridx1_mmap`, and search/FS kernels under ASan, UBSan, TSan, and Clang Static Analyzer.
2. Use libFuzzer/coverage-guided mutation when supported by Clang, alongside seeded boundary/truncation/integer-overflow suites.
3. Validate every native SIMD/ASM kernel against scalar reference with `PROT_NONE` guard pages.
