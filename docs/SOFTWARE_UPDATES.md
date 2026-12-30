# Native Software Update System

Iridescence PDF Reader uses **Sparkle 2 (`2.11.0`)** and **GitHub Releases + GitHub Pages** to provide native, cryptographically verified macOS updates on Apple Silicon (macOS 26+).

---

## 1. Architecture

- **Single updater lifecycle**: [`SoftwareUpdateManager`](../Sources/IridescenceCore/SoftwareUpdateManager.swift) (`@MainActor`, singleton `.shared`) owns one `SPUStandardUpdaterController` instance for the lifetime of the application.
- **Non-blocking startup**: `AppDelegate.applicationDidFinishLaunching(_:)` calls `SoftwareUpdateManager.shared.startIfConfigured()`, which validates runtime configuration and schedules `updater.start()` asynchronously on the main queue (`DispatchQueue.main.async`) so initial window presentation and PDF rendering are never delayed.
- **No background daemon or login item**: Sparkle runs in-process on launch and on its built-in 24-hour timer (`SUScheduledCheckInterval = 86400`) while the app is open, using its own `Autoupdate` helper and XPC services (`Downloader.xpc`, `Installer.xpc`) only during an active update.
- **State synchronization**: KVO observations (`canCheckForUpdates`, `sessionInProgress`, `automaticallyChecksForUpdates`) and `SPUUpdaterDelegate` callbacks update `SoftwareUpdateManager.status` and post `Notification.Name.iridescenceUpdateStateDidChange`, keeping the menu bar and Settings UI synchronized without polling timers.

### UI & Preferences Integration

- **Menu bar**: `Iridescence PDF Reader → Check for Updates…` in [`AppDelegate.swift`](../Sources/IridescenceCore/AppDelegate.swift), validated via `NSMenuItemValidation` (`validateMenuItem(_:)`).
- **Settings**: A sixth **Updates** tab (`Software Update`) in [`SettingsWindowController.swift`](../Sources/IridescenceCore/SettingsWindowController.swift), built strictly from the existing monochrome graphite primitives (`SettingsCardView`, `SettingsToggleSwitch`, `MonochromeActionButton`, `MetadataBadge`).
- **Preferences storage**: Uses `UserDefaults.standard` via [`SettingsManager.swift`](../Sources/IridescenceCore/SettingsManager.swift) (`SUEnableAutomaticChecks` managed by Sparkle, and `PrefReceivePrereleaseUpdates` defaulting to `false`).

---

## 2. Build Configurations & Isolation

| Build Configuration | Swift Flag | Bundle Identifier | Feed URL (`SUFeedURL`) | ATS Exception | Update Behavior |
|---|---|---|---|---|---|
| `Debug` | `DEBUG` | `com.iridecence.pdfreader` | None | None | Disabled by default |
| `UpdateTesting` | `UPDATE_TESTING` | `com.iridecence.pdfreader.updatetesting` | `http://127.0.0.1:8080/appcast.xml` | `127.0.0.1` only | Local test server + test Ed25519 key |
| `Release` | *(none)* | `com.iridecence.pdfreader` | `https://<owner>.github.io/<repo>/appcast.xml` | **None** | Production HTTPS appcast + production Ed25519 key |

### Isolation Guarantees

- `UpdateRuntimeConfiguration` rejects HTTP or loopback (`localhost`, `127.0.0.1`, `::1`, `.local`) feed URLs in `Release` builds, and refuses to start unless `SUPublicEDKey` decodes to a valid 32-byte Ed25519 public key.
- `build_app.sh` hard-fails if `PROFILE=release` is given a non-HTTPS or loopback `SUFeedURL`, and never emits `NSAppTransportSecurity` exceptions in `Release`.
- [`WorkspaceIndex.swift`](../Sources/IridescenceCore/WorkspaceIndex.swift) scopes its cache directory using `Bundle.main.bundleIdentifier`, isolating `com.iridecence.pdfreader.updatetesting` caches, `UserDefaults`, and `HTTPStorages` from any installed production app.

---

## 3. Update Channels (Stable & Pre-release)

Iridescence publishes a **single `appcast.xml`** using Sparkle 2's native `<sparkle:channel>` tags:

- **Stable (default)**: Appcast items have no `<sparkle:channel>` tag. `allowedChannels(for:)` returns `[]` (Sparkle's default channel). Pre-releases and draft releases are ignored.
- **Pre-release (opt-in)**: Pre-release GitHub Releases (`-alpha.N`, `-beta.N`, `-rc.N`) are tagged `<sparkle:channel>prerelease</sparkle:channel>`. Enabling **Receive pre-release updates** sets `allowedChannels(for:)` to `["prerelease"]` (which includes both default stable and `prerelease` items) and calls `updater.resetUpdateCycle()`.
- **No forced downgrades**: Disabling pre-release updates while running a newer pre-release (e.g., `1.1.0-beta.1` when the latest stable is `1.0.1`) retains the installed version until a newer eligible stable build (e.g., `1.1.0`) is published.

---

## 4. Version & Build Numbering

`CFBundleShortVersionString` holds the human-facing SemVer string (`X.Y.Z` or `X.Y.Z-(alpha|beta|rc).N`), while `CFBundleVersion` is a strictly monotonic integer computed identically in [`SoftwareUpdateManager.swift`](../Sources/IridescenceCore/SoftwareUpdateManager.swift) (`UpdateVersionOrdering`) and [`scripts/updates/common.sh`](../scripts/updates/common.sh):

```text
CFBundleVersion = MAJOR * 1_000_000 + MINOR * 10_000 + PATCH * 100 + STAGE_OFFSET
```

| Stage | `STAGE_OFFSET` | Example Version | `CFBundleVersion` |
|---|---|---|---|
| `alpha.N` (`1..19`) | `N` | `2.6.0-alpha.1` | `2060001` |
| `beta.N` (`1..29`) | `20 + N` | `2.6.0-beta.1` | `2060021` |
| `rc.N` (`1..48`) | `50 + N` | `2.6.0-rc.1` | `2060051` |
| Stable | `99` | `2.6.0` | `2060099` |

### Compatibility with Earlier Releases

Version `2.5.0` previously shipped with `CFBundleVersion = 250`. Under the monotonic scheme, `2.5.0` maps to `2050099` (`> 250`), ensuring any build using this scheme upgrades cleanly from legacy `v2.5.0` and preserves `alpha < beta < rc < stable` ordering across all future versions.

---

## 5. Code Signing & Cryptographic Update Security

### Ad-Hoc Signing Without a Paid Apple Developer Account

- **Empirical finding on macOS 27**: Enabling Hardened Runtime (`codesign --options runtime`) enables **Library Validation**, which requires every non-platform Mach-O binary loaded by the process to share the main executable's Apple **Team ID**. Ad-hoc signatures (`codesign --sign -`) have `TeamIdentifier=not set`, so `dyld` aborts at launch (`EXC_CRASH`, exit 134) when loading `Sparkle.framework` under `--options runtime` unless a real Developer ID certificate is used.
- Consequently:
  - **Without Developer ID (`CODE_SIGN_IDENTITY=-`)**: `scripts/updates/sign-bundle.sh` signs the main app ad-hoc without `--options runtime`, preserving Sparkle 2.11.0's valid ad-hoc signatures on `Sparkle.framework`, `Autoupdate`, `Updater.app`, `Downloader.xpc`, and `Installer.xpc`, and verifies the entire bundle with `codesign --verify --deep --strict`. Real end-to-end Sparkle bundle replacement and LaunchServices relaunch work reliably under this configuration.
  - **With Developer ID (`CODE_SIGN_IDENTITY="Developer ID Application: ..."`)**: `scripts/updates/sign-bundle.sh` signs inside-out (XPCs preserving entitlements → `Autoupdate` → `Updater.app` → `Sparkle.framework` → main `.app`) with `--options runtime --timestamp`.

### Security Limitations Without Developer ID & Notarization

1. **Initial download (Gatekeeper)**: Without Developer ID signing and Apple notarization, macOS Gatekeeper will warn on the initial manual DMG/ZIP download until the user explicitly allows the app once. Do **not** strip quarantine attributes automatically in install scripts.
2. **Same-team verification & Ed25519 key rotation**: Without a Developer ID Team ID, Sparkle cannot fall back to Apple Team ID matching for automatic Ed25519 key rotation. Therefore, Iridescence enforces:
   - `SUVerifyUpdateBeforeExtraction = true`
   - `SURequireSignedFeed = true`
   - `SURequireFeedBundleIdentifier = true`
   - `SUAllowsPackageUpdates = false`
   - `SUAllowsKeyRotationBeforeExtraction = false`
   Protect the Ed25519 private key carefully (see Section 6); rotating it without Developer ID requires users to manually install a new release carrying the new `SUPublicEDKey`.

---

## 6. Ed25519 Key Management, Backup & Recovery

Sparkle's official `generate_keys` tool creates an Ed25519 keypair in your login Keychain:

```bash
# 1. Download/verify Sparkle 2.11.0 CLI tools into /tmp
TOOLS_BIN="$(./scripts/updates/ensure-sparkle-tools.sh)"

# 2. Generate a production Ed25519 keypair in your macOS login Keychain (run ONCE)
"$TOOLS_BIN/generate_keys" --account iridescence-prod

# 3. Print the public key for GitHub Actions secret SPARKLE_PUBLIC_ED_KEY
"$TOOLS_BIN/generate_keys" --account iridescence-prod -p

# 4. Export the private key temporarily for adding to GitHub Actions secret SPARKLE_PRIVATE_ED_KEY
#    and your offline password-manager/hardware backup, then shred/delete the exported file immediately!
"$TOOLS_BIN/generate_keys" --account iridescence-prod -x /tmp/iridescence-prod.ed25519
```

**Security rules**:
- Never commit `.ed25519`, `.key`, or `.p12` files to Git (`.gitignore` excludes them).
- Never pass the private key as a CLI flag (`-s`); `scripts/updates/generate-appcast.sh` passes `SPARKLE_PRIVATE_ED_KEY` exclusively over `stdin` (`--ed-key-file -`).
- Back up both the exported 32-byte base64 seed and the public key in an encrypted password manager / offline vault.
- **Recovery**: Re-import from backup with `"$TOOLS_BIN/generate_keys" --account iridescence-prod -f /path/to/backup.ed25519` or update the `SPARKLE_PRIVATE_ED_KEY` GitHub secret. If the private key is permanently lost without a Developer ID fallback, generate a new keypair, ship a release containing the new `SUPublicEDKey`, and instruct existing users to install that release manually once.

---

## 7. GitHub Actions & Required Secrets

Workflows in `.github/workflows/`:

- **`ci.yml`**: Runs on pushes and PRs with `permissions: contents: read` (no secrets), builds via SwiftPM and `build_app.sh`, runs `swift test`, and validates bundle structure via `scripts/updates/validate-release.sh --mode ci`.
- **`release.yml`**: Runs only through manual `workflow_dispatch` (`dry_run: true` by default) with the [required interactive report](validation.md#release-evidence). Live runs require a version tag. Uses `concurrency: release-publication`, SHA-pinned third-party actions, and two jobs:
  1. `prepare_release` (`permissions: contents: write`): Runs `swift test`, builds DMG + Sparkle ZIP, creates differential `.delta` updates against up to 2 recent non-draft releases, generates and signs `appcast.xml` (assigning `--channel prerelease` for `-alpha`/`-beta`/`-rc` tags while preserving stable history), validates artifacts with `validate-release.sh`, and uploads release assets (when `dry_run` is `false`).
  2. `publish_appcast` (`permissions: pages: write`, `id-token: write`, `needs: prepare_release`): Deploys `appcast.xml` to GitHub Pages **after** release assets are published.

### Manual Steps Before Your First Production Release

1. **Generate & back up production Ed25519 keys** (Section 6).
2. **Add repository secrets** in GitHub → *Settings → Secrets and variables → Actions*:
   - `SPARKLE_PUBLIC_ED_KEY`: Base64 32-byte public key printed by `generate_keys -p`.
   - `SPARKLE_PRIVATE_ED_KEY`: Base64 32-byte private key exported by `generate_keys -x`.
   - *(Optional, if acquired later)*: `MACOS_CERTIFICATE_P12`, `MACOS_CERTIFICATE_PASSWORD`, `MACOS_SIGNING_IDENTITY`, `APPLE_NOTARY_ID`, `APPLE_NOTARY_PASSWORD`, `APPLE_TEAM_ID`.
3. **Enable GitHub Pages** in GitHub → *Settings → Pages*: set **Source** to **GitHub Actions**.
4. **Bootstrap existing users**: Earlier releases (`v2.5.0` and older) do not include Sparkle. Existing users must download and drag the first updater-enabled release into `/Applications` manually once; all subsequent updates can then happen automatically in-app.

---

## 8. Release Runbook (Stable & Pre-release)

1. Test locally first with `swift test --scratch-path /tmp/swift-build` and `./scripts/verify.sh`.
2. Update `CHANGELOG.md` and `build_app.sh` default `APP_VERSION` (if desired for local builds), commit on `main`.
3. Optionally run **GitHub Actions → macOS Release → Run workflow** with `dry_run: true` to verify signing and artifact generation without publishing.
4. Once CI and interactive QA pass on the approved commit, create and push an annotated tag. The tag alone will not deploy anything.
   - **Stable**: `git tag -a v2.6.0 -m "Release v2.6.0" && git push origin v2.6.0`
   - **Pre-release**: `git tag -a v2.6.0-beta.1 -m "Release v2.6.0-beta.1" && git push origin v2.6.0-beta.1`
5. Dispatch **macOS Release** on that exact tag with the interactive report for its commit and `dry_run: false` after publication approval.
6. Verify the GitHub Release assets (`.dmg`, `.zip`, `.delta`, `SHA256SUMS.txt`) and confirm `https://<owner>.github.io/<repo>/appcast.xml` serves the new signed entry.

---

## 9. Local Update Testing Commands

All local tests run in `/tmp/iridescence-update-test` using bundle ID `com.iridecence.pdfreader.updatetesting`, ephemeral test keys, synthetic PDFs, and `127.0.0.1:8080`, without touching `/Applications/` or user workspaces:

```bash
# 1. Prepare 4 UpdateTesting builds (1.0.0, 1.0.1, 1.1.0-beta.1, 1.1.0), test keys, and signed feeds
./scripts/updates/prepare-test-updates.sh

# 2. Run real E2E replacement/relaunch (1.0.0 -> 1.0.1) + offline/HTTP-500/unwritable reliability tests
./scripts/updates/test-updates.sh

# 3. Run stable/pre-release opt-in, opt-out (no downgrade), and beta->stable tests
./scripts/updates/test-prerelease.sh

# 4. Run 7 cryptographic & feed integrity rejection tests
./scripts/updates/test-invalid-signature.sh

# 5. Clean up all temporary test processes, bundles, feeds, and defaults
./scripts/updates/cleanup-test-updates.sh
```

---

## 10. Troubleshooting & Recovery

- **"Updates unavailable." in Settings**: Expected in `Debug` builds, during `XCTest`/Visual QA runs, or in `Release` builds built without `SPARKLE_PUBLIC_ED_KEY`. Check **Window / View → Live Debug Console** (`UPDATES` category) for the exact `UpdateRuntimeConfiguration` reason.
- **Appcast served 404 or stale feed**: Confirm GitHub Pages is configured to deploy from GitHub Actions and that `publish_appcast` completed after `prepare_release`.
- **Signature rejection after re-uploading an asset**: Never edit a `.zip` or `appcast.xml` after running `generate_appcast`; re-run `generate-appcast.sh` (or re-tag a patch version) so both enclosure and feed signatures match.
