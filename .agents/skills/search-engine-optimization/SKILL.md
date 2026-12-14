---
name: search-engine-optimization
description: Sub-millisecond full-text & command-palette search preserving exact case/diacritic-insensitive Unicode semantics.
---

# Search Engine Optimization

## Architecture Rules
1. **Exact Semantics Preservation**: Reference behavior is Foundation `String.range(of: query, options: [.caseInsensitive, .diacriticInsensitive])`. Never drop diacritic folding, case folding, substring matching, ordering, page numbers, scope filtering, or cancellation.
2. **Two-Stage Filter + Verify**:
   - Stage 1 (Fast Reject): Per-page 64-bit Bloom/trigram bitmask + SIMD/ASCII fast-path (when page and query are pure ASCII, case-insensitive ASCII search is mathematically equivalent to `[.caseInsensitive, .diacriticInsensitive]`).
   - Stage 2 (Exact Verify): Run Foundation `range(of:options:)` only on candidate pages for non-ASCII/diacritic queries.
3. **Precompute Static Metadata**: Cache sorted document order, `fileName`, normalized logical/canonical paths, and `isASCII` flags at index/load time.
4. **Top-K Scoring**: For Command Palette over 1k–10k files, use pre-folded lowercase UTF-8 strings and bounded top-K selection instead of full array sorts.
