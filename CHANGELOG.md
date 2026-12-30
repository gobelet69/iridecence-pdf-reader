# Changelog

## [3.0.0-beta.3] - 2026-12-30

- Select multiple PDFs in a workspace with Command-click or Shift-click. Drag files to another app or copy their names, paths or files from the sidebar. File actions are also available on tabs.
- Copy selected text with page references, copy a PDF region as an image, or copy notes and annotations as Markdown.
- Rename bookmarks and move between PDFs in sidebar order with Option-Command-Up or Option-Command-Down.
- Release temporary indexing data when switching folders and skip iCloud PDFs until they are available locally.
- Load recent files once at startup and create the command palette on first use. Preserve the native indexer, adaptive tab reuse and Index settings from beta 2.

### Known limitations

- CPU time on a synthetic 100-page scanned PDF was higher than in beta 2 on the test Mac. Results varied across runs. This remains under investigation.
- The maintainer approved release with incomplete interactive testing for this beta only. Finder copy and drag, image paste, keyboard layouts, VoiceOver, appearance, narrow windows, iCloud cancellation, multi-selection, Escape and visible launch still need independent confirmation on this build.
- The app is ad-hoc signed without Apple notarization. Gatekeeper may block first launch. Sparkle updates are signed. To receive this beta, enable **Receive pre-release updates** in Settings → Updates.

## [3.0.0-beta.2] - 2026-12-16

- **Settings → Index Tab**: Added a dedicated **Index** panel in Settings with live indexing progress (workspace name, status, progress bar, indexed/skipped/failed counts, cache size, and last update), configurable indexing parameters (automatic indexing on workspace open, out-of-process helper vs in-process engine, indexing speed, max PDF size), and direct **Re-index Workspace**, **Stop**, and **Clear Cache** controls.
- **Reliability & Concurrency Hardening**: Moved the 32 KB directory scan buffer off the recursion stack in the native scanner (`ir_scan_directory`), hardened C index null-pointer guards, fixed stream-writer cancellation file-descriptor/temp-file leaks, eliminated concurrent OCR scratch buffer races, cleaned stale helper `.tmp` files, and fixed tab/inspector observer teardown.
- **Performance & Codebase Cleanup**: Removed redundant PDF inspector reloads, stopped hidden Settings/Library windows from subscribing to high-frequency workspace/index notifications, avoided repeated `realpath`/`stat` calls in filesystem traversal, removed dead code and unused `SwiftUI` framework linkage, consolidated duplicated utilities, and expanded automated regression coverage to 80 tests.

## [3.0.0-beta.1] - 2026-12-16

- **Extreme III Adaptive Engine**: Dynamic Apple Silicon capability detection (`HardwareCapabilities`, `AdaptiveResourcePolicy`) scaling tab budgets, thumbnail caches, and indexing concurrency across 8–64+ GB Macs (macOS 26+, portable ARM64).
- **Native C11 + NEON Workspace Index**: Zero-copy `mmap` `IRIDX1` storage with 256-bit bigram Bloom filters, bulk `getattrlistbulk` directory scanning, and event-driven out-of-process `IridescenceIndexer` helper bundled inside `Contents/Helpers/IridescenceIndexer`.
- **UI Fluidity & Memory Efficiency**: In-place `TabBarView` pill reuse (`-95%` ProMotion tab-switch hitches), protected active-tab eviction, reusable grayscale `CVPixelBuffer` OCR pipeline, prewarmed/reused async `NSOpenPanel` for responsive PDF/folder opening, and `PDFDestination` navigation.
- **Updates & UI Parity**: Includes all `v2.6.x` monochrome graphite UI refinements and Sparkle 2 (`2.11.0`) software updates with `prerelease` channel support.

## [2.6.2] - 2026-12-16

- Fixed the **Receive pre-release updates** toggle in Settings → Updates being immediately reset by synchronous state sync when toggled.

## [2.6.1] - 2026-12-16

- Verification release for live Sparkle 2 updates and differential `.delta` delivery from `v2.6.0`.

## [2.6.0] - 2026-12-16

- Added native macOS software updates using Sparkle 2 (`2.11.0`) with Ed25519 signature verification and differential `.delta` updates.
- Added **Check for Updates…** in the application menu (`Iridescence PDF Reader → Check for Updates…`) and a native **Updates** tab in **Settings**.
- Added opt-in **Pre-release** update channel alongside the default **Stable** channel (`allowedChannels` + `resetUpdateCycle`), preserving installed pre-releases without automatic downgrades.
- Added automated GitHub Releases + GitHub Pages `appcast.xml` release workflow and an isolated local `UpdateTesting` test suite.

## [2.5.0] - 2026-12-14

- Index the active workspace, store a separate cache for each folder and stop stale indexing work when switching.
- Reduce repeated path resolution during workspace full-text search, including support for linked folders.
- Preserve workspace sessions and single-document mode while hardening cache recovery and file dates.
- Reduce temporary allocations when writing bounded index records.

## [2.4.0] - 2026-12-13

- Added a persistent toolbar switch for single-document mode. Reader keeps the current PDF and closes the other tabs when tabs are disabled.
- Replacing the document waits for pending PDF writes, and workspace restoration opens only its active PDF in this mode.

## [2.3.1] - 2026-12-13

- Fixed alignment of the workspace header, document tabs, and inspector controls on macOS 26.
- Centred page thumbnails even when the system normally reserves space for scrollbars.

## [2.3.0] - 2026-12-13

- Added reorderable favourites for PDFs and workspaces, with a pinned grid on the Library home.
- Matched the Library and reader toolbars and aligned their controls in light and dark mode.
- Added Close All Tabs and Close Other Tabs, preserving the unsaved-edit checks.
- Improved sidebar alignment and made search results resize with the inspector.
- Clarified when a protected PDF must be saved as a copy.

## [2.2.0] - 2026-12-12

- Redesigned the Library home, reader toolbar, and inspector in light and dark mode.
- Added a compact 40-point reading toolbar with navigation, zoom, markup, and inline page status.
- The workspace picker marks the current folder and keeps recent workspaces one click away.
- Improved controls and keyboard focus in Settings.
- Save PDF annotation additions and deletions directly to the original when writable, with conflict protection.
- Updated the macOS app icon.

## [2.1.0] - 2026-12-11

### Added

- Restore the last PDF and open tabs per workspace, with separate preferences.
- Search within the current PDF, folder, or workspace and open matching pages.
- Open a workspace directly from a folder in the explorer.

### Improved

- Keep the inspector closed on startup and make sidebar resizing easier.
- Move command-palette file matching off the main thread and refine search and settings layouts.
- Follow Finder-style iCloud availability indicators and highlight selected search matches.


## [2.0.2] - 2026-11-18

### Fixed

- Let workspace filenames use the available sidebar width as the window resizes.
- Keep reader windows stable and simplify native appearance handling.
- Isolate synthetic visual-check documents and recent/favourite state between QA runs.
- Preserve the existing native reading interface and document behaviour.


All notable changes to **Iridecence PDF Reader** are documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [0.5.1] - 2026-10-30

### Fixed
- **Asynchronous PDF Loading**: Offloaded PDFDocument initialization to background threads for opening files, history navigation, post-iCloud download, and external file reloads, keeping the main UI thread fluid.
- **Non-blocking Search & Enumeration**: Backgrounded PDF text search and Home screen directory enumeration to eliminate UI hitches.
- **Workspace Navigation & Identity**: Added cancellation tokens for background folder scans, preventing stale completion races and tab identity mismatches.
- **Tab Lifecycle & Memory**: Resolved inactive-tab PDFKit page detaching and memory retention issues across long reading sessions.
- **Hover & Mouse Tracking**: Restored missing `mouseEntered:` tracking area events across Home screen cards, Workspace items, and Command Palette rows.
- **Markup Annotation Geometry**: Corrected page coordinate math for highlight, underline, and strikeout annotations so bounds match text selections accurately.

### Changed
- App version bumped to 0.5.1 (`Cargo.toml`, `Info.plist`, `build_dmg.sh`).
- Hardened DMG staging and packaging pipeline with deep strict bundle verification.

## [0.5.0] - 2026-10-24

### Added
- **Liquid Glass UI polish**: fully translucent window (`BehindWindow` / `UnderWindowBackground`), custom `GlassTableRowView` accent capsules for row selection (`src/glass_row.rs`), modern Source List / Inset table styles.
- **Native empty states** (`src/empty_state.rs`) for the bookmarks and annotations inspectors.
- **Single-row `HoverCoordinator`** guaranteeing at most one hovered row in lists while scrolling.
- **Reliability & QA tooling**: hardened workspace index decoder (corrupt / truncated / oversized payload rejection), symlink-cycle–safe folder traversal, bounded log buffer, live debug console, `scripts/verify.sh` and `scripts/visual_qa.sh`.
- Test suite grown to **33 unit & regression tests**.

### Fixed
- Home screen action button spacing and stale hover highlights (Home, Workspace, Command Palette).
- Current-page indicator in the thumbnail sidebar.
- Bookmark / annotation empty-state layout and broken bookmark actions.
- Workspace sidebar overlapping the traffic-light buttons; truncation in deeply nested folders.
- White corners around the Command Palette.
- Highlight / underline / strikeout covering only the first line of multi-line selections.
- `Cmd+1…9` tab switching on AZERTY and other non-QWERTY layouts (now uses physical key codes).
- `Cmd+I` showing the wrong document identity / path.
- Save writing to the wrong (or no) destination; "Save As…" now migrates tab, title, recents and bookmarks.
- Intermittent missed clicks when switching tabs.
- Resolved `Cmd+Shift+H` menu shortcut collision: **Home Screen** now uses `Cmd+Option+H` (`⌥⌘H`), freeing `Cmd+Shift+H` (`⇧⌘H`) for **Highlight Selection**, added `Cmd+Shift+X` (`⇧⌘X`) for **Strikeout Selection**, and synchronized all Command Palette shortcut badges with the native AppKit menus.
- Home screen header divider spacing and sidebar group-row border artifact.

### Changed
- App version bumped to 0.5.0 (`Cargo.toml`, `Info.plist`).
- Formatted entire Rust codebase with `rustfmt` and refreshed all documentation screenshots in `docs/screenshots/`.

---

## [0.4.0] - 2026-10-12

### Added
- **Multi-Document Tabs (`src/tabs.rs`)**:
  - Safari/Finder-style top document tab bar.
  - Independent session state per tab: scroll position, zoom level, dirty state.
  - Native shortcuts: `Cmd+T` (new tab), `Cmd+W` (close tab), `Cmd+Shift+]` / `Cmd+Shift+[` (cycle tabs).
  - Graceful transition to Home screen upon closing the last tab.
- **Native PDF Annotations MVP (`src/annotations.rs`)**:
  - Full support for PDFKit native annotations: Highlight, Underline, Strikeout, Text Note / Comment.
  - Context menu actions for text selection: Copy Page Reference, Copy Markdown Quote, Search Selection.
  - Atomic safe document saving (`Cmd+S`, `Cmd+Shift+S`) with zero file truncation risk.
  - Invariant guard strictly prohibiting overwriting protected documents (e.g., in `MASTER`).
  - Bookmarks & Annotations inspector tab in document sidebar.
- **Apple Vision Neural OCR On-Demand (`src/ocr.rs`)**:
  - On-demand text extraction using Apple Neural Engine `VNRecognizeTextRequest`.
  - Background thread processing for responsive UI.
  - Liquid Glass result sheet displaying recognized characters, selectable preview, copy, and export.
- **Native Settings Window (`src/settings.rs`)**:
  - Dedicated macOS Preferences window with toolbar tabs: General, Reading, Workspace, Advanced.
  - Configurable persistent preferences for session restoration, default zoom, and privacy.

### Changed
- Refactored build target directory to `.nosync` to prevent iCloud Drive locking on macOS.
- Reduced compiler warnings by 94% across all modules.

---

## [0.3.0] - 2026-10-07

### Added
- **Liquid Glass Design Overhaul**:
  - Translucent sidebars utilizing `NSVisualEffectView` HUD and BehindWindow materials.
  - Responsive window sizing algorithm optimizing for 13-inch MacBook Air displays through high-resolution external monitors.
  - Automatic Dark/Light mode theme switching with system-reactive vibrancy.
- **Spotlight-Style Command Palette (`Cmd+P`)**:
  - Frameless floating modal panel with auto-focusing search field.
  - Prefix routing: `>` for commands, `/` for document search, `p:` for page jump, default for file search.
- **Navigation History**:
  - Deep page and document jump tracking (`Cmd+[`, `Cmd+]`).

---

## [0.2.0] - 2026-10-04

### Added
- **Workspace Explorer (`src/workspace.rs`)**:
  - Full-folder workspace browsing via hierarchical `NSOutlineView`.
  - Background asynchronous workspace indexing with fast binary cache serialization.
- **iCloud Drive Integration**:
  - Detection of ubiquitous files and eviction states.
  - Non-blocking download triggers via `NSFileManager.startDownloadingUbiquitousItemAtURL`.
  - Visual downloading badges and real-time state machine updates.

---

## [0.1.0] - 2026-10-02

### Added
- Initial proof of concept in pure Rust using `objc2` AppKit and PDFKit bindings.
- Basic continuous vertical PDF reading, zoom controls, and thumbnail sidebar.
