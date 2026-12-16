# Software Update System — Engineering & Verification Report

## 1. Executive Summary

A native macOS software update system backed by **Sparkle 2 (`2.11.0`)** and **GitHub Releases + GitHub Pages** has been implemented, locally tested end-to-end (including real application bundle replacement and LaunchServices relaunch under ad-hoc signing), visually verified, benchmarked, and documented on branch `feat/native-software-updates`.

- **Production Readiness Assessment**: **Ready for production activation pending manual repository setup** (generating/storing the production Ed25519 keypair in GitHub Secrets, enabling GitHub Pages from GitHub Actions, and performing a one-time manual install on pre-existing client installations). No code blockers remain; live GitHub publication was intentionally not executed per project constraints.

---

## 2. Architecture Decisions & Justification

| Decision | Justification |
|---|---|
| **Sparkle `2.11.0` via SwiftPM (`Package.swift` + Xcode `XCRemoteSwiftPackageReference`)** | Official binary XCFramework distribution with Ed25519 signature verification, signed feeds (`<sparkle:bundleIdentifier>`), markdown release notes, differential `.delta` updates, and native `SPUStandardUpdaterController` / `SPUUpdaterDelegate` / `SPUStandardUserDriver` APIs. |
| **Single `@MainActor` coordinator (`SoftwareUpdateManager.shared`)** | Prevents duplicate `SPUUpdater` instances, centralizes KVO/delegate state into `UpdateStatus`, bridges `SettingsManager` and menu validation without polling timers, and guards `import Sparkle` with `#if canImport(Sparkle)` so `perf/phase2/run.sh` (`swiftc`) keeps working unmodified. |
| **Single signed `appcast.xml` + `<sparkle:channel>prerelease</sparkle:channel>`** | Uses Sparkle 2's native `allowedChannels(for:)` and `resetUpdateCycle()` so Stable users ignore pre-releases, opt-in users receive both Stable and Pre-release updates, and opting out while on a newer pre-release never triggers a downgrade. |
| **Isolated `UpdateTesting` configuration + bundle-ID cache scoping** | Separates `com.iridecence.pdfreader.updatetesting` `UserDefaults`, `WorkspaceIndex` caches, ATS loopback exception (`127.0.0.1` only), and ephemeral Ed25519 test keys from `Release` (`https://` only, zero ATS exceptions, zero test keys). |
| **Monotonic `CFBundleVersion` (`M*1e6 + m*1e4 + p*100 + stage`)** | Preserves `alpha < beta < rc < stable` ordering across all SemVer builds while upgrading cleanly from legacy `v2.5.0` (`CFBundleVersion = 250` → `2050099`). |

---

## 3. Files Created and Modified

### Modified
- `Package.swift` — Added `Sparkle` `2.11.0` package dependency to `IridescenceCore`.
- `Iridescence.xcodeproj/project.pbxproj` — Added `Sparkle` SPM product, `SoftwareUpdateManager.swift`, `UpdateTesting` build configuration (`UPDATE_TESTING`), `@executable_path/../Frameworks` runpath, and `MACOSX_DEPLOYMENT_TARGET = 26.0`.
- `Sources/IridescenceCore/AppDelegate.swift` — Added `NSMenuItemValidation`, `Iridescence PDF Reader → Check for Updates…` menu item, and async `SoftwareUpdateManager.shared.startIfConfigured()`.
- `Sources/IridescenceCore/SettingsManager.swift` — Added `SUEnableAutomaticChecks` and `PrefReceivePrereleaseUpdates` keys, default (`false`), and `restoreAllDefaults()` reset.
- `Sources/IridescenceCore/SettingsWindowController.swift` — Added the 6th **Updates** tab (`Software Update`), disabled-state rendering for `MonochromeActionButton` and `SettingsToggleSwitch`, `NotificationCenter` sync, and `Restore Defaults` integration.
- `Sources/IridescenceCore/WorkspaceIndex.swift` — Scoped cache directory by `Bundle.main.bundleIdentifier`.
- `Sources/IridescenceCore/Logger.swift` — Added `LogCategory.updates`.
- `Sources/IridescenceCore/VisualQAHarness.swift` — Added `20c-settings-updates.png` capture.
- `build_app.sh` — Added `Debug` / `UpdateTesting` / `Release` profiles, `Sparkle.framework` embedding, macOS 26.0 deployment metadata, strict HTTPS/non-loopback `Release` validation, and inside-out signing.
- `scripts/build_dmg.sh` & `scripts/visual_qa.sh` — Replaced `--deep` signing with `scripts/updates/sign-bundle.sh` and `mktemp -d` staging.
- `.github/workflows/ci.yml` & `.github/workflows/release.yml` — Added SHA-pinned third-party actions, least-privilege permissions, concurrency control, `dry_run` mode, pre-release channel tagging, notarization for both DMG and Sparkle ZIP when Developer ID secrets exist, delta generation, and post-release GitHub Pages appcast deployment.
- `.gitignore` — Excluded `.sparkle-tools/`, `*.ed25519`, `*.key`, `update-test-artifacts/`, `dist/`, and `xcuserdata/`.
- `README.md` — Updated macOS 26+ requirement and linked `docs/SOFTWARE_UPDATES.md`.

### Created
- `Sources/IridescenceCore/SoftwareUpdateManager.swift`
- `Tests/IridescenceTests/SoftwareUpdateTests.swift`
- `Package.resolved` & `Iridescence.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
- `scripts/updates/common.sh`
- `scripts/updates/ensure-sparkle-tools.sh`
- `scripts/updates/sign-bundle.sh`
- `scripts/updates/generate-appcast.sh`
- `scripts/updates/validate-release.sh`
- `scripts/updates/prepare-test-updates.sh`
- `scripts/updates/serve-test-updates.sh`
- `scripts/updates/test-updates.sh`
- `scripts/updates/test-prerelease.sh`
- `scripts/updates/test-invalid-signature.sh`
- `scripts/updates/cleanup-test-updates.sh`
- `docs/SOFTWARE_UPDATES.md`
- `SOFTWARE_UPDATE_REPORT.md`

---

## 4. Sparkle Dependency & Features Implemented

- **Dependency**: `https://github.com/sparkle-project/Sparkle` pinned to exact version **`2.11.0`** (`Sparkle-2.11.0.tar.xz` SHA-256: `34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e`).
- **Implemented & Compiled**:
  - `SPUStandardUpdaterController` + `SPUUpdater` single-instance lifecycle started asynchronously after window construction.
  - 24-hour automatic check interval (`SUScheduledCheckInterval = 86400`), `SUEnableAutomaticChecks = true` in `Release`/`UpdateTesting`, disabled in `Debug`.
  - Native Sparkle update window with release notes, version comparison, download, Ed25519 verification, installation, relaunch, postpone (`Remind Me Later`), and skip (`Skip This Version`).
  - Menu bar `Iridescence PDF Reader → Check for Updates…` with `NSMenuItemValidation`.
  - Native Settings **Updates** tab (`Current Version`, channel badge, status label, last checked timestamp, `Check for Updates…`, `Automatically check for updates`, `Receive pre-release updates`, and required explanatory text).
  - Stable & Pre-release channels via `<sparkle:channel>prerelease</sparkle:channel>` and `allowedChannels(for:)` + `resetUpdateCycle()`.

---

## 5. Code Signing & Security Audit Findings

### Code Signing Findings (Empirically Verified on macOS 27.0)
- **Ad-hoc without Hardened Runtime (`codesign --force --sign -`)**: **Works end-to-end**. Real bundle replacement (`1.0.0` → `1.0.1`, `1.0.1` → `1.1.0-beta.1`, `1.1.0-beta.1` → `1.1.0`) and LaunchServices relaunch succeeded repeatedly, and `codesign --verify --deep --strict` passed on every built bundle.
- **Ad-hoc with Hardened Runtime (`--options runtime`)**: **Incompatible with external `Sparkle.framework`**. Tested empirically on a `/tmp` copy: launch aborted (`SIGABRT`, exit `134`) because Hardened Runtime enables **Library Validation**, and `dyld` rejects `Sparkle.framework` when the ad-hoc main binary and `Sparkle.framework` lack a shared Apple Team ID (`mapping process and mapped file (non-platform) have different Team IDs`).
- **Resolution**: Ad-hoc builds omit `--options runtime` while preserving `Sparkle.framework`'s nested ad-hoc signatures; when a Developer ID identity is supplied (`CODE_SIGN_IDENTITY != "-"`), `scripts/updates/sign-bundle.sh` signs all nested XPCs (`--preserve-metadata=entitlements`), `Autoupdate`, `Updater.app`, `Sparkle.framework`, and the main `.app` inside-out with `--options runtime --timestamp`. No `disable-library-validation` entitlement was added to production builds.

### Independent Audit Findings & Resolutions
An independent read-only audit (`Security and Code Auditor` subagent) identified 1 High, 3 Medium, and 5 Low findings, all resolved before final verification:
- Added `tag_name: "v${{ steps.meta.outputs.version }}"` to `softprops/action-gh-release` so `workflow_dispatch` live releases target the right release tag.
- Moved all GitHub Actions context/input expressions out of inline bash scripts into `env:` blocks in `.github/workflows/release.yml`.
- Added notarization + stapling for the Sparkle `.zip` (in addition to the `.dmg`) when Developer ID credentials exist.
- Hardened `appcast.xml` download in `release.yml` (404 starts fresh, non-200/404 aborts live publish) and filtered delta base downloads for stable releases to exclude pre-releases.
- Tightened `UpdateRuntimeConfiguration.isAllowedProductionFeedURL`, `build_app.sh`, and `validate-release.sh` against trailing dots, `0.0.0.0`, `127.*`, `::ffff:127.*`, `.local`, and non-HTTPS delta/release-note links.
- Reset `isStarted = false` and cleared KVO observations if `updater.start()` throws; ensured `resetPreferencesToDefaults()` restores `SUEnableAutomaticChecks = true` even when `updaterController` is `nil`; added disabled visual dimming to `SettingsToggleSwitch`; used `mktemp -d` in `scripts/build_dmg.sh`.
- **Remaining noted limitations**: `release.yml` lines passing `MACOS_CERTIFICATE_PASSWORD` / `APPLE_NOTARY_PASSWORD` via CLI flags (`-P`, `--password`, inherited from `main`) only run if optional Developer ID secrets are added later; without Developer ID & notarization, first-time manual DMG/ZIP downloads still trigger macOS Gatekeeper prompts, and Ed25519 key rotation cannot fall back to Apple Team ID validation.

---

## 6. Test Results & Verification Classification

| Category | Test / Scenario | Status | Verification Scope |
|---|---|---|---|
| **Build & CI Gate** | `swift build --scratch-path /tmp/swift-build` | **PASS** | Compiled (SwiftPM, post-final edit) |
| **Unit & Integration** | `swift test --scratch-path /tmp/swift-build` (53 tests: 47 existing + 6 `SoftwareUpdateTests`) | **PASS** | Unit & UI integration tested (post-final edit) |
| **Bundle & Signing** | `./scripts/verify.sh` & `./scripts/updates/validate-release.sh --mode ci` | **PASS** | Compiled, `Sparkle.framework` embedded, `codesign --verify --deep --strict` (post-final edit) |
| **Core Perf Harness** | `./perf/phase2/run.sh index` & `./perf/phase2/run.sh serialize` | **PASS** | Compiled & run via `swiftc` (`#if canImport(Sparkle)`) |
| **Real E2E Update** | `1.0.0 (1000099)` → `1.0.1 (1000199)` via `test-updates.sh` | **PASS** | Real `.app` bundle replacement, Ed25519 + delta (`2,706 B`), LaunchServices relaunch (`PID 95453 → 95540`), PDF open, prefs/workspace preserved |
| **Post-Update Check** | Relaunched `1.0.1` checks feed and reports up to date | **PASS** | Real E2E against local server (`did_not_find_update`) |
| **Postpone & Skip** | `Remind Me Later` & `Skip This Version` (`SUSkippedVersion=1000199`) | **PASS** | Real E2E Sparkle alert interaction |
| **Pre-release Channel** | Stable ignores `1.1.0-beta.1`; Opt-in `1.0.1 → 1.1.0-beta.1` (`PID 95903 → 95967`); Opt-out retains `1.1.0-beta.1` (no downgrade); `1.1.0-beta.1 → 1.1.0` (`PID 96030 → 96089`) | **PASS** | Real `.app` bundle replacement & LaunchServices relaunch (`test-prerelease.sh`) |
| **Version Ordering** | `alpha < beta < rc < stable`, `2050099 > 250`, equal/older rejected | **PASS** | Unit tested (`SoftwareUpdateTests`) |
| **Security Rejection** | Tampered `.zip`, invalid Ed25519 sig, missing sig, wrong Ed25519 key, truncated `.zip`, malformed XML, wrong `bundleIdentifier` | **PASS** | Real Sparkle rejection against local server (`test-invalid-signature.sh`); `1.0.0` untouched in all 7 cases |
| **Security Isolation** | Release rejects `http://`, `localhost`, `127.*`, `0.0.0.0`, `.local`, missing/invalid key; zero private keys in repo/bundle | **PASS** | Unit tested + `validate-release.sh` |
| **Reliability** | Server unreachable (offline), HTTP 500 error & recovery, unwritable bundle (`chflags -R uchg` + `chmod 555`), repeated `startIfConfigured()` | **PASS** | Real E2E (`test-updates.sh`) + Unit tested |
| **Reliability (Not Run)** | Mid-stream interrupted download, disk-full condition, app kill during download | **NOT RUN** | Not explicitly simulated (truncated archive verified separately in `test-invalid-signature.sh`) |
| **Visual Regression** | `./scripts/visual_qa.sh` (22 states + 6 layout checks) & `testSettingsTabsAndWorkspaceCheckbox` | **PASS** | Visual inspection of `20-settings-general.png`, `20c-settings-updates.png`, Sparkle update windows (`sparkle-available-2.png`, `sparkle-ready-2.png`), `window-layout.json` (`0` failures) |
| **Live GitHub Infra** | Remote tag push, GitHub Releases upload, GitHub Pages `appcast.xml` deploy | **NOT RUN** | Prepared in `.github/workflows/release.yml` & validated locally; remote ops prohibited |

---

## 7. Performance & Resource Overhead Comparison

### Test Hardware, OS & Methodology
- **Hardware / OS**: Apple M2, 8 GB RAM, macOS 27.0 (`Build 26A428`, `arm64`), Xcode 27.3 (`27C47`), Swift 6.4.4.
- **Methodology**: Clean `Release` builds (`main` commit `bfb1993` vs `feat/native-software-updates`) tested sequentially in isolated temporary `CFFIXED_USER_HOME` / `IRIDESCENCE_QA_CACHE_DIR` directories using `CGWindowListCopyWindowInfo(.optionAll)` window-mapping timing (`N = 5` runs, medians reported), `top -l 3 -s 2`, `ps`, `footprint`, and `perf/phase2/run.sh`.

| Metric | Baseline (`main`) | Updated (`feat/native-software-updates`) | Absolute Difference | Percentage Difference |
|---|---|---|---|---|
| Cold startup (median, 5 runs) | 366.79 ms | 361.98 ms | -4.81 ms | -1.31% |
| Warm startup (median, 5 runs) | 337.54 ms | 354.97 ms | +17.43 ms | +5.16% |
| First PDF opening (median, 5 runs) | 344.49 ms | 340.18 ms | -4.31 ms | -1.25% |
| Idle CPU (settled) | 0.10% | 0.10% | 0.00% | 0.00% |
| Idle memory (`phys_footprint`) | 32.00 MB | 32.00 MB | 0.00 MB | 0.00% |
| Idle memory (RSS) | 67.06 MB | 100.16 MB | +33.10 MB | +49.36% |
| Peak memory (idle RSS / active PDF RSS) | 67.06 MB / 112.56 MB | 100.16 MB / 102.53 MB | +33.10 MB / -10.03 MB | +49.36% / -8.91% |
| Bundle size (uncompressed) | 3,381,047 B (3.22 MiB) | 6,451,280 B (6.15 MiB) | +3,070,233 B (+2.93 MiB) | +90.81% |
| Compressed size (`.zip` / `.dmg`) | 2,020,528 B / 2,425,050 B | 3,149,157 B / 3,489,165 B | +1,128,629 B / +1,064,115 B | +55.86% / +43.88% |
| Thread count (idle) | 6 | 6 | 0 | 0.00% |
| Idle wakeups | 14 | 0 | -14 | -100.00% |

### Additional Tested Conditions & Core Benchmarks
- **Auto-checks disabled (`-SUEnableAutomaticChecks NO`, Release, 5 runs)**: Warm startup median `353.79 ms`, idle RSS `94.83 MB`, `phys_footprint` `32.0 MB`, `6` threads, `0` idle wakeups.
- **`UpdateTesting` online (`1.0.0` with local `1.0.1` update available, 3 runs)**: Warm startup median `350.33 ms`, idle CPU `0.0%`, `phys_footprint` `30.0 MB` (RSS `81.06 MB`), `6` threads, `0` idle wakeups.
- **`UpdateTesting` offline (loopback server stopped, 3 runs)**: Warm startup median `355.10 ms`, idle CPU `0.0%`, `phys_footprint` `30.0 MB` (RSS `96.64 MB`), `6` threads, `0` idle wakeups.
- **`UpdateTesting` download in progress**: **NOT RUN** separately (3.1 MB local ZIP/2.7 KB delta download completes in <100 ms over loopback).
- **Core `perf/phase2` (`index` & `serialize`)**: `cold_build` `1854.60 ms → 1794.64 ms` (`-3.23%`), `warm_cache` `661.28 ms → 617.40 ms` (`-6.64%`), `serialize_80mb` `8.62 ms → 8.28 ms` (`-3.92%`).
- **Measurement limitations**: `idle_rss_mb` rises by ~33 MB due to dyld mapping `Sparkle.framework`'s read-only image/ObjC metadata, while physical dirty memory (`phys_footprint`) stayed flat at `32.00 MB`. First cold launch on a brand-new `CFFIXED_USER_HOME` exhibits ~1.3–1.5s macOS LaunchServices/CoreFoundation first-run overhead in both baseline and updated builds.

---

## 8. Commands to Reproduce

```bash
# 1. Unit, UI & Integration Suite (53 tests) + Release Build
./scripts/verify.sh

# 2. Bundle & Info.plist Validation
./scripts/updates/validate-release.sh --bundle "Iridecence PDF Reader.app" --mode ci

# 3. Local E2E Update Replacement, Pre-release & Security Rejection Suites
./scripts/updates/prepare-test-updates.sh
./scripts/updates/test-updates.sh
./scripts/updates/test-prerelease.sh
./scripts/updates/test-invalid-signature.sh
./scripts/updates/cleanup-test-updates.sh

# 4. Visual QA Captures
./scripts/visual_qa.sh /tmp/iridescence-swift-visual-qa
```

---

## 9. Production Activation Steps & Outstanding Manual Actions

1. Generate and back up the production Ed25519 keypair using `$(./scripts/updates/ensure-sparkle-tools.sh)/generate_keys --account iridescence-prod` (see `docs/SOFTWARE_UPDATES.md` Section 6).
2. Add GitHub Actions repository secrets in **Settings → Secrets and variables → Actions**:
   - `SPARKLE_PUBLIC_ED_KEY`
   - `SPARKLE_PRIVATE_ED_KEY`
3. Enable GitHub Pages in **Settings → Pages** with **Source: GitHub Actions**.
4. Merge `feat/native-software-updates` into `main` when ready, then tag and push a release (`git tag -a v2.6.0 -m "Release v2.6.0" && git push origin v2.6.0`).
5. Instruct existing users on `v2.5.0` or earlier to manually install the first updater-enabled release once; all subsequent stable and pre-release updates will work in-app.
