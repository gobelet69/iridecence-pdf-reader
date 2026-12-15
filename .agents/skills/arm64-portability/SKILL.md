---
name: arm64-portability
description: Verify ARM64 instruction portability across Apple Silicon generations via otool disassembly and flag audits.
---
# ARM64 Portability
1. Compile default portable binaries with `-mcpu=apple-m1` (or `-mcpu=apple-m1 -mtune=apple-m2`) so M1+ hosts never hit SIGILL.
2. Audit binaries with `otool -tV` for post-M1 instructions (`bfdot`, `smmla`, `bti`, `sve`, `sme`, `mops`, etc.).
3. Validate ABI, register preservation, stack alignment, and `vm_page_size` (`16384`) compatibility on ARM64.
