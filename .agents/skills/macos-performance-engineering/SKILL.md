---
name: macos-performance-engineering
description: End-to-end macOS AppKit/Swift performance engineering discipline covering main-thread responsiveness, Mach/VM memory footprints, IPC/syscalls, and energy efficiency.
---

# macOS Performance Engineering

## Core Principles
1. Never block the main actor / main runloop with filesystem traversal, PDF parsing, rasterization, or large sorts.
2. Separate microbenchmark wins from whole-app interactive latency and physical memory footprint (`task_vm_info.phys_footprint`).
3. Respect Apple Silicon 8 GB unified memory constraints: bound caches in bytes, listen to `DispatchSource.makeMemoryPressureSource`, and evict clean inactive state before macOS triggers swap compression.
4. Preserve AppKit visual fidelity (`NSVisualEffectView`, semantic colors, Auto Layout invariants) and never degrade accessibility or rendering quality.

## Checklist
- [ ] Measure `phys_footprint` alongside RSS (`vmmap --summary`).
- [ ] Keep main-thread work per frame under 16 ms (60 Hz) / 8 ms (120 Hz ProMotion).
- [ ] Coalesce resize/scroll/notification bursts before triggering `reloadData()` or layout passes.
- [ ] Verify changes with automated unit tests + Visual QA comparisons.
