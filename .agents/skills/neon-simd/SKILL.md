---
name: neon-simd
description: ARM NEON vectorization (<arm_neon.h>) for byte scanning, case-insensitive ASCII search, bitmask extraction, and prefiltering with scalar fallbacks.
---

# ARM NEON SIMD Engineering

## Patterns
1. **16-byte & 64-byte Unrolled Loops**: Use `uint8x16_t` (`vld1q_u8`) with 4x unrolling (`vld1q_u8` x4) only when `len >= 64`, avoiding branch penalties on short strings.
2. **Fast ASCII Case-Folding**:
   - Range check `'A'..'Z'`: `vsubq_u8(v, vdupq_n_u8('A'))` <= `25` (`vcleq_u8`) -> bitwise OR `0x20`. Faster than two separate `>= 'A'` and `<= 'Z'` comparisons!
3. **First/Last Byte SIMD Search**:
   - Broadcast folded first and last bytes of the needle, probe `haystack[i]` and `haystack[i + nlen - 1]`, AND the comparison masks, reduce with `vmaxvq_u8` (single instruction non-zero check on AArch64!), and extract bitmasks only on rare candidate hits.
4. **No Over-Read**: Handle remaining `< 16` (or `< 64`) bytes with scalar tail or overlapping end-aligned load ONLY when `len >= 16`.
5. **Compare Against libc**: Always benchmark against `memchr`/`memmem` and Foundation; keep NEON only where it wins reproducibly.
