---
name: pdfkit-rendering-analysis
description: Empirical lifecycle, tile retention, navigation, and memory profiling of macOS PDFKit internals.
---
# PDFKit Rendering Analysis
1. Isolate `PDFView` navigation (`go(to:)`, `PDFDestination`, scroll), zoom, tab switch, and close operations under `footprint`/`vmmap`/`leaks`.
2. Distinguish retain cycles, bounded framework tile caches, and unbounded `PDFPageLayerTile` growth.
3. Preserve all PDFKit capabilities: text selection, search highlights, annotations, links, forms, and VoiceOver accessibility.
