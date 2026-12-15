---
name: allocator-engineering
description: Design zero-fragmentation scratch buffers, arena allocators, and zone pressure mitigation.
---

# allocator-engineering

Eliminate N-per-item heap churn, reuse flat capacity-capped scratch slabs, stream directly to disk, and test `malloc_zone_pressure_relief(NULL, 0)` empirically.
