---
name: arm64-assembly
description: Apple Silicon ARM64 ABI, callee-saved register discipline, stack alignment, Clang disassembly analysis, and guard-page boundary safety.
---

# ARM64 Assembly (Apple Silicon)

## Apple ARM64 ABI Rules
1. **Symbol Naming**: Mach-O requires a leading underscore (`_func_name`, `.globl _func_name`, `.p2align 4`).
2. **Registers**:
   - `x0–x7`, `v0–v7`: arguments / scratch.
   - `x9–x15`, `v16–v31`: caller-saved scratch.
   - `x19–x28`, `d8–d15` (lower 64 bits of `v8–v15`): **callee-saved** — must preserve if used.
   - `x29` (FP), `x30` (LR), `sp` must remain 16-byte aligned.
   - `x18` is reserved by Apple platform ABI — **never** touch `x18`.
3. **Justification Gate**: Always inspect `clang -O3 -S` output first. Keep hand-written `.s` ONLY if it measurably beats Clang `-O3` intrinsics AND passes guard-page tests (`PROT_NONE` before & after buffer across all alignments `0..15` and sizes `0..129`).
4. **Portability**: Guard with `#if defined(__aarch64__)` in C/headers and provide an identical C fallback for Intel (`x86_64`).
5. **Page-Safe Reads**: Never perform unmasked SIMD loads that cross past `[buf, buf + len)` into an adjacent unmapped page.
