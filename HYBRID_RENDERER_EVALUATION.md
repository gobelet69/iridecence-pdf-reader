# Hybrid PDF Renderer Evaluation (Architectures A–E)

**Harness**: `benchmarks/phase3_renderer_eval.swift`  
**Results**: `benchmarks/results/phase3/renderer_eval/{arch_A,arch_B,arch_C,arch_D,helper_cost_sweep}.json`

---

## 1. Objective
Evaluate five candidate rendering/processing architectures against real latency (`p50`/`p95`/`p99`), CPU time, physical memory, Mach-port growth, and **strict 100% functional parity** with existing Iridescence features.

---

## 2. Quantitative Benchmark Results (Apple M2, 8 GB)

| Architecture | Scope Tested | Latency | CPU Delta | Memory / Peak | Mach Ports Delta | Decision |
|---|---|---|---|---|---:|---|
| **Arch A — PDFKit Optimized** | `250` rapid page jumps on `PDFView` | `p50=1.45 ms`, `p95=2.74 ms`, `p99=4.42 ms` | `0.899 s` | `9.14 -> 555.88 MB` (peak `1,127.33 MB`) | `+31` | **Adopted (Main Reader)** |
| **Arch B — CoreGraphics (`CGPDFDocument`)** | `50` full pages @ 2x (`1240x1754`); `120` thumbnails | Full page: `p50=0.70 ms`, `p95=1.11 ms`; Thumbs fresh `9.24 ms` vs reuse **`6.65 ms`** (`-28%`) | Full page: **`0.042 s`** | Full page: **`+9.27 MB`**; Thumbs reuse **`+0.23 MB`** | Full: **`+9`** | **Adopted Offscreen Only** (Thumbs & OCR); **Rejected for Main Canvas** |
| **Arch C — Metal (`MTLTexture` `storageModeShared`)** | `50` full-page CPU->GPU `replaceRegion` uploads | `p50=1.56 ms`, `p95=2.35 ms` | `0.067 s` | `6.61 -> 32.72 MB` (peak `32.72 MB`, `+26.11 MB`) | `+24` | **Rejected** |
| **Arch D — Virtualized Prefetch & Cancellation** | Visible window scroll simulation (`119` queue ops) | Uncancelled `140.85 ms` vs Cancelled `142.98 ms` | `0.234 s ->` **`0.174 s`** (**`-25.6%`**) | Skipped `32 / 119` redundant renders (`-26.9%`) | N/A | **Adopted (Thumbnails & Helper Indexing)** |
| **Arch E — Ephemeral Helper Isolation** | Workspaces `5`, `15`, `40`, `300` docs | Helper spawn adds `~230 ms` (`tiny_5`: `176.6 vs 406.5 ms`; `heavy_300`: `9,336 vs` **`5,594 ms`**) | GUI CPU on `heavy_300`: `18.158 s ->` **`0.046 s`** | GUI phys delta on `heavy_300`: `-21.53` (`44.8 MB`) -> **`-31.03` (`13.8 MB`)** | Helper exits clean | **Adopted Adaptively** (Threshold- & Pressure-Gated) |

---

## 3. Strict Feature-Parity Matrix

| Requirement | Arch A (`PDFView`) | Arch B (`CGPDFDocument`) | Arch C (`Metal` Blit) | Arch A + B(Offscreen) + D + E (Extreme III) |
|---|---|---|---|---|
| Exact Vector/Font/Transparency Fidelity | Pass | Pass | Pass | **Pass** |
| Native `PDFSelection` & Copy/Search Highlights | Pass | **Fail** (requires custom CGPDFPage text scanner) | **Fail** | **Pass** |
| Annotations (Highlight, Underline, Strikeout, Save) | Pass | **Fail** | **Fail** | **Pass** |
| Interactive AcroForms | Pass | **Fail** | **Fail** | **Pass** |
| Internal / External Links & Outline Jumps | Pass | Partial | **Fail** | **Pass** |
| Page Rotation & Display Modes & Live Text | Pass | **Fail** | **Fail** | **Pass** |
| VoiceOver / `NSAccessibility` Document Tree | Pass | **Fail** | **Fail** | **Pass** |
| Protected / Encrypted PDFs (`PDFDocument.unlock`) | Pass | Partial | Manual | **Pass** |

---

## 4. Arch E Threshold & Worker Calibration (`helper_cost_sweep.json`)

- **Spawn Overhead Break-Even**: Spawning `IridescenceIndexer` costs `~230 ms`:
  - `tiny_5` (`5` docs): In-proc `176.64 ms` vs Helper `406.50 ms` (in-proc `2.3x` faster).
  - `small_15` (`15` docs): In-proc `353.25 ms` vs Helper `412.01 ms`.
  - `med_40` (`40` docs): In-proc `808.17 ms` vs Helper `862.55 ms` (virtually identical latency; GUI CPU `2.827s -> 0.007s`).
  - `heavy_300` (`300` docs): In-proc `9,336.19 ms` vs Helper `5,594.48 ms` (**helper `1.67x` faster** + GUI CPU drops `99.7%`).
  - Accordingly, `AdaptiveResourcePolicy` sets `helperMinItemCount = 12` / `6 MiB` normally, dropping to `4` / `2 MiB` under memory pressure to protect main-app footprint.
- **Worker Count Sweep (`heavy_300`)**:
  - `1w`: `18,638.6 ms` | `2w`: `9,015.7 ms` | `3w`: `7,246.9 ms` | **`4w`: `5,041.0 ms` (`~62.4 MB` helper)** | `6w`: `4,502.5 ms` | `8w`: `4,234.3 ms` (`~112.2 MB` helper).
  - On 4P-core Macs, **`4` workers** is the optimal knee; `8` workers was rejected as default due to `+80%` helper RAM for minor speedup.
