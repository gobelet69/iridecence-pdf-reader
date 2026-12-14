---
name: native-c-engineering
description: Safe systems-level C11 engineering for compact arenas, bounds-checked codecs, cache-friendly structs, and zero-UB data structures.
---

# Native C Engineering

## Rules
1. Compile with `-std=c11 -Wall -Wextra -Werror=implicit-function-declaration` and test under `-fsanitize=address,undefined`.
2. **Defensive Bounds Everywhere**: Check `offset + len <= total_len` using overflow-safe arithmetic (`len <= total_len - offset`), never `offset + len` before checking `offset <= total_len`.
3. **Cache Locality**: Separate cold metadata (paths, mtime) from hot search tables (compact offset/flags arrays, bloom masks) to maximize L1/L2 hit rate.
4. **Arena Allocation**: Allocate large contiguous slabs aligned to 64 bytes (cache line) or `vm_page_size`, avoiding millions of `malloc`/`free` calls.
5. **Reversible & Backward-Compatible**: Preserve `IRIDX1` support and enforce all `AGENTS.md` DoS bounds (`50_000` items, `4_096` path, `25_000` pages, `5_000_000` text bytes).
