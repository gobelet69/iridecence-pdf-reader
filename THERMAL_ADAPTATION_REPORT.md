# Thermal Adaptation Policy Report (Phase III)

**Target Device Profile**: Fanless Apple Silicon (`MacBook Air M2`, 4P + 4E, 8 GB) & sustained pro-tier Macs  
**Components**: `HardwareCapabilities.swift`, `AdaptiveResourcePolicy.swift`, `IridescenceIndexer.swift`, `benchmarks/phase3_energy_thermal.sh`  
**Verification Log**: `benchmarks/results/phase3/fluidity_energy/thermal_scaling.log`

---

## 1. Design Goals
On a passively cooled laptop such as the MacBook Air M2, short microbenchmarks stay in `.nominal` thermal headroom, whereas multi-minute workspace indexing or OCR queues trigger SoC heat accumulation and macOS thermal throttling. At the same time, **explicit interactive user requests** (opening a PDF, navigating pages, searching, zooming) **must never be artificially slowed down** by speculative background throttling.

---

## 2. Adaptive Policy Controls

### 2.1 Dynamic Inputs (`HardwareCapabilities`)
Monitored via `NotificationCenter` (`ProcessInfo.thermalStateDidChangeNotification`, `NSProcessInfoPowerStateDidChange`), `IOPSNotificationCreateRunLoopSource`, and `DispatchSourceMemoryPressure` with throttled caching to eliminate repeated syscalls:
- `ProcessInfo.thermalState` (`.nominal`, `.fair`, `.serious`, `.critical`)
- `MemoryPressureLevel` (`.normal`, `.warning`, `.critical`)
- `ProcessInfo.isLowPowerModeEnabled`
- `PowerSource` (`.ac`, `.battery`, `.unknown`)

### 2.2 Differential Treatment: Background vs. Interactive Work

| Signal | Worker Cap (`indexingWorkerCount`) | Helper `batchPauseMs` | Thumbnail Prefetch (`thumbnailPrefetchRadius`) | OCR Concurrency / Scratch | Interactive Actions (Open, Scroll, Search) |
|---|---|---|---|---|---|
| **`.nominal` + AC** | Helper `min(8, perfCores)` (`4` on M2); In-proc `2` (`<=8GB`) / `min(6, perfCores)` | `0 ms` | `2` adjacent pages | `1` (`<16GB`) / `2` (`>=16GB`); keep scratch | **Full QoS, unthrottled** |
| **`.fair`** | `max(2, base - 1)` | `0 ms` | `1` page | Normal | **Full QoS, unthrottled** |
| **`.serious` or LPM** | `max(1, base / 2)` (`2` on 4w M2) | `5 ms` (on `.serious`) | **`0` (no speculative prefetch)** | `1`; LPM drops OCR scratch buffer | **Full QoS, unthrottled** |
| **`.critical`** | **`1` worker** | **`15 ms`** | **`0`** | `1`; drops scratch buffer | **Full QoS, unthrottled** |

When helper `IridescenceIndexer` launches from CLI flags, `WorkspaceIndex` passes `--workers <N> --batch-pause-ms <P>` dynamically computed by `AdaptiveResourcePolicy`.

---

## 3. Sustained Indexing Benchmark (`thermal_scaling.log`)

Measured 3 consecutive rounds of `heavy_300` (`300` dense PDFs) in battery mode (`76%`, discharging, `pmset -g therm`: no thermal warning):

| Mode | R1 (ms) | R2 (ms) | R3 (ms) | R1 -> R3 Drift | Helper Phys Footprint (R1–R3) | Helper Peak / Max RSS | `thermalState` |
|---|---:|---:|---:|---:|---|---:|---:|
| **`fixed8` (8 workers fixed)** | `4,519.8` | `4,110.6` | `4,155.3` | `-8.1%` (warm filesystem cache) | `98.64 – 108.92 MB` | `108.94 MB` / `144.38 MB` | `0` |
| **`adaptive` (4 workers on 4P M2)** | `4,798.3` | `4,918.0` | `4,861.5` | **`+1.3%`** | **`60.56 – 65.28 MB`** (**`-39%`**) | **`65.28 MB`** / `105.53 MB` | `0` |

**Findings**:
- On a 4P-core Mac, capping helper workers at **`4`** holds throughput within `~12–16%` of oversubscribed 8-worker execution while cutting helper physical memory footprint by **`39%`** and avoiding efficiency-core contention (`+1.3%` flat sustained drift).
- Limitation: On host tests, macOS stayed at `thermalState = 0` (`nominal`); `.serious` / `.critical` code paths and `batchPauseMs` clamping were unit-verified deterministically via `Phase3AdaptiveTests` mock `StaticHardwareProfile` / `DynamicSystemConditions` injection rather than by artificially inducing hardware overheating.
