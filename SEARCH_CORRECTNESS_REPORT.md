# SEARCH CORRECTNESS REPORT — Differential Audit & Bloom Filter Optimization

## 1. Summary
Audited the full search pipeline across `WorkspaceIndex.swift`, `iridx_store.c`, `iridx_simd.c`, `iridx_neon_arm64.s`, and `CommandPaletteController.swift` using Baseline (`ef4c5da`, Foundation ICU `String.range(of:options:[.caseInsensitive, .diacriticInsensitive])`) as the reference oracle.

**Two P0/P1 search bugs were discovered and fixed**:
1. **P0 Unicode Ligature False Negatives (`WorkspaceIndex.swift:1436-1467`)**: Exhaustive cross-script testing detected **`52` false negatives** in Extreme I on queries `"ẞ"`, `"ﬁ"`, `"ﬀ"` (and `"ﬁa"` vs `"affable"`) because `String.folding(...)` expands 1-character compatibility ligatures (`ﬁ -> "fi"`, `ﬀ -> "ff"`, `ẞ -> "ss"`), enabling `queryBloom256` even though Apple ICU `.diacriticInsensitive` collation matches single/shorter sequences (`"café"` matches `"ﬁ"`, `"affable"` matches `"ﬁa"`, `"des systèmes"` matches `"ẞ"`).
2. **P1 Stale `CommandPaletteController` File Cache (`CommandPaletteController.swift:103-112`)**: `PaletteFileIndexCache` checked only `count`, `first`, and `last` paths instead of full equality, risking stale results after interior workspace file renames or equal-count replacements.

---

## 2. Bloom Filter Sizing Empirical Sweep (`benchmarks/unicode_bloom_audit.swift`)

Measured across `4,000` dense pages (`2` bigram hashes per adjacent pair) and `7` miss queries (`28,000` page-query checks) plus `4,000` positive-hit verifications:

| Bloom Width | Bytes / Page | Total RAM (4k pages) | Build Time (ms) | 7-Miss Scan (ms) | False Positive Rate | True Hits Preserved |
|---:|---:|---:|---:|---:|---:|---|
| `64`-bit | 8 B | 31.2 KB | 1.425 | 0.047 | **73.136%** (20,478/28,000) | 4,000 / 4,000 |
| `128`-bit | 16 B | 62.5 KB | 2.578 | 0.063 | **20.875%** (5,845/28,000) | 4,000 / 4,000 |
| **`256`-bit** *(Retained)* | **32 B** | **125.0 KB** | **1.933** | **0.055** | **0.043%** (12/28,000) | **4,000 / 4,000** |
| `512`-bit | 64 B | 250.0 KB | 1.896 | 0.072 *(+31%)* | **0.000%** (0/28,000) | 4,000 / 4,000 |
| `1024`-bit | 128 B | 500.0 KB | 1.865 | 0.080 *(+45%)* | **0.000%** (0/28,000) | 4,000 / 4,000 |

**Verdict**: **256-bit (`IrBloom256`, 32 bytes)** is the empirical Pareto optimum on Apple M2: fits cleanly inside a single 64-byte `IrPageDesc` cache line (`64 B` total struct including offsets/flags), prunes `99.957%` of miss pages, and scans faster than 512/1024-bit filters (`0.055 ms` vs `0.072–0.080 ms`) while using `2x–4x` less RAM. Notice also that `256`-bit Bloom fits cleanly inside 4 `uint64_t` registers and is never saved to `.bin` (`mmap` builds it once in ~1.9 ms/4k pages or lazily per non-ASCII page).

---

## 3. Root-Cause Fix & Post-Fix Differential Result

Added `queryBloomEligible` guard in `WorkspaceIndex.search`:
- `queryIsASCII == true` fast path remains unchanged (`ir_neon_find_ci[_arm64]`).
- Non-ASCII queries remain eligible for folded Bloom (`canUseFoldedBloom` / `canUseFoldedBloom256`) **if and only if** `trimmed.count >= 2` **and** every non-ASCII grapheme folds to exactly 1 ASCII scalar (`cf.unicodeScalars.count == 1 && all < 0x80`).
- Queries containing expanding ligatures (`ﬁ`, `ﬂ`, `ﬀ`, `ﬃ`, `ﬄ`, `ß`, `ẞ`), non-Latin scripts (`Σ`, Cyrillic, Arabic, Hebrew, CJK, Hangul), or single-character Unicode symbols (`é`, `🚀`) bypass Bloom pruning and go directly to Foundation ICU `range(of:)`, preserving **exact bit-for-bit oracle semantics** while keeping `"école"`, `"Café"`, `"évaluation"`, `"naïve"`, `"e\u{0301}cole"` at full Bloom speed.

**Post-fix verification (`unicode_bloom_audit.swift`)**:
- `checked_query_scope_passes = 432` (both `mem_cold` & `mem_warm`, 3 scopes)
- **`false_negatives = 0`**
- **`false_positives = 0`**
- **`empty_snippets = 0`**
- `C mmap loaded docs=6 pages=13 slab_plus_mmap=6331`
