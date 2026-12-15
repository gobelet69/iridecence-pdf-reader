# PDF DATA & ANNOTATION INTEGRITY REPORT

**Scope**: Annotation creation, modification, deletion, atomic in-place Save, Save As, Markdown Export, read-only error preservation, external replacement detection, `~/Documents/MASTER` invariant protection, and tab eviction safety.

---

## 1. Automated Integrity Suite (`PDFOriginalSaveTests` + `Phase2HardeningTests`, All Passing)

1. **`testPDFAnnotationsSaveSaveAsMarkdownExportAndIntegrity`** *(isolated `/tmp` vector PDF)*:
   - Applied all four markup types via `AnnotationsManager.addAnnotationToSelection`: `.highlight`, `.underline`, `.strikeout`, and `.textNote` (`"Phase2AuditNote"`).
   - Verified pre-save count (`4` annotations), called `AnnotationsManager.saveDocumentSafely`, reopened via `PDFDocument(url:)`, and verified:
     - Exact page count (`5`) and untouched page content (`PageNumber_5`) preserved.
     - All `4` annotations persisted cleanly including sticky note `"Phase2AuditNote"`.
   - Removed 1 annotation (`AnnotationsManager.removeAnnotation`), saved via Save As (`sample_copy.pdf`), reopened and verified `5` pages and `3` annotations remaining.
   - Exported bookmarks & annotations via `BookmarksManager.exportNotesAndAnnotationsMarkdown(...)` -> verified `"Key Clause"` and `"Phase2AuditNote"` preserved.
   - Verified `0o555` read-only directory save throws and leaves original file bytes **100% identical**.
   - Verified `AnnotationsManager.isMasterProtectedPath(NSHomeDirectory() + "/Documents/MASTER/important.pdf") == true` without ever touching the real filesystem directory.
2. **`PDFOriginalSaveTests` (5/5 passing)**:
   - `testAnnotationAndDeletionAutomaticallyReplaceOriginal`
   - `testAutomaticSaveLeavesAnExternalReplacementIntact` (detects external revision/mtime change rather than overwriting user's external edit)
   - `testInvalidSnapshotKeepsOriginalAndRemovesTemporaryFile`
   - `testReadOnlySaveDirectoryKeepsOriginal`
   - `testSaveAsCannotReachProtectedDirectoryThroughAnAlias` (blocks symlink traversal into `MASTER`)
3. **`testMultiTabStatePreservation25TabsAndDirtyEvictionProtection`**:
   - Across `25` tabs with mixed `pageIndex` and `scaleFactor`: verified dirty unsaved tab (`isEdited == true`) is **never** evicted past `maxResidentCleanDocuments` (`3` on 8 GB M2), while clean inactive tabs lazily reload their `PDFDocument` cleanly preserving exact `pageIndex` (`1`) and `scaleFactor` (`1.25`).
