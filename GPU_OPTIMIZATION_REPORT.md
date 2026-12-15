# GPU, Metal & Graphics Compositing Report (Phase III)

**Test GPU**: `Apple M2` (Unified Memory checked via `MTLCreateSystemDefaultDevice()`, `hasUnifiedMemory = true`)  
**Sources**: `benchmarks/results/phase3/renderer_eval/{arch_B,arch_C}.json`, `benchmarks/results/phase3/stage3_eval/leak_bisect_stage3.txt`, `Sources/IridescenceCore/PDFPageThumbnailController.swift`, `Sources/IridescenceCore/TabBarView` (`TabManager.swift`)

---

## 1. Metal Pipeline Evaluation (`Arch C` — Rejected)

We prototyped replacing offscreen/tile bitmap compositing with direct `Metal` `MTLTexture` (`MTLStorageMode.shared`, `BGRA8Unorm`) uploads in `phase3_renderer_eval.swift`:

| Metric (50 full pages @ 2x) | CoreGraphics (`Arch B`) | Metal `MTLTexture` (`Arch C`) | Verdict |
|---|---:|---:|---|
| Render + Upload `p50` | **`0.70 ms`** | `1.56 ms` (**`2.23x` slower**) | Metal slower |
| Render + Upload `p95` | **`1.11 ms`** | `2.35 ms` (**`2.12x` slower**) | Metal slower |
| CPU Delta | **`0.042 s`** | `0.067 s` (`+59.5%`) | Metal heavier |
| Physical Memory Delta | **`+9.27 MB`** | `+26.11 MB` (`+2.8x`) | Metal heavier |
| Mach Ports Delta | **`+9`** | `+24` (`+2.7x`) | Metal heavier |

**Conclusion**: PDF rendering is CPU-bound CoreGraphics vector/glyph rasterization; once rasterized in memory, handing off a `CGImage`/`NSImage` directly to WindowServer / AppKit avoids intermediate `MTLDevice` command-queue / `MTLTexture` allocations (`IOAccelerator` + `IOSurface` ports) and saves CPU, RAM, and Mach ports. **Metal was cleanly rejected for static PDF page compositing.**

---

## 2. Where Real Graphics / Compositing Optimizations Succeeded

Instead of adding a redundant GPU upload layer, Phase III targeted the actual CoreAnimation, SymbolKit, and graphics memory bottlenecks discovered by `vmmap`/`heap`:

1. **`TabBarView` Layer & SF Symbol Reuse (`TabManager.swift`)**:
   - Profiling (`pdfkit_investigation/`) showed AppKit's `TabBarView.rebuild(from:)` tore down and reconstructed pill views + SF Symbol vector glyphs on every tab switch, accumulating `6,139 NSSymbolImageRep` / `CUINamedVectorGlyph` objects, `50,110 CUIRenditionKey` cache keys, `1,552` CoreAnimation regions, and `+686` Mach ports (`+114.97 MB`) in `open_switch_close`.
   - Reusing `TabPillContainerView`s in-place from `pillPool` and caching template `NSImage` symbols reduced `open_switch_close` to `+26.63 MB` / `+81` Mach ports (`-76.8%` RAM, **`-88.2%` Mach ports**) and tab-switch `p50` latency from `9.36 ms ->` **`3.43 ms`** (**`-63.4%`**), eliminating `95%` of ProMotion 120 Hz hitches (`60/60 -> 3/60`).

2. **Offscreen CoreGraphics Thumbnail Scratch Buffer (`PDFPageThumbnailController.swift`)**:
   - Uses a single reusable 64-byte-aligned CoreGraphics bitmap scratch buffer per worker (`Arch B` offscreen reuse: `120` thumbnails in **`6.65 ms`**, `+0.23 MB` delta vs `9.24 ms`, `+0.36 MB` unpooled).
   - Skips redundant thumbnail `reload` passes while the thumbnail pane is hidden (`reloadIfNeeded()` on switch) and cancels off-screen tasks (`Arch D`: `-25.6%` CPU in scroll cancellation benchmark).

3. **Non-Volatile `IOSurface` Findings (`PDFKit`)**:
   - In continuous reading/student stress runs (`student_vmmap_35s.txt`), macOS `PDFView` retains `1.2 GB` (`306` regions) of `NONVOL` `IOSurface` page tiles plus `17.0 MB` `IOAccelerator (graphics)` allocations. Because these surfaces live inside Apple's `PDFPageLayerTile` backing store without public purge knobs, Iridescence's best graphics defense is protecting the active `PDFView` from redundant zoom/re-layout invalidations (`autoScales` & deduped frame geometry) and evicting inactive clean `PDFDocument` instances promptly under `AdaptiveResourcePolicy`.
