---
name: pdfkit-performance
description: Safe PDFKit & CoreGraphics optimization preserving thread-safety, annotations, text selection, Retina rendering, and memory bounds.
---

# PDFKit & CoreGraphics Performance

## Invariants
1. **Thread Safety**: `PDFDocument` and `PDFPage` are NOT thread-safe across concurrent threads. Never share the UI's `PDFDocument` instance with background workers.
2. **Background Rendering**: For async thumbnails or indexing, open a dedicated `CGPDFDocument` or worker-local `PDFDocument(url:)` per task, or render dirty/unsaved documents safely on `@MainActor`.
3. **Byte-Budgeted Thumbnail Cache**: Compute exact bitmap byte cost (`bytesPerRow * height`) for `NSCache` and clear on memory pressure.
4. **Inactive Tab Eviction**: For clean (non-modified) inactive tabs, release `PDFDocument` under memory pressure while persisting `pageIndex`, `scaleFactor`, `displayMode`, and scroll offset so switching back restores seamlessly.
5. **Never Sacrifice Quality**: Keep `PDFView` as the live reader engine; preserve Retina scale, links, outlines, search, selection, and annotations.
