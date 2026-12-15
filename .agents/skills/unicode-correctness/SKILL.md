---
name: unicode-correctness
description: Guarantee zero false negatives across NFC, NFD, ligatures, diacritics, and non-Latin scripts.
---

# unicode-correctness

Compare folded/Bloom/NEON fast paths against Foundation `.caseInsensitive` + `.diacriticInsensitive` across French, German ß, Turkish İ, Greek, Cyrillic, RTL, CJK, and Emoji.
