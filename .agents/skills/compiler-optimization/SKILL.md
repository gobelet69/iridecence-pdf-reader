---
name: compiler-optimization
description: Evaluating Swift -O / -Osize / WMO, Clang -O2 / -O3, ThinLTO, dead stripping, and separate dSYMs safely without -Ounchecked or -ffast-math.
---

# Compiler & Linker Optimization

## Safe Production Flags
1. **Swift**: `-O` with `SWIFT_COMPILATION_MODE = wholemodule`. Benchmark `-O` vs `-Osize` for speed AND binary size. Never enable global `-Ounchecked`.
2. **C / C++**: Benchmark `-O2` vs `-O3` (with `-mcpu=apple-m2` only if targeting local arch, otherwise standard `arm64` / `x86_64` portable flags). Never use `-ffast-math`.
3. **Linker**: Test `LLVM_LTO = YES_THIN` (ThinLTO) + `DEAD_CODE_STRIPPING = YES` (`-dead_strip`).
4. **Diagnostics**: Keep `DEBUG_INFORMATION_FORMAT = dwarf-with-dsym` so crash stacks remain symbolicated while the main executable stays lean.
5. **Measure Every Flag Change**: Record binary size (`stat -f %z`), launch time, and benchmark throughput before/after each flag change.
