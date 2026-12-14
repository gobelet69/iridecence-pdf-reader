---
name: memory-safety-audit
description: Auditing C/ASM/Swift unsafe code for overflows, OOB reads/writes, UAF, race conditions, symlink/DoS limits, and guard-page safety.
---

# Memory Safety Audit

## Mandatory Checks
1. **Integer Overflows**: Use `size_t` / `__builtin_add_overflow` / `__builtin_mul_overflow` before every `malloc`/`calloc`/buffer slice calculation.
2. **Parser DoS Bounds**: Enforce `maxItemCount = 50_000`, `maxPathLength = 4_096`, `maxPageCount = 25_000`, `maxPageTextLength = 5_000_000` in every decoder (Swift and C).
3. **UTF-8 Safety**: Never construct invalid UTF-8 `String` silently if baseline returned `nil` on malformed UTF-8; validate UTF-8 cleanly.
4. **Concurrency**: Audit `Sendable`, locks, `NSCache`, and PDFKit isolation (zero shared `PDFDocument` across threads).
5. **MASTER Protection**: Preserve read-only enforcement on `~/Documents/MASTER`.
