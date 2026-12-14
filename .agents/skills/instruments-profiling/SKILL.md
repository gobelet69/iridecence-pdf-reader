---
name: instruments-profiling
description: Empirical CPU, allocation, leak, and VM footprint profiling on macOS using xctrace, sample, vmmap, leaks, and Mach task_vm_info.
---

# Instruments & macOS Profiling

## Tooling Workflow
1. **CPU Hotspots**:
   - `xctrace record --template 'Time Profiler' --output trace.trace --launch -- <bin> <args>` (when supported) or `sample <pid> 5 -file sample.txt`.
2. **Memory & Footprint**:
   - `vmmap --summary <pid>` for dirty/resident/swapped/compressed breakdown by VM region (`MALLOC_*`, `CG image`, `CoreUI`, `mapped file`).
   - `leaks --atExit -- <bin>` or `leaks <pid>` for retain cycles and leaked malloc blocks.
   - Programmatic `task_vm_info.phys_footprint`, `resident_size`, and `rusage.ru_maxrss`.
3. **Thermal & Power**:
   - Check `pmset -g therm`, `pmset -g batt`, and `rusage` CPU time (`ru_utime + ru_stime`) before/after runs. Never bypass sudo for `powermetrics`.
