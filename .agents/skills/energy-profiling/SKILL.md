---
name: energy-profiling
description: Measure CPU time, wakeups, interrupts, disk/GPU activity, memory compression, and power transparently.
---
# Energy Profiling
1. Distinguish direct energy counters (`powermetrics` when permitted) from indirect indicators (CPU%, `idlew`, `csw`, disk I/O, swap).
2. Eliminate background polling loops (`usleep` timers) in favor of event-driven `DispatchSource` or completion handlers.
3. Never fabricate watts or battery percentage estimates from raw CPU percentages.
