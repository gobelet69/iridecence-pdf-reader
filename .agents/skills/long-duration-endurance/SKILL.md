---
name: long-duration-endurance
description: Execute multi-duration soak and stress campaigns (5m to 8h) with plateau vs linear-leak detection and safety limits.
---
# Long-Duration Endurance
1. Run Reading, Student, Stress, and Idle Soak scenarios across progressive durations (5m, 15m, 30m, 1h, 4h, 8h as feasible).
2. Log `phys_footprint`, peak, CPU, threads, Mach ports, swap, and thermal state per epoch/interval to CSV.
3. Include automatic memory/swap safety abort guards so tests never compromise host stability.
