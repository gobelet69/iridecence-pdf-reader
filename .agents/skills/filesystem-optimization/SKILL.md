---
name: filesystem-optimization
description: Fast macOS directory traversal and metadata retrieval using bulk URL keys, Darwin getattrlistbulk/fstatat, and shared workspace scans while honoring iCloud and symlinks.
---

# Filesystem & Workspace Optimization

## Techniques
1. **Minimize Syscalls**: Replace repeated `FileManager.fileExists` + `attributesOfItem` + `URL.resourceValues` sequences with a single Darwin `getattrlistbulk` / `fstatat` pass or prefetched `FileManager.enumerator(includingPropertiesForKeys:)`.
2. **Coalesce Scans**: Share one directory walk between `WorkspaceOutlineController` and `WorkspaceIndex` instead of scanning the tree twice.
3. **iCloud Invariants**: Never trigger unsolicited ubiquitous downloads (`startDownloadingUbiquitousItem` only on user click). Detect `.Filename.pdf.icloud` placeholders without probing non-existent paths redundantly.
4. **Safety Caps**: Enforce symlink cycle detection (canonical `dev+ino` / path `Set`), recursion depth `<= 25`, and `maxCollectedPDFs` bounds cleanly.
