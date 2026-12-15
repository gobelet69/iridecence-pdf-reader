---
name: assembly-abi-validation
description: Audit Apple ARM64 `.s` routines for ABI compliance, x18, stack alignment, and LTO.
---

# assembly-abi-validation

Verify callee-saved x19-x28/d8-d15, x18 non-use, 16B stack alignment, zero OOB SIMD loads via `PROT_NONE` guard pages.
