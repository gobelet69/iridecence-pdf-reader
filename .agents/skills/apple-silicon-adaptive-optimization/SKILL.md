---
name: apple-silicon-adaptive-optimization
description: Adaptive optimization across Apple Silicon M1-M5+ (Standard/Pro/Max/Ultra) without single-chip lock-in.
---
# Apple Silicon Adaptive Optimization
1. Never optimize exclusively for M2 or hardcode core/RAM constants (`4P+4E`, `8 GB`).
2. Use public sysctls (`hw.perflevel0.physicalcpu`, `hw.memsize`, `hw.cachelinesize`) and `ProcessInfo` to scale caches and worker pools dynamically.
3. Keep baseline ISA portable (`apple-m1` minimum) and dispatch specialized kernels only when probed and benchmarked superior.
