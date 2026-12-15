# MEMORY LIFECYCLE REPORT — Persistent Single-Process Timeline (`T0`–`T7`)

**Corpus**: `/tmp/iridescence-phase2-heavy-ws` (`300` multi-page PDFs, `8,300` pages, with vector & XObject streams)  
**Harness**: `benchmarks/mem_lifecycle_probe.swift` + `benchmarks/run_mem_lifecycle.sh` (all measurements executed inside ONE persistent process without app restart).

---

## 1. Cross-Architecture Comparison Table (`fast` Schedule: `T0` -> `T7`)

| Lifecycle Stage | Baseline (`ef4c5da`) | Extreme I (`702ac33`) | Arch A (In-Proc No Relief) | Arch A (+Relief) | **Extreme II (`auto` = Arch B Helper)** |
|---|---:|---:|---:|---:|---:|
| **Cold Index Wall Time** | 16,596.8 ms | 4,796.1 ms | 8,737.1 ms | 8,651.9 ms | **8,967.5 ms** *(8,828.0 ms in 120s run)* |
| **T0 Home Baseline** (`phys`) | 5.67 MB | 5.70 MB | 5.61 MB | 5.63 MB | **5.50 MB** |
| **T2 During Cold Parse Peak** (`GUI`) | 86.99 MB | 117.50 MB | 45.91 MB | 47.31 MB | **7.41 MB** *(Helper peak: **46.78 MB**)* |
| **Overall GUI Peak Footprint** | 86.99 MB | 122.30 MB | 70.99 MB | 75.91 MB | **37.97 MB** *(**−69.0%** vs Extreme I)* |
| **Combined Peak (`GUI + Helper`)** | 86.99 MB | 122.30 MB | 70.99 MB | 75.91 MB | **54.19 MB** *(**−55.7%** vs Extreme I)* |
| **T3 Post-Cold `0s`** (`phys`) | 86.99 MB | 81.34 MB | 27.24 MB | 27.39 MB | **20.31 MB** |
| **T4 Idle `5s`** (`phys`) | 59.09 MB | 57.22 MB | 19.50 MB | 19.56 MB | **11.50 MB** |
| **T4 Idle `15s`** (`phys`) | 59.09 MB | 57.25 MB | 19.50 MB | 19.59 MB | **11.53 MB** |
| **T4b With 3 Open PDFs + Thumbs** (`phys`) | 60.00 MB | 58.03 MB | 20.42 MB | 20.41 MB | **12.99 MB** |
| **T5 After Close / Home** (`phys`) | 43.99 MB | 58.03 MB | 20.42 MB | 20.41 MB | **13.00 MB** |
| **T5 After Close / Home** (`DefaultZone alloc`) | 8,103 KB | **34,500 KB** | 1,528 KB | 1,492 KB | **1,430 KB** *(**−95.9%** vs Extreme I)* |
| **T6 Warm Reopen Time** | 152.3 ms | 99.6 ms | 42.4 ms | 38.1 ms | **42.4 ms** *(87.3 ms in 120s run)* |
| **T6 Warm Reopen `phys` (`0s`)** | 46.91 MB | 69.91 MB | 41.25 MB | 42.11 MB | **37.81 MB** |
| **T7 Cycle #2 Cold Index Time** | *(cache hit)* | *(cache hit)* | 8,716.0 ms | 8,995.8 ms | **8,707.4 ms** *(Helper peak: **43.47 MB**)* |
| **T7 Post-Cycle #2 `0s` `phys` (Peak)** | 50.09 MB | 70.44 MB | 22.24 MB | 75.59 MB | **9.80 MB (37.97 MB)** |

---

## 2. Full 120-Second Idle Settlement Timeline (`extreme2_120s`)

Verified in single persistent process (`benchmarks/results/mem_lifecycle_extreme2_120s/probe.log`):

| Timepoint | `phys_footprint` | `resident` | `peak` | `DefaultMallocZone` `res` / `dirty` | `Malloc Small (empty)` `virt` / `res` / `dirty` |
|---|---:|---:|---:|---|---|
| `T0` Home | 5.58 MB | 26.17 MB | 5.58 MB | 2,624K / 2,624K | 2,608K / 80K / 80K |
| `T1` After FS Scan | 6.44 MB | 27.58 MB | 6.44 MB | — | — |
| `T2` Cold Index (`8.83s`) | **7.66 MB** GUI (+43.36 MB Helper) | 49.88 MB | 7.66 MB GUI | — | — |
| `T3` Post-Cold `0s` (`mmap`) | 20.41 MB | 78.73 MB | 36.31 MB | 31.6M / 15.8M (`2226K` alloc) | 36.0M / 25.9M / 12.2M |
| `T4` Idle `5s` | **11.61 MB** | 79.11 MB | 36.31 MB | — | — |
| `T4` Idle `10s` | **11.56 MB** | 79.11 MB | 36.31 MB | — | — |
| `T4` Idle `30s` | **11.61 MB** | 53.59 MB | 36.31 MB | 6,576K / 6,576K (`2355K` alloc) | 32.0M / 3,184K / 3,184K |
| `T4` Idle `60s` | **11.69 MB** | 16.94 MB | 36.31 MB | — | — |
| `T4` Idle `120s` | **11.69 MB** | **13.70 MB** | 36.31 MB | **1,248K / 1,248K** (`2432K` alloc) | **32.0M / 0K / 0K** (`3520K` swapped) |
| `T5` Close -> Home | **13.14 MB** | 20.84 MB | 36.31 MB | 4,384K / 4,384K (`1539K` alloc) | 32.0M / 112K / 112K |
| `T6` Warm Reopen (`87.3ms`) | 38.03 MB | 74.25 MB | 38.03 MB | 33.5M / 33.5M | 32.0M / 24.1M / 24.1M |
| `T7` Cycle #2 Cold (`8.79s`) | **9.67 MB** | 74.58 MB | **38.08 MB** | 33.5M / 33.5M | 32.0M / 24.1M / 24.1M |

## 3. Conclusion
Without restarting the application, **Extreme II automatically recovers from `20.41 MB` right after cold indexing down to `11.56 MB` within 5–10 seconds**, shrinks resident memory to `13.70 MB` (`0 KB` resident in `Malloc Small (empty)`) by `120s`, releases native heap down to `1,539 KB` when closing a workspace (`T5`), and exhibits zero cumulative growth across repeated full rebuilds (`T7` = `9.67 MB`, overall peak `38.08 MB`).
