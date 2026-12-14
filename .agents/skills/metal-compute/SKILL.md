---
name: metal-compute
description: Criteria and patterns for evaluating Metal compute shaders on Apple Silicon unified memory without unnecessary CPU/GPU sync overhead.
---

# Metal Compute Evaluation

## Decision Criteria
1. On Apple Silicon unified memory (`MTLStorageModeShared`), Metal avoids discrete PCIe copies, but command buffer encoding + submission + waitUntilCompleted still incurs ~100–300 µs fixed overhead.
2. **Only use Metal** when pixel/array volume is large enough (typically >1–4M pixels or batch kernels) that GPU parallelism beats CoreGraphics/vImage/NEON + dispatch latency.
3. For PDF rendering, keep `PDFKit`/`CGContext` (which already uses Apple's hardware-accelerated Quartz compositor). Never replace PDFKit rendering with custom Metal shaders.
4. Measure end-to-end wall time AND energy/GPU utilization before adopting any Metal kernel.
