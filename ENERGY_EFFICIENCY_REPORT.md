# Energy Efficiency, Idle CPU & Wakeups Report (Phase III)

**Measurement Scope**: Indirect OS indicators (`CPU %`, context switches `CSW`, threads, Mach ports, `footprint` neural/graphics telemetry, disk/compressed memory) and thermal/power telemetry on MacBook Air M2 (`Darwin 27.0.0`)  
**Privilege Constraint**: `powermetrics` requires `root` privileges on macOS (`environment_baseline.json`); per strict Phase III rules, no privilege escalation or sudo prompt was performed. Therefore, **direct board-level watt/mW rails remain unmeasured**, and no arbitrary CPU-to-Watts conversion formula is synthesized.

---

## 1. Idle CPU, Context Switches, and Memory Footprint (30 s Live Probes)

Observed via paired `top -l` & `footprint` probes (`benchmarks/results/phase3/fluidity_energy/`):

| State | Version | `footprint` (Phys / Peak) | `MEM` (`top`) | Threads | Mach Ports | `CSW` Delta (`30s`) | CPU Samples (`top`) |
|---|---|---:|---|---:|---:|---:|---|
| **Home Idle** | Extreme II | `33 MB` | `33M` | `9 -> 3` | `306 -> 293` | `2225 -> 2315` (`+90`, spiked to `0.4%` mid-idle) | Mostly `0.0%` (`0.4%` at 25s) |
| **Home Idle** | **Extreme III (S3)** | **`27 MB / 29 MB`** (**`-18%`**) | **`27M`** | `9 -> 3` | **`232 -> 217`** (**`-26%`**) | `4754 -> 4770` (**`+16 csw/30s`**, `-82%` wakeups) | **`0.0%` across all samples** |
| **Reader Idle (first 30s)** | Extreme II | `83 MB / 102 MB` | `78M` | `13 -> 9+` | `292 -> 286` | initial `PDFPageAnalyzerV2` | `0.0%` + ANE scan burst |
| **Reader Idle (first 30s)** | **Extreme III (S3)** | **`74 MB / 93 MB`** (**`-11%`**) | **`72M`** | `11 -> 9` | **`240 -> 236`** (`228` steady) | initial `PDFPageAnalyzerV2` | `0.0%` + ANE scan burst |

---

## 2. 5-Minute Reader Idle Soak (`endurance/idle_soak_5m.csv`)

Measured on live `Reader` session with PDF open (`300.01 s`, 15 s intervals):
- **`0..45 s`**: Initial `17.33%` -> `15.04%` -> `0.030%` CPU burst + `1.781%` at `61.6 s` while macOS `PDFKit`'s internal `PDFPageAnalyzerV2` (`VNRecognizeDocumentsRequestRevision1`, traced by `sample` in `ocr_idle/idle_sample_5s.txt` using `26 MB` neural memory) completes Live Text page analysis.
- **`76.7 s .. 300.01 s` (Steady State Plateau)**:
  - CPU per 15 s interval: **`0.026%` to `0.041%`** (median **`0.031%`**, **`3.2x` better than the `< 0.1%` target**!).
  - Physical Footprint: **Flat `82.52 MB -> 82.50 MB` (`0.00 MB` drift)**.
  - Threads: **`6`** (down from `15`).
  - File Descriptors: **`12`** (constant).
  - Mach Ports: **`217`** (constant).
- **Post-5-Epoch Stress Idle CPU (`stress_endurance_stage3.log`)**: Reduced from `2.904%` (reproduced Extreme II baseline) to **`0.521%`** (**`-82.1%`**).

---

## 3. Energy-Saving Architectural Changes

1. **Polling Elimination (`WorkspaceIndex.swift`)**:
   - Replaced `usleep(10_000)` busy-wait polling loops checking ephemeral `IridescenceIndexer` process completion with event-driven `Process.terminationHandler` + `DispatchSemaphore` + atomic generation-token cancellation (`OSAllocatedUnfairLock` / `Mutex`), eliminating periodic 100 Hz timer wakeups during external indexing.
2. **Reading Position Save Deduplication (`AppDelegate.swift`)**:
   - Added `lastSavedReadingPositions` cache (`(page, zoomPct)` tuple) so stationary reads or idempotent notifications avoid repeated `UserDefaults` CFPreferences IPC writes.
3. **Helper & Thumbnail Work Avoidance**:
   - Skips offscreen thumbnail generation when inspector tab `0` is collapsed (`PDFPageThumbnailController`) and gates GPU/CPU-intensive prefetch (`thumbnailPrefetchRadius`, `ocrMaxConcurrency`, `batchPauseMs`) on battery, Low Power Mode, and thermal state (`AdaptiveResourcePolicy`).
4. **Adaptive 4-Worker Knee (`heavy_300`)**:
   - Avoiding 8-worker oversubscription on 4P-core Macs cuts helper physical RAM by `-39%` and reduces E-core contention during sustained batches.
