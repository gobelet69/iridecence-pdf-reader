---
name: binary-serialization
description: Zero-overhead binary encoding/decoding for IRIDX1/IRIDX2 caches with upfront sizing, direct buffer writes, and strict DoS bounds.
---

# Binary Serialization (`IRIDX1`)

## Rules
1. **Backward Compatibility**: Always retain ability to read valid `IRIDX1` files cleanly.
2. **Single Allocation Write**: Perform a fast pass to compute exact serialized byte size (`6 + 4 + sum(...)`), reserve once, and write little-endian integers + raw UTF-8 bytes directly via `UnsafeMutableRawBufferPointer` (zero intermediate `[UInt8]` arrays).
3. **Zero-Copy Decode**: Read directly from mapped `Data` pointers (`withUnsafeBytes`), validating every length against `AGENTS.md` bounds (`50_000` docs, `4_096` path, `25_000` pages, `5_000_000` page text) before allocating any `String`.
4. **Atomic Writes**: Write to a temp file beside target and `rename()` atomically only if workspace generation still matches.
