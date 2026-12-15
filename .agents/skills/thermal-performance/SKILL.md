---
name: thermal-performance
description: Profile sustained throughput and thermal scaling on fanless Apple M2.
---

# thermal-performance

Sweep worker counts (`1, 2, 4, 8`), monitor `ProcessInfo.thermalState`, and avoid saturating all cores permanently for marginal speed.
