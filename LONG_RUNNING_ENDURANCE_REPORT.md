# Long-Running Endurance Report (Phase III)

**Harness**: `benchmarks/phase3_endurance_harness.swift` (supports `--scenario reading|student|stress|idle --duration <seconds>` for `300s`, `900s`, `1800s`, `3600s`, `14400s`, `28800s` with automatic `2048 MB` safety-abort guard) + `benchmarks/stress_endurance.swift` (5-epoch Phase II comparison baseline)  
**Data Sources**: `benchmarks/results/phase3/endurance/*`, `benchmarks/results/phase3/stage3_eval/stress_endurance_stage3.log` | **Chart**: `benchmarks/results/phase3/charts/endurance_5m_timeline.svg`

---

## 1. Reproducible 5-Epoch Stress Comparison (Baseline vs Stage 3)

| Metric (`stress_endurance.swift`) | Extreme II Reproduced | Extreme III / Stage 3 | Delta |
|---|---:|---:|---:|
| Epoch 0 -> Epoch 1 -> Epoch 5 Phys | `55.33 -> 262.38 -> 689.11 MB` | **`51.33 -> 241.83 -> 569.58 MB`** | `-17.3%` E5 Phys |
| **`E1 -> E5` Drift** | `+426.73 MB` | **`+327.75 MB`** | **`-23.2%`** |
| **Peak Physical Footprint** | `714.83 MB` | **`586.70 MB`** | **`-17.9%`** |
| **Mach Ports Delta** | `+1,076` (`261 -> 1,337`) | **`+286`** (`271 -> 557`) | **`-73.4%`** |
| **Total CPU Time** | `22.47 s` | **`15.12 s`** | **`-32.7%`** |
| **Post-E5 Idle CPU** | `2.904%` | **`0.521%`** | **`-82.1%`** |

---

## 2. Timed 5-Minute Endurance Campaigns (`endurance/*.csv`)

| Scenario | Executed Duration | Operations | Start -> End Phys (Peak) | Ports (Start -> End) | Threads | Verdict / Classification |
|---|---:|---:|---|---|---:|---|
| **`idle_soak_5m.csv`** | **`300.01 s`** (5m) | Passive Reader (`0` UI events) | **`90.63 -> 82.50 MB`** (Peak `115.78 MB`) | `214 -> 217` (`+3`) | `15 ->` **`6`** | **Strict Plateau** (`82.52–82.50 MB` for `238 s`); median steady-state CPU `0.031%` |
| **`student_realistic_5m.csv`** | **`300.06 s`** (5m) | `90` realistic paced ops (5s page turn, 15s switch, 30s search, 90s OCR) | `158.28 (15s) ->` **`1,645.06 MB`** (Peak `1,663.92 MB`) | `229 -> 452` | `10 -> 13` | Completed (`aborted=false`, `6.300%` mean CPU); linear `PDFKit` tile growth |
| **`reading_5m.csv`** | **`300.02 s`** (5m) | `9,778` page jumps + `1,955` zooms + `977` `findString` | `362.61 ->` **`1,255.33 MB`** (Peak `1,339.35 MB`) | `235 -> 265` (`+30`) | `15 -> 10` | Completed; Mach ports & FDs flat (`+30` / `+3`), `IOSurface` tiles accumulate monotonically |
| **`student_5m.csv`** (unpaced blast) | `52.81 s` | `201` unpaced ops | `67.41 ->` **`2,447.60 MB`** | `226 -> 738` | `15 -> 143` | **Safety-aborted at `2048 MB` guard** (`student_vmmap_35s.txt` capture point) |
| **`stress_2m.csv`** (unpaced blast) | `15.10 s` | `87` unpaced heavy opens/switches | `25.36 ->` **`2,277.24 MB`** | `176 -> 1,838` | `9 -> 161` | **Safety-aborted at `2048 MB` guard** |

---

## 3. Plateau vs. Continuous Growth Diagnosis
1. **True App Resources Plateaued**: During `idle_soak_5m.csv` (`76..300s`), RAM held at `82.50–82.52 MB` (`0.00 MB` drift), FDs stayed at `12`, Mach ports at `217`, and threads dropped to `6`. Even under `9,778` jumps + `1,955` zooms (`reading_5m.csv`), app threads dropped `15 -> 10`, FDs were `9 -> 12`, and Mach ports grew only `+30`.
2. **System `PDFKit` Tile Retention Drives Continuous Growth**: `student_vmmap_35s.txt` proved **`1.2 GB`** (`306` regions) of the `1.4 GB` physical footprint was **`IOSurface` (`NONVOL`)** inside macOS `27.0` `PDFKit`, compared to just `7.2 MB` resident `Malloc Small` heap.

---

## 4. Multi-Hour Run Status & Reproducible CLI Commands
Wall-clock duration constraints (`15m`, `30m`, `1h`, `4h`, `8h`) prevented running multi-hour wall-clock soaks within an interactive development session. The compiled endurance harness supports all durations directly with its built-in `2048 MB` OOM protection:

```bash
# Example: 1-hour idle soak and 30-minute student session
swiftc -O -parse-as-library benchmarks/phase3_endurance_harness.swift ... -o /tmp/endurance_bin
/tmp/endurance_bin --scenario idle --duration 3600 --out benchmarks/results/phase3/endurance/idle_soak_1h.csv
/tmp/endurance_bin --scenario student --duration 1800 --paced --out benchmarks/results/phase3/endurance/student_30m.csv
```
