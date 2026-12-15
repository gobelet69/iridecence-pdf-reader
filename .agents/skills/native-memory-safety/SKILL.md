---
name: native-memory-safety
description: Audit C11 FFI and mmap/slab code for overflows, UAF, alignment, and lifetime bugs.
---

# native-memory-safety

Use `-Wall -Wextra -Wconversion -Werror`, `clang --analyze`, `__builtin_*_overflow`, ASan/UBSan, and `lock`-guarded pointer lifetimes.
