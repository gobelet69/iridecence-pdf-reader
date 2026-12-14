---
name: fuzzing-and-sanitizers
description: Running ASan, UBSan, TSan, differential fuzzing, and PROT_NONE mmap guard-page verification on native C and ARM64 assembly.
---

# Fuzzing & Sanitizers

## Verification Gates
1. **ASan + UBSan**: Run `swift test --sanitize=address` and compile C tests with `-fsanitize=address,undefined -fno-omit-frame-pointer`.
2. **TSan**: Run `swift test --sanitize=thread` over concurrent workspace indexing, search, cancellation, and thumbnail queues.
3. **Differential Fuzzing**: Generate thousands of random/adversarial inputs (corrupt headers, truncated blobs, edge UTF-8, NFD/NFC accents) and verify Extreme matches Reference 100%.
4. **Guard-Page Tests (SIMD/ASM)**: Allocate `mmap` regions bordered before and after by `PROT_NONE` pages (sized to `vm_page_size`). Test lengths `0..129` and alignments `0..15` directly up against the guard page so any 1-byte over-read immediately traps with `SIGSEGV`/`SIGBUS`.
