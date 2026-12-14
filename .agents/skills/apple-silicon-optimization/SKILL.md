---
name: apple-silicon-optimization
description: Apple M-series microarchitecture tuning for P/E cores, 16KB VM pages, unified memory bandwidth, QoS scheduling, and thermal/energy discipline.
---

# Apple Silicon Optimization (M1/M2/M3/M4)

## Hardware Profile Rules (Baseline: Apple M2, 4P+4E, 8 GB Unified RAM, 16 KB VM Pages)
1. **16 KB Pages**: Align mmap regions, arenas, and guard-page tests to `vm_page_size` (`16384` bytes on Apple Silicon, `4096` on Intel). Never hardcode `4096`.
2. **QoS & Core Affinity**:
   - `.userInteractive`: Main thread UI, event handling.
   - `.userInitiated`: Visible thumbnails, active search, command palette scoring (prefer P-cores).
   - `.utility`: Background workspace indexing, cache compaction (allows E-core scheduling, avoids starving UI or spiking power).
3. **Bounded Parallelism**: Cap concurrent PDFKit/Vision tasks to `min(4, max(2, perfCoreCount))` to avoid memory spikes on 8 GB machines and thermal throttling.
4. **Energy Efficiency**: Eliminate polling timers (`sleep`/250ms loops when idle), coalesce disk writes, and avoid unnecessary CPU wakeups.
