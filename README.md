# Iridescence PDF Reader

A macOS PDF reader for working through a folder of documents. Open a workspace, search across its PDFs and jump to a matching page. Keep several documents open in tabs, annotate them in the inspector or copy text from a scan with on-device Apple Vision OCR.

[Download the latest release](https://github.com/gobelet69/iridecence-pdf-reader/releases/latest) · [Screenshots and feature tour](https://111iridescence.org/apps/iridescence-pdf-reader)

## Install

The DMG requires macOS 26 or later and an Apple Silicon Mac. Open it and drag the app into Applications. The release page also includes SHA-256 checksums. Current builds are signed ad hoc without Apple notarization.

## Software Updates

Built-in updates use Sparkle 2 with Ed25519-signed archives and an optional pre-release channel (`Settings → Updates` or `Iridescence PDF Reader → Check for Updates…`). Installations prior to the first Sparkle-enabled release must install an updater-enabled version manually once. See [the software updates guide](docs/SOFTWARE_UPDATES.md) for key setup, GitHub Actions configuration, and local testing commands.

## Build from source

With Xcode and Swift 6 installed:

```sh
swift build --scratch-path /tmp/iridescence-reader-build
swift test --scratch-path /tmp/iridescence-reader-build
```

Open `Iridescence.xcodeproj` if you want to run the app from Xcode.

[Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [Performance tests](perf/phase2/README.md) · [MIT license](LICENSE)
