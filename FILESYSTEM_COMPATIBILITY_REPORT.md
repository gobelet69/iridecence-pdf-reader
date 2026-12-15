# FILESYSTEM COMPATIBILITY REPORT — Darwin `getattrlistbulk` vs `FileManager`

**Native Scanner**: `Sources/IridescenceNativeCore/ir_fs_scan.c` (`ir_fs_scan_pdfs`)  
**Swift Caller**: `Sources/IridescenceCore/WorkspaceModel.swift` (`WorkspaceNode.collectAllPDFEntries`, `collectAllPDFPaths`)

---

## 1. Compatibility & Parity Verification

Executed `ExtremeEngineTests.testDifferentialScannerVsFileManagerAndCycles` and `Phase2HardeningTests.testFilesystemHardLinksUnreadableSubdirsUnicodeAndICloudSafety`:
- **Deep Hierarchies (`workspace_edge`)**: Depth cap strictly enforced at `IR_MAX_RECURSION_DEPTH = 25` (`0..25`), matching Baseline.
- **Symlink Cycles (`workspace_cycles` & `loop_self`)**: `IrDirSet` (`dev_t` + `ino_t` open-addressing hash table) detects cycles immediately without infinite recursion or duplicate entries. Also verified `ir_dir_set_init` OOM partial-allocation cleanup (`0` clang analyzer warnings).
- **Hard Links**: Both hard-linked `.pdf` paths (`HardLinkCopy.pdf` & `Café_日本語_🚀.pdf`) are distinct directory entries referencing regular files (`VREG`/`S_ISREG`) and are properly discovered.
- **Unicode Names**: Tested NFC/NFD & multi-byte emoji paths (`Café_日本語_🚀.pdf`) — exact round-trip preservation in UTF-8 without macOS decomposition loss during lookup.
- **Hidden Directories & Files**: Correctly skipped when `showHiddenFiles == false` and included when `showHiddenFiles == true`.
- **Permission Denied (`chmod 0o000` subdirectory)**: Unreadable `locked_dir` is skipped cleanly without crashing or aborting sibling traversal.
- **Scale Matrix (`ExtremeBench`)**: Differential path parity confirmed across `10`, `100`, `1,000`, `5,000`, and `10,000` file trees.
