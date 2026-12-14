---
name: memory-mapped-storage
description: Read-only mmap storage with 16KB Apple Silicon alignment, madvise hints, external truncation resilience, and minimal resident footprint.
---

# Memory-Mapped Storage (`mmap`)

## Rules
1. **Alignment & Hints**: Map read-only (`PROT_READ, MAP_PRIVATE`) and hint access pattern (`madvise(addr, len, MADV_SEQUENTIAL)` for linear search, `MADV_WILLNEED` selectively, never blindly faulting all pages).
2. **RAM vs Swap**: Only mmap files larger than a threshold (or large text slabs) so kernel page cache manages residency under memory pressure automatically.
3. **Resilience Against External Truncation**: Verify `fstat(fd)` size matches expected bounds; validate offsets before dereferencing. Note that truncating an `mmap`ped file externally causes `SIGBUS` unless read into private/copied memory or checked carefully—prefer `MAP_PRIVATE` + file-size validation + atomic `rename()` replacement for cache updates!
4. **Clean Unmap**: Always pair every `mmap` with `munmap` in `deinit` / `destroy`.
