---
name: metal-rendering-evaluation
description: Benchmark Metal unified-memory texture composition against CoreGraphics/CoreAnimation before adopting.
---
# Metal Rendering Evaluation
1. On Apple Silicon unified memory, test `MTLStorageMode.shared` textures for zero-copy CPU->GPU upload.
2. Measure actual end-to-end latency, GPU active time, energy, and Mach ports against CALayer/CoreGraphics.
3. Reject Metal complexity if CoreAnimation already achieves equal or better frame pacing and lower idle power.
