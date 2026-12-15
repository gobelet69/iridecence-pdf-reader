# REGRESSION REPORT — Functional, Behavioral & API Equivalence

## 1. Automated Test Suite Summary
All 47 original `IridescenceTests` plus 5 new differential, fuzz, tab-eviction, and OCR verification tests in `Tests/IridescenceTests/ExtremeEngineTests.swift` (**52 tests total**) were executed after the final code edit across 4 build configurations:

| Verification Gate | Command | Passed | Failed | Duration |
|---|---|---:|---:|---:|
| **SwiftPM Standard Debug/Test** | `swift test --scratch-path /tmp/iridescence-extreme-final-tests` | **52** | **0** | 49.58s *(cold ANE compile)* |
| **SwiftPM AddressSanitizer** | `swift test --sanitize=address --scratch-path /tmp/iridescence-extreme-asan` | **52** | **0** | 9.01s |
| **SwiftPM ThreadSanitizer** | `swift test --sanitize=thread --scratch-path /tmp/iridescence-extreme-tsan` | **52** | **0** | 9.52s |
| **Repository `./scripts/verify.sh`** | `APP_BUNDLE=/tmp/iridescence-extreme-verify-app/... ./scripts/verify.sh` | **52 + Xcode Release** | **0** | 7.33s *(tests)* |

## 2. Preserved Behavioral Guarantees
- **Search Exactness (`testDifferentialSearchEquivalenceAcrossMmapAndInMemory`)**: Bit-exact result set, order, page index, and snippet equivalence verified across pure ASCII, single-character needles (`"a"`), French diacritics (`"resume"` matching `"résumé"`), NFD/NFC normalization (`"e\u{0301}cole"` vs `"ÉCOLE"`), German `ß`/`Ü`, typographic ligatures (`ﬁnancial` -> `"financial"`), CJK (`"日本語"`), Emoji (`"🚀"`), CRLF snippet boundaries, workspace subdirectory scoping, and result caps (`maxResults = 1`).
- **Filesystem & iCloud Behavior (`testDifferentialScannerVsFileManagerAndCycles`)**: Exact agreement on case-insensitive `.pdf` matching, `.icloud` placeholder filtering (`onlyLocallyAvailable: true/false`), shadowed `.file.pdf.icloud` deduplication when `file.pdf` exists locally, hidden file filtering, symlink cycles, and depth <= 25 caps. Verified no unwanted iCloud download triggers.
- **Tab Editing & Data Loss Prevention (`testDirtyTabNeverEvictedUnderBudgetAndPressure`)**: Opening 8 tabs above the 3-tab clean budget never evicts dirty tab `isEdited == true`, while clean inactive tabs restore transparently via `ensureDocumentLoaded()`.
- **OCR Accuracy (`testOCREquivalenceOnSyntheticPage`, `perf/phase2 ocr`)**: Apple Vision `.accurate` output matches baseline (`72` recognized characters on `perf/phase2 ocr`; exact keyword recognition in `ExtremeEngineTests`).
- **Original Save Safety (`PDFOriginalSaveTests` 5/5 passed)**: Alias escape blocking, read-only directory protection, external modification preservation, and `~/Documents/MASTER` write guard all pass.

## 3. Repository & System Integrity Audit
Verified against `/tmp/iridescence-extreme-integrity/` pre-experimentation snapshots:
- `/Users/theodeville/Projets/Iridescence/iridecence-pdf-reader`: `HEAD` unchanged (`b7989c21d82300afbe595db999c6603ea9cc19c5`), `0` modified files.
- `/Applications/`: `diff -u` vs `apps_before.txt` = identical.
- `~/Documents/MASTER`: `find -maxdepth 2 stat` vs `master_stat.txt` = identical (`MASTER_MAXDEPTH2=IDENTICAL`).
- No `git push` executed at any stage; all changes remain local on branch `experimental/extreme-performance`.
