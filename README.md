# Iridescence PDF Reader

A macOS PDF reader for working through a folder of documents. Open a workspace, search across its PDFs and jump to a matching page. Keep several documents open in tabs, annotate them in the inspector or copy text from a scan with on-device Apple Vision OCR.

[Download the latest release](https://github.com/gobelet69/iridecence-pdf-reader/releases/latest) · [Screenshots and feature tour](https://111iridescence.org/apps/iridescence-pdf-reader)

## Install

The DMG requires macOS 14 or later and an Apple Silicon Mac. Open it and drag the app into Applications. The release page also includes SHA-256 checksums. The current build is signed ad hoc and has no Apple notarization.

## Build from source

With Xcode and Swift 6 installed:

```sh
swift build --scratch-path /tmp/iridescence-reader-build
swift test --scratch-path /tmp/iridescence-reader-build
```

Open `Iridescence.xcodeproj` if you want to run the app from Xcode.

[Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [Performance tests](perf/phase2/README.md) · [MIT license](LICENSE)
