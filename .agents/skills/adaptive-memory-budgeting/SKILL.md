---
name: adaptive-memory-budgeting
description: Scale document, thumbnail, and buffer caches across 8-64+ GB unified memory Macs using real pressure signals.
---
# Adaptive Memory Budgeting
1. Scale resident document budgets, thumbnail `totalCostLimit`, and scratch pools proportionally to physical RAM (8-64+ GB).
2. React to `.warning`/`.critical` memory pressure progressively without causing destructive thrashing/churn.
3. Measure `phys_footprint`, resident, compressed, purgeable, IOSurface, and helper cumulative footprints simultaneously.
