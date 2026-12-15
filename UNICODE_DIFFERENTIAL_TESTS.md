# UNICODE DIFFERENTIAL TESTS — Multi-Script Oracle Verification

**Reference Oracle**: `pageText.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive])`  
**Test Driver**: `benchmarks/unicode_bloom_audit.swift`  
**Total Checked `(pass x query x scope)` Tuples**: `432` (`mem_cold` & `mem_warm` passes across global, `subA`, and `subB` workspace subpaths)

---

## 1. Matrix Coverage & Verified Status

| Script / Edge Category | Representative Corpus & Queries Tested | Pre-Fix Result | Post-Fix Result |
|---|---|---|---|
| **French NFC & Accents** | `Café`, `Évaluation`, `naïve`, `façade`, `cœur`, `œuvre`, `école` (`cafe`, `EVALUATION`, `facade`) | Pass | **0 FN / 0 FP** |
| **Unicode NFD & Combining** | `Cafe\u{0301}`, `e\u{0301}cole`, `a\u{0300}`, `A\u{030A}ngstro\u{0308}m`, `\u{212B}ngstrom`, `e\u{0301}\u{0327}` | Pass | **0 FN / 0 FP** |
| **Compatibility Ligatures** | `ﬁ`, `ﬁa`, `ﬀa`, `ﬄ`, `ﬂ`, `oﬃce`, `affable` vs `ﬁa`/`ﬀa` | **52 FN (`ﬁ`, `ﬀ`)** | **0 FN / 0 FP** |
| **Digraph Ligatures** | `œuvre`/`oeuvre`, `æther`/`aether`, `œ`, `æ` | Pass | **0 FN / 0 FP** |
| **German Sharp S (`ß` / `ẞ`)** | `Straße`, `GROSSBUCHSTABEN`, `straße`, `strasse`, `ẞ`, `ß` | **FN on `ẞ`** | **0 FN / 0 FP** |
| **Turkish Dotted/Dotless I** | `İSTANBUL` vs `istanbul`, `IŞIK` vs `ısik` | Pass | **0 FN / 0 FP** |
| **Greek (incl. Final Sigma `ς`)** | `Σίσυφος` vs `σισυφος`, `Τέλος` vs `τελος`, `ς` vs `σ` | Pass | **0 FN / 0 FP** |
| **Cyrillic** | `Москва` vs `МОСКВА`, `Ёлка` vs `елка`, `Кириллица` | Pass | **0 FN / 0 FP** |
| **Arabic & RTL + Diacritics** | `الكتاب`, `كِتَاب`, `كتاب` | Pass | **0 FN / 0 FP** |
| **Hebrew + Niqqud** | `שָׁלוֹם` vs `שלום` | Pass | **0 FN / 0 FP** |
| **CJK / Japanese / Korean Hangul** | `東京`, `プログラミング`, `中文`, `한글` + NFD `한글` | Pass | **0 FN / 0 FP** |
| **Emoji & ZWJ Sequences** | `🚀`, `🔍`, `👩🏽‍🔬` | Pass | **0 FN / 0 FP** |
| **Special Whitespace / Symbols** | NBSP `café\u{00A0}noir`, ZWSP `zero\u{200B}width`, Kelvin `\u{212A}W` vs `kw`, long `\u{017F}`, micro `µsec` | Pass | **0 FN / 0 FP** |
| **Boundary Queries** | 1-char (`"a"`, `"é"`, `"🚀"`), 2-char (`"fi"`), 160-char, repetitive `abab...` (`5,000` chars), empty page `""`, miss | Pass | **0 FN / 0 FP** |

---

## 2. Final Verdict
Across all `432` query-scope passes (testing both cold Bloom population and warm cached Bloom re-queries), Extreme II achieved **`false_negatives = 0`**, **`false_positives = 0`**, **`empty_snippets = 0`**, and identical document/page ordering to Baseline.
