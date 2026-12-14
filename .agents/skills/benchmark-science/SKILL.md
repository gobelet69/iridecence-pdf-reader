---
name: benchmark-science
description: Statistically rigorous benchmarking with warmup, repetitions, median/mean/p95/variance, confounding control, and JSON/CSV telemetry.
---

# Benchmark Science

## Methodology
1. **Warmup & Repetitions**: Always run at least 1–2 warmup iterations before collecting N >= 5 timed iterations (N >= 3 for multi-second workloads).
2. **Statistics**: Report `median`, `mean`, `p95`, `min`, `max`, `stddev`, and `CV%` (`stddev / mean * 100`). Never cherry-pick best runs.
3. **Confounding Factors**: Record thermal state, power source (AC/battery), memory pressure, cold vs warm cache, build flags, and OS version alongside every result.
4. **Distinguish Scopes**: Clearly label **microbenchmarks** (e.g., SIMD substring scan), **offscreen integration** (e.g., index+search, CGPDF thumbnailing), and **GUI/AppKit measurements** (launch-to-interactive, scroll, Visual QA).
5. **Acceptance Threshold**: Require >= 5% reproducible improvement (latency or memory) with zero regression on major scenarios unless maintenance cost is near-zero and improvement is statistically clean.
