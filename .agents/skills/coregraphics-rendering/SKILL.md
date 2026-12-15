---
name: coregraphics-rendering
description: Evaluate targeted CGPDFDocument and CGContext rendering for thumbnails, OCR, and hybrid tile pipelines.
---
# CoreGraphics Rendering
1. Use isolated per-worker `CGPDFDocument` instances for thread-safe off-main-thread rendering.
2. Reuse aligned scratch buffers and `CGColorSpace` to eliminate per-page heap churn and `CGContext.makeImage()` copies.
3. Verify exact cropBox/mediaBox/rotation fidelity and never drop PDFKit interactive features on the main reader canvas.
