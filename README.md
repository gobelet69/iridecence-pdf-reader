# Iridescence PDF Reader

A macOS PDF reader for working through a folder of documents. Open a workspace, search across its PDFs and jump to a matching page. Keep several documents open in tabs, annotate them in the inspector or copy text from a scan with on-device Apple Vision OCR.

[Download the latest release](https://github.com/gobelet69/iridecence-pdf-reader/releases/latest) · [Screenshots and feature tour](https://111iridescence.org/apps/iridescence-pdf-reader)

## Install

The DMG requires macOS 14 or later and an Apple Silicon Mac. Open it and drag the app into Applications. The release page also includes SHA-256 checksums. The current build is signed ad hoc and has no Apple notarization.

## Daily shortcuts

- In a workspace, click a PDF to read it. Its soft gray highlight is separate from the checked files. ⌘-click each PDF to include it, or Shift-click to select a range. Drag any checked row to copy the group, or drag an unchecked PDF by itself. Escape clears a selection. Checked rows are selected. The workspace header shows the count when several rows are selected. Right-click a PDF or a tab to copy its file name, stem, path or actual file. Names keep duplicates in sidebar order, one per line.
- Drag PDFs out to copy them. If a browser rejects file paste, try its drop zone or file picker. A file transfer uses the saved PDF on disk. Save edits first. File links, unavailable items and mixed folder batches cannot be attached. Choose **Download from iCloud**, wait for the badge to clear and retry. **Stop Waiting for Download** stops monitoring and automatic opening. macOS may finish downloading.
- In **Edit**, use **Copy with Reference** for selected text with the filename, physical page numbers and differing PDF labels. **Copy Region as Image** starts a crosshair. Drag on one page, release for a PNG or press Escape to cancel. The rectangle stops at the starting page’s crop box. The image contains PDF content without annotation or selection overlays. **Copy Notes & Annotations as Markdown** copies bookmarks and supported annotations without the source path. File export remains in **File**.
- Right-click a bookmark in the inspector and choose **Rename Bookmark…**. Use **View** or the command palette for **Previous PDF in Folder** (⌥⌘↑) and **Next PDF in Folder** (⌥⌘↓). Navigation stays in the same folder and stops at either end. ⇧⌘O opens a workspace. ⌃⌘O runs OCR. ⌘9 selects the last tab and ⌥⌘0 zooms to fit.

## Build from source

On Apple Silicon with Xcode 26 or newer, Swift 6.2+ and Python 3, run `./build_app.sh` from a full checkout. It runs the [validation pipeline](docs/validation.md) and builds the local ad-hoc app. For development, open `Iridescence.xcodeproj` or run `swift test --scratch-path /tmp/iridescence-reader-build`.

[Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [Performance tests](perf/phase2/README.md) · [MIT license](LICENSE)
