---
name: swift-c-interop
description: Safe, low-overhead Swift-to-C/Assembly FFI design using batching, opaque handles, C headers, and clean SPM + Xcode module wiring.
---

# Swift ↔ C Interop

## Rules
1. **Coarse-Grained Batch FFI**: Never cross the Swift↔C boundary per page or per string inside a hot loop. Pass a single query/batch into C and return compact hit structs or slice indices.
2. **Module Layout**: Place C/ASM sources in `Sources/IridescenceNativeCore/` with public headers in `Sources/IridescenceNativeCore/include/`. Wire into `Package.swift`, `Iridescence.xcodeproj`, and benchmark build scripts.
3. **Nullability & Bounds Annotations**: Use explicit `const` pointers, `size_t` byte lengths, and non-null preconditions; validate every length on the C side regardless of Swift guarantees.
4. **Ownership Clarity**: Prefer C-owned arenas freed via an explicit `*_destroy()` or Swift `deinit` wrapper, or caller-allocated `UnsafeMutableBufferPointer` outputs so ARC and `malloc`/`free` never tangle.
