---
name: swift-performance
description: High-performance Swift 6 optimization patterns including zero-allocation UTF-8 scanning, ContiguousArray, WMO, ARC reduction, and bounded concurrency.
---

# Swift 6 Performance Engineering

## Key Techniques
1. **UTF-8 Direct Access**: Prefer `String.utf8` / `withUTF8` / `utf8Span` over `Character`-level `String` indexing or `Array(str.utf8)` copies.
2. **Eliminate Repeated Work**: Cache `fileName`, canonicalized paths, and sorted keys on insertion instead of recomputing per query inside `search()`.
3. **Buffer & Capacity Sizing**: Pre-compute total byte counts and allocate `Data(capacity:)` or `ContiguousArray` once.
4. **Avoid Objective-C Bridging Overhead**: Avoid repeated `NSString` / `URL` / `FileManager.attributesOfItem` conversions in hot loops; use POSIX `stat` / `String` slicing where equivalent.
5. **Unsafe Discipline**: Use `withUnsafeBytes` / `UnsafeBufferPointer` only when bounds are explicitly verified and benchmarked faster than safe Swift.
6. **Whole Module Optimization**: Compile Release builds with `-O -whole-module-optimization` (never global `-Ounchecked`).
