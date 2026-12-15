# ENERGY EFFICIENCY REPORT — Worker Concurrency & CPU Usage on M2 (8 GB)

**Hardware Target**: Apple M2 (4 Performance + 4 Efficiency cores, fanless, 8 GB Unified RAM, macOS 27.0)  
**Measurement Method**: Direct `getrusage` (`utime + stime` CPU time), wall clock throughput, `task_vm_info` footprint, and helper idle exit behavior. *(Note: hardware package wattage via `powermetrics` requires root `sudo` and was therefore not executed; CPU time, idle wake rate, peak footprint, and helper exit duration serve as transparent, non-fabricated efficiency proxies.)*

---

## 1. Sustained Indexing Concurrency Sweep (`300` PDFs / `8,300` Pages)

Measured via `benchmarks/stress_endurance.swift --sweep-workers` with `IRIDESCENCE_INDEXER_STATS=1`:

| Workers | Median Wall Time (ms) | Speedup vs 1W | Helper Peak `phys` (MB) | Combined `GUI + Helper` Peak (MB) | Thermal Drift (`r1 -> r3`) | M2 Core Profile |
|---:|---:|---:|---:|---:|---:|---|
| `1` | 17,184.8 ms | 1.00x | 27.22 MB (`25.84–27.22`) | ~35 MB | `-11.3%` *(cold warm-up)* | Single P-core |
| **`2`** *(Default on 8 GB)* | **8,771.2 ms** | **1.96x** | **47.97 MB** (`45.7–48.0`) | **~55 MB** | **`-2.3%`** | 2 P-cores; zero E-core/thermal penalty |
| **`4`** *(Balanced Max P-cores)* | **4,851.2 ms** | **3.54x** | **70.80 MB** (`64.7–70.8`) | **~78 MB** | **`+1.5%`** | All 4 P-cores saturated; matches Extreme I speed |
| `8` | 4,230.9 ms | 4.06x | **111.39 MB** (`101.7–111.4`) | ~119 MB | `+3.2%` | P + E cores; **+57% RAM** for only `+14%` speed |

**Conclusion**:
- On a fanless 8 GB Apple M2, **`2` workers** gives **98% per-core scaling efficiency (`1.96x`)**, negative thermal drift (`-2.3%`), and constrains peak helper RAM to `~48 MB` (`~55 MB` combined with GUI) — optimal for quiet thermal/battery efficiency and zero swap pressure.
- For batch speed when wall-clock time matters more than battery (`4` workers), `4` P-cores reach `4.85s` (`+1.5%` mild thermal drift), whereas **`8` workers is rejected**: forcing work onto the 4 E-cores plus doubling concurrent `PageLayout` arenas increases peak memory by `+57%` (`111.4 MB`) for marginal wall-time return (`4.23s`).

---

## 2. Idle & Architectural Power Drivers Eliminated

1. **Zero persistent background daemons**: Architecture B uses an ephemeral subprocess that exits (`exit(0)`) immediately after publishing the `.bin` cache, leaving `0` idle background timers or workers.
2. **Search idle cost**: Zero timers or background polling after index load; `DispatchSource` memory-pressure handler is kernel event-driven (zero polling wakeups).
3. **Thumbnail queue QoS**: Single serial queue (`qos: .userInitiated`) prevents thread explosion and CoreGraphics contention across cores.
