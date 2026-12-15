---
name: macos-frame-pacing
description: Measure real UI fluidity, hitches, main-thread stalls, and p50/p95/p99 frame pacing on 60Hz and ProMotion displays.
---
# macOS Frame Pacing
1. Instrument scroll, zoom, tab switch, search display, command palette, and window resize with `OSSignposter` and `xctrace`.
2. Report median, p95, p99 latencies and hitch counts rather than averages alone.
3. Keep main-thread work under frame budget without forcing unnecessary 120 Hz redraws at rest.
