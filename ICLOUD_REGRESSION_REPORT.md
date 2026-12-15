# iCLOUD REGRESSION REPORT

## 1. Zero Unsolicited Download Guarantee

Verified in `Sources/IridescenceNativeCore/ir_fs_scan.c`, `Sources/IridescenceCore/WorkspaceIndex.swift`, and `WorkspaceModel.swift`:
1. `ir_fs_scan_pdfs` uses `getattrlistbulk` (`ATTR_CMN_NAME | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_FILE_DATALENGTH`) + `fstatat` ONLY — it NEVER opens file contents or invokes `NSFileManager.startDownloadingUbiquitousItem(at:)`.
2. Evicted iCloud stubs (`*.pdf.icloud`, matching `.` prefix + `.pdf.icloud` suffix) are tagged `is_placeholder = 1` cleanly from directory entry filenames.
3. Both `WorkspaceIndex.indexWorkspaceDirectory` and `IridescenceIndexer` skip all entries where `entry.isPlaceholder == true`, ensuring **cold workspace indexing NEVER opens or triggers macOS iCloud Drive downloads of offloaded PDFs**.

## 2. Test Coverage (`workspace_icloud` + `Phase2HardeningTests`)

- `ExtremeBench` `workspace_icloud` parity check: `onlyLocallyAvailable: false` returns `3` (2 local PDFs + 1 `.pdf.icloud` placeholder), `onlyLocallyAvailable: true` returns `2` local PDFs.
- `IridescenceTests.testWorkspaceShowsICloudBadgeOnlyWhenNeeded`: UI badge state matches placeholder metadata cleanly.
- `Phase2HardeningTests.testFilesystemHardLinksUnreadableSubdirsUnicodeAndICloudSafety`: confirmed `.evicted_cloud.pdf.icloud` included when `onlyLocallyAvailable: false` (`count == 3`) and excluded when `onlyLocallyAvailable: true` (`count == 2`).
