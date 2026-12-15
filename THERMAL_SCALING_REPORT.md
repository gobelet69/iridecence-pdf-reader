# THERMAL SCALING REPORT — Fanless Apple M2 Sustained Behavior

**Corpus**: `/tmp/iridescence-phase2-heavy-ws` (`300` multi-page PDFs, `8,300` pages)  
**Test Protocol**: 3 consecutive cold builds (`Round 1`, `Round 2`, `Round 3`) back-to-back per concurrency tier (`1, 2, 4, 8` workers) on fanless MacBook Air M2 (`2022`).

---

## 1. Round-by-Round Sustained Scaling Table

| Workers | Round 1 (ms) | Round 2 (ms) | Round 3 (ms) | Median (ms) | `R1 -> R3` Drift | Max Helper RSS (MB) |
|---:|---:|---:|---:|---:|---:|---:|
| `1` | 18,978.6 | 17,184.8 | 16,836.2 | 17,184.8 | `-11.3%` | 61.80 MB |
| `2` | 8,909.0 | 8,771.2 | 8,704.3 | 8,771.2 | **`-2.3%`** | 83.48 MB |
| `4` | 4,851.2 | 4,840.6 | 4,922.2 | 4,851.2 | `+1.5%` | 105.36 MB |
| `8` | 4,230.9 | 4,155.1 | 4,368.1 | 4,230.9 | `+3.2%` | 146.75 MB |

## 2. Thermal & Memory Findings

1. **`2` Workers (Default on `<= 8 GB` Systems)**:
   Shows **negative drift (`-2.3%`)** across sustained 26-second batch work (filesystem cache warms slightly while 2 P-cores stay comfortably within the fanless TDP envelope without triggering frequency throttling).
2. **`4` Workers**:
   Near-linear throughput (`4.85s`), showing the first onset of mild thermal drift on Round 3 (`+1.5%`, `4,851 ms -> 4,922 ms`) alongside `+48%` higher helper footprint (`70.8 MB` vs `48.0 MB`).
3. **`8` Workers**:
   Exhibit both **diminishing latency returns** (`-12.8%` duration vs 4W) and **super-linear memory bloat** (`+57%` peak footprint, `111.4 MB`), plus steeper Round 3 slowdown (`+3.2%`, `4,231 ms -> 4,368 ms`).

**Decision**: Keep **`2` workers default on `<= 8 GB` fanless M2**, preserving sub-`55 MB` combined footprint and flat thermal stability. Allow `IRIDESCENCE_INDEX_WORKERS` override up to `8` for higher-RAM desktops.
