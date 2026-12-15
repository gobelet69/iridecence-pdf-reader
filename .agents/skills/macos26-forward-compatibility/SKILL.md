---
name: macos26-forward-compatibility
description: Guarantee macOS 26.0 minimum deployment target and forward compatibility across macOS 26+ releases.
---
# macOS 26+ Forward Compatibility
1. Enforce `MACOSX_DEPLOYMENT_TARGET = 26.0` across SwiftPM, xcodebuild, C, and ASM targets; verify via `otool -l`.
2. Guard newer SDK symbols with `#available` and audit `nm -u` to ensure zero private API dependencies.
3. Separate statically verified macOS 26.0 compatibility from runtime behavior observed on macOS 27.0.
