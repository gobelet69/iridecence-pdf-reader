---
name: benchmark-reproducibility
description: Ensure alternating paired A/B benchmarks, environmental logging, medians, spread, and unaltered scoring baselines.
---
# Benchmark Reproducibility
1. Record OS, SDK, compiler, CPU/RAM, thermal state, power, swap, and concurrent processes before every run.
2. Use alternating A/B trials with warmup and report medians + p95/IQR, never cherry-picked runs.
3. Keep historical Phase I/II scoring formulas intact alongside any new Phase III efficiency score.
