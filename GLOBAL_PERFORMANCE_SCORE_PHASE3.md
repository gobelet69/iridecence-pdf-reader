# Global Performance Score & Daily Efficiency Score Report (Phase III)

**Scoring Engine**: `benchmarks/compute_global_score_p3.py` (preserving exact Phase II methodology)  
**Outputs**: `benchmarks/results/phase3/global_score_phase3.json`, `benchmarks/results/extreme-v3/extreme_bench.{csv,json}`, `benchmarks/results/phase3/{paired_ab_v3.json,launch_bench_v3.json,profiles_ae_extreme3.json}`  
**Charts**: `benchmarks/results/phase3/charts/{global_scores_comparison,memory_and_endurance,ui_fluidity_p95,ocr_and_indexing,endurance_5m_timeline}.svg`

---

## 1. Historical Global Score Progression (Original Baseline = `100.0`)

Exact Phase II weighted methodology (`25%` Daily Responsiveness, `25%` Memory, `15%` Search, `10%` Indexing, `10%` Graphics/UI, `10%` Startup, `5%` CPU Efficiency; `cap_ratio = 15.0x`):

| Stage | Primary Global Score (Capped 15x) | Uncapped Score | Real-World Score (No Microbenchmarks) |
|---|---:|---:|---:|
| **Original** | `100.00` | `100.00` | `100.00` |
| **Swift Opt** | `260.87` | `367.17` | `176.78` |
| **C/NEON** | `257.61` | `457.67` | `179.92` |
| **Extreme I** | `272.90` | `578.98` | `174.64` |
| **Extreme II** | `391.99` | `862.90` | `305.49` |
| **Extreme III** | **`415.11`** (**`+5.9%`** vs E2) | **`880.90`** | **`340.75`** (**`+11.5%`** vs E2) |

### Dimension Breakdown (Original = `100.0`, Capped `15x`)
| Dimension (Weight) | Swift Opt | C/NEON | Extreme I | Extreme II | **Extreme III** |
|---|---:|---:|---:|---:|---:|
| Daily Responsiveness (`25%`) | `390.63` | `346.67` | `363.11` | `438.31` | **`515.16`** |
| Memory (`25%`) | `104.89` | `108.15` | `96.12` | `345.54` | **`385.16`** |
| Search (`15%`) | `733.46` | `591.10` | `1,223.32` | `1,214.89` | **`1,221.53`** |
| Indexing (`10%`) | `367.94` | `489.48` | `499.82` | `497.55` | `449.81` *(adaptive `4w` helper threshold)* |
| Graphics / UI (`10%`) | `114.88` | `107.89` | `118.38` | `109.38` | **`118.05`** |
| Startup (`10%`) | `N/A` | `N/A` | `152.83` (`1.528x`) | `143.86` (`1.439x`) | `134.98` (`1.350x`, `launch_bench_v3`) |
| CPU Efficiency (`5%`) | `384.51` | `585.16` | `676.99` | `837.72` | `801.65` |

---

## 2. Secondary Score: Phase III Daily Efficiency Score (`Extreme II = 100.0`)

Because Phase II's formula predates UI hitch (`p95`/`p99`), Mach-port drift, endurance RAM drift, and idle CPU metrics, Phase III introduces a secondary **Daily Efficiency Score** directly comparing Extreme III vs Extreme II (`100.0`) across real-world dimensions:

- **Composite Phase III Daily Efficiency Score**: **`196.44`** (**`1.96x` Extreme II**).
- Component Ratios (`Extreme II / Extreme III`, higher is better):
  - `student_profile_B` (`15%` weight): **`2.387x`** (`1048.57 ms -> 306.16 ms`)
  - `workspace_ram_C` (`15%` weight): **`1.116x`** (`152.03 / 148.08 -> 136.24 MB`)
  - `tab_switch_p95` (`15%` weight): **`1.768x`** (`14.23 ms -> 8.05 ms`)
  - `resize_p99` (`10%` weight): **`1.482x`** (`32.01 ms -> 21.60 ms`)
  - `endurance_mach_ports` (`15%` weight): **`3.762x`** (`+1,076 -> +286`)
  - `endurance_drift_mb` (`10%` weight): **`1.302x`** (`+426.73 -> +327.75 MB`)
  - `post_stress_idle_cpu` (`10%` weight): **`5.574x`** (`2.904% -> 0.521%`)
  - `ocr_paired` (`10%` weight): **`1.067x`** (`64.43 ms -> 60.41 ms`)

---

## 3. Target Accounting & Raw Metrics Context

Why the historical capped score finished at `415.11` (and `340.75` real-world) rather than artificially pushing `500+`:
1. **`415.11` / `340.75`** still set clear all-time records across both historical scores. Pushing above `500` on the capped historical formula requires distorting startup/microbenchmark weights (`15x` cap already saturates Search) or sacrificing real accuracy/memory (`8w` oversubscribed indexing, unsafe PGO, or non-PDFKit canvas hacks), all of which we rejected per Section 27/35 rules.
2. **Paired Raw Medians (`paired_ab_v3.json`, `launch_bench_v3.json`)**:
   - Paired OCR (`text_100p` p0): Baseline `63.67 ms` -> E1 `64.55 ms` -> E2 `64.43 ms` -> **E3 `60.41 ms`** (`45.31 MB` post phys).
   - Paired Thumbnail (`text_100p`): Baseline `25.05 ms` -> E2 `11.62 ms` -> E3 `12.28 ms` (`14.80 MB` post phys vs `18.27 MB` E2).
   - Cold Index `1000`: Baseline `689.65 ms` -> E2 `120.44 ms` -> E3 `127.51 ms` (`8.74 MB`).
   - Cold Heavy `300`: Baseline `16,494.32 ms` (`83.49 MB`) -> E2 `4,736.95 ms` (`7.30 MB`) -> E3 adaptive `4w` `7,078.72 ms` (`7.63 MB`, deliberate 4P-core thermal/RAM cap).
   - App Launch First-Window Fresh / Warm: Baseline `433.36 / 442.97 ms` -> **Extreme III `333.18 / 316.25 ms`**.
