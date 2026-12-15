---
name: iosurface-lifecycle
description: Track and minimize IOSurface, CoreAnimation layer, and GPU backing store retention in PDF readers.
---
# IOSurface Lifecycle
1. Inspect `IOKit` / `IOSurface` VM regions via `vmmap --summary` and `footprint` across multi-epoch navigation.
2. Avoid double-configuring `autoScales`/`scaleFactor` or redundant `go(to:)` calls that churn backing IOSurfaces.
3. Verify any tile purge mechanism does not degrade visible rendering or cause flicker.
