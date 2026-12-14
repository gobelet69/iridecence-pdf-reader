---
name: swift-memory-management
description: Managing ARC overhead, CoW mutations, autorelease pools, cache byte budgets, weak captures, and inactive tab eviction in Swift/AppKit.
---

# Swift & AppKit Memory Management

## Practices
1. **Autorelease Pools**: Wrap loops creating Objective-C / CoreGraphics / PDFKit / Vision objects (`PDFPage`, `CGImage`, `CIImage`, `VNImageRequestHandler`) in `autoreleasepool { ... }` on background tasks.
2. **Byte-Budgeted Caches**: Always configure `NSCache.totalCostLimit` in real bytes (`width * height * 4`), not just `countLimit`.
3. **Memory Pressure Handling**: Register `DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])` to purge thumbnails, OCR scratch buffers, and clean inactive `PDFDocument` tabs (preserving page/zoom/scroll state; never evicting dirty documents).
4. **Avoid Retain Cycles & CoW Traps**: Audit `NotificationCenter` blocks, timers, and async `Task` captures for `[weak self]`. Avoid mutating shared dictionaries/arrays across threads or triggers that force Copy-on-Write copies.
