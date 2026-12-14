---
name: accelerate-framework
description: Using Apple Accelerate (vImage, vDSP) for vectorized image/buffer operations when profiling reveals a pixel-level bottleneck.
---

# Accelerate Framework (vImage / vDSP)

## Usage Guidelines
1. Prefer `vImage` (`vImageScale_ARGB8888`, `vImageConvert_*`) over manual loops or repeated `CGContext` redraws if downscaling/color-converting raw pixel buffers becomes a measurable hotspot.
2. Zero-copy buffer wrapping: construct `vImage_Buffer` directly over pooled `malloc`/aligned pixel buffers without copying.
3. Verify visual equivalence (pixel MAE/PSNR) and OCR text equivalence against CoreGraphics baseline before accepting any `vImage` path.
