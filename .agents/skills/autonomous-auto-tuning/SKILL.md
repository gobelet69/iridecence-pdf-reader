---
name: autonomous-auto-tuning
description: Systematic hypothesis -> variant generation -> compile -> benchmark -> keep/reject loop with documented experiment logs.
---

# Autonomous Auto-Tuning

## Experiment Loop
1. Define hypothesis and baseline metric.
2. Implement isolated candidate variants (e.g., unroll factors 1x/2x/4x, buffer sizes, worker counts 2/4/8, Swift vs C vs NEON vs ASM, compiler flags).
3. Compile in Release (`-O -whole-module-optimization`).
4. Verify exact functional equivalence FIRST (differential test against reference).
5. Run multi-iteration benchmark and record median/p95/variance + memory footprint.
6. **Keep** only if accepted by criteria; **Reject** and log negative/neutral results in `REJECTED_EXPERIMENTS.md` so failed ideas are never repeated.
