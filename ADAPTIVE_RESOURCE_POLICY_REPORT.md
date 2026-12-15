# Adaptive Resource Policy & Hardware Capability Report (Phase III)

**Components**: `Sources/IridescenceCore/HardwareCapabilities.swift`, `Sources/IridescenceCore/AdaptiveResourcePolicy.swift`  
**Unit Verification**: `Tests/IridescenceTests/Phase3AdaptiveTests.swift` (`5/5` passed in `63/63` `swift test` run)

---

## 1. Architecture Overview

Phase II relied on coarse 8 GB hardware checks (`physicalMemory <= 9_000_000_000 ? 3 : 8` for resident documents and fixed worker counts). Phase III introduces a two-layer separation between immutable platform facts and volatile OS runtime state:

1. **`HardwareCapabilities`** (`@unchecked Sendable`, `Mutex`-synchronized cache):
   - **`StaticHardwareProfile` (cached once at startup)**: `physicalMemoryBytes`, `physicalMemoryGB`, `totalCores`, `performanceCores`, `efficiencyCores`, `cacheLineBytes`, `vmPageBytes`, `l1DataCacheBytes`, `l2CacheBytes`, `cpuBrand`, `ARM64FeatureSet` (`neon`, `fp16`, `dotprod`, `lse`, `bf16`, `i8mm`, `sme`), `MTLCreateSystemDefaultDevice()` (`gpuName`, `gpuHasUnifiedMemory`, `gpuRecommendedMaxWorkingSetBytes`), and `osVersionString`.
   - **`DynamicSystemConditions` (event-driven + throttled refresh)**: `ProcessInfo.thermalState`, `MemoryPressureLevel` (`.normal`, `.warning`, `.critical` via `DispatchSourceMemoryPressure`), `ProcessInfo.isLowPowerModeEnabled`, and `PowerSource` (`.ac`, `.battery`, `.unknown` via `IOKit.ps` `IOPSCopyPowerSourcesInfo`). Subscribers receive callbacks without polling timers.

2. **`AdaptiveResourcePolicy`**:
   - Pure deterministic computation `AdaptiveResourcePolicy.compute(staticProfile:dynamic:) -> ResourceBudgets` and `indexingWorkerCount(...)`.

---

## 2. Dynamic Scaling Policies

### 2.1 Normal Condition Scaling Across Unified Memory Capacities

Under `.normal` memory pressure, `.nominal` thermal state, AC power, and Low Power Mode disabled:

| RAM Tier | `maxResidentCleanDocuments` | `thumbnailCacheByteLimit` | `thumbnailCacheCountLimit` | `ocrMaxConcurrency` | Helper Min Items / Bytes |
|---:|---:|---:|---:|---:|---|
| **8 GB** | `3` | `24 MB` | `120` | `1` | `12` / `6 MiB` |
| **16 GB** | `5` | `48 MB` | `240` | `2` (on >=4P cores) | `12` / `6 MiB` |
| **24 GB** | `8` | `72 MB` | `360` | `2` | `12` / `6 MiB` |
| **32 GB** | `10` | `96 MB` | `480` | `2` | `12` / `6 MiB` |
| **64 GB+** | `21` (capped `24` at 72+ GB) | `192 MB` | `960` | `2` | `12` / `6 MiB` |

Formulae verified in `AdaptiveResourcePolicy.swift`:
- `baseDocs = min(24, max(3, ramGB / 3))`
- `baseThumbMB = min(192, max(16, ramGB * 3))`
- `baseThumbCount = min(960, max(96, ramGB * 15))`

### 2.2 Dynamic Degradation Under Pressure, Battery, and Heat

| Condition | Document Budget | Thumbnail Cache | Prefetch Radius | Indexing Workers & Batch Pause | OCR & Scratch Buffer |
|---|---|---|---|---|---|
| **Memory Pressure `.warning`** | `max(1, baseDocs / 2)` | `50%` (min `8 MB`, `48` items) | `0` | Workers halved (`max(1, base/2)`); helper threshold lowered to `4` / `2 MiB` | Concurrency `1`, `keepOCRScratchBuffer = false` |
| **Memory Pressure `.critical`** | `1` (active protected) | `4 MB` / `24` items | `0` | Workers `1` | Concurrency `1`, scratch released |
| **Thermal `.fair`** | Normal | Normal | `1` | `max(2, base - 1)` workers; `batchPauseMs = 0` | Normal |
| **Thermal `.serious`** | Normal | Normal | `0` | Workers halved; **`batchPauseMs = 5 ms`** | Concurrency `1` |
| **Thermal `.critical`** | Normal | Normal | `0` | Workers `1`; **`batchPauseMs = 15 ms`** | Concurrency `1` |
| **Low Power Mode / Battery** | Normal | Normal | `1` (if nominal thermal) | LPM halves workers | LPM: OCR concurrency `1`, scratch released |

### 2.3 Worker Count Formula (`indexingWorkerCount`)
- Workloads with `< 3` files use `1` worker regardless of hardware.
- External helper (`IridescenceIndexer`) or `< 4 MiB` payloads cap at `min(8, max(2, performanceCores))` (resolving to `4` workers on a 4P-core M2 — matching the empirically optimal knee discovered in Stage 2 `helper_cost_sweep.json`, rather than 8 workers which nearly doubled RAM).
- In-process medium loads cap at `2` on `<= 8 GB` Macs and `min(6, max(2, performanceCores))` on `> 8 GB` Macs.

---

## 3. Empirical Validation
- `Phase3AdaptiveTests.testHardwareCapabilitiesStaticProfileSanity` verified `M2` static profile reporting `8` total cores (`4P + 4E`), `8 GB` RAM, `AdvSIMD = true`, `osVersionString` populated.
- `Phase3AdaptiveTests.testAdaptiveResourcePolicyScalesAcrossMemoryAndConditions` verified scaling monotonic ordering between 8 GB and 64 GB profiles and proper throttling under `.warning`, `.critical`, `.serious`, and Low Power Mode.
- Thermal comparison (`fluidity_energy/thermal_scaling.log`) on `heavy_300` (3 rounds) showed adaptive `4`-worker helper cuts helper physical footprint by **39%** (`60.56–65.28 MB` vs `98.64–108.92 MB` fixed 8w) with `thermalState=0`.
