#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=scripts/updates/common.sh
source "$SCRIPT_DIR/common.sh"

require_cmd ditto
require_cmd swift
require_cmd python3

PORT="${UPDATE_TEST_PORT}"
TEST_ROOT="${UPDATE_TEST_ROOT}"
KEYS_DIR="$TEST_ROOT/keys"
BUILD_DIR="$TEST_ROOT/build"
BUNDLES_DIR="$TEST_ROOT/bundles"
FEEDS_DIR="$TEST_ROOT/feeds"
APPS_DIR="$TEST_ROOT/Applications"
INSTALLED_APP="$APPS_DIR/Iridescence PDF Reader UpdateTesting.app"
SYNTH_WS="$TEST_ROOT/synthetic-workspace"
FEED_URL="http://127.0.0.1:${PORT}/appcast.xml"
URL_PREFIX="http://127.0.0.1:${PORT}/"

echo "=== Preparing isolated local update testing environment ($TEST_ROOT) ==="
"$SCRIPT_DIR/ensure-sparkle-tools.sh" >/dev/null

rm -rf "$FEEDS_DIR" "$APPS_DIR" "$SYNTH_WS"
mkdir -p "$KEYS_DIR" "$BUILD_DIR" "$BUNDLES_DIR" "$FEEDS_DIR" "$APPS_DIR" "$SYNTH_WS"
chmod 700 "$KEYS_DIR"

PRIV_KEY_FILE="$KEYS_DIR/test.ed25519"
PUB_KEY_FILE="$KEYS_DIR/test.pub"
WRONG_PRIV_KEY_FILE="$KEYS_DIR/wrong.ed25519"
WRONG_PUB_KEY_FILE="$KEYS_DIR/wrong.pub"

generate_isolated_keypair() {
    local priv_out="$1"
    local pub_out="$2"
    local tmp_lines
    tmp_lines="$(swift -e 'import CryptoKit; import Foundation; let k = Curve25519.Signing.PrivateKey(); print(k.rawRepresentation.base64EncodedString()); print(k.publicKey.rawRepresentation.base64EncodedString())')"
    printf '%s\n' "$tmp_lines" | head -n 1 > "$priv_out"
    printf '%s\n' "$tmp_lines" | tail -n 1 > "$pub_out"
    chmod 600 "$priv_out"
    chmod 644 "$pub_out"
}

if [ ! -f "$PRIV_KEY_FILE" ] || [ ! -f "$PUB_KEY_FILE" ]; then
    echo "Generating isolated Ed25519 testing keypair..."
    generate_isolated_keypair "$PRIV_KEY_FILE" "$PUB_KEY_FILE"
fi
if [ ! -f "$WRONG_PRIV_KEY_FILE" ] || [ ! -f "$WRONG_PUB_KEY_FILE" ]; then
    generate_isolated_keypair "$WRONG_PRIV_KEY_FILE" "$WRONG_PUB_KEY_FILE"
fi

TEST_PUB_KEY="$(cat "$PUB_KEY_FILE")"

build_test_version() {
    local ver="$1"
    local out_dir="$BUNDLES_DIR/$ver"
    local bundle="$out_dir/Iridescence PDF Reader UpdateTesting.app"
    rm -rf "$out_dir"
    mkdir -p "$out_dir"
    PROFILE=update-testing \
    BUILD_DIR="$BUILD_DIR" \
    APP_VERSION="$ver" \
    APP_BUNDLE="$bundle" \
    APP_BUNDLE_ID="$DEFAULT_TEST_BUNDLE_ID" \
    SPARKLE_FEED_URL="$FEED_URL" \
    SPARKLE_PUBLIC_ED_KEY="$TEST_PUB_KEY" \
    "$ROOT_DIR/build_app.sh" --bundle-only
    "$SCRIPT_DIR/validate-release.sh" --bundle "$bundle" --mode update-testing --public-key "$TEST_PUB_KEY" >/dev/null
}

for ver in 1.0.0 1.0.1 1.1.0-beta.1 1.1.0; do
    build_test_version "$ver"
done

package_zip() {
    local ver="$1"
    local dest_dir="$2"
    local notes="$3"
    local bundle="$BUNDLES_DIR/$ver/Iridescence PDF Reader UpdateTesting.app"
    local zip_name="Iridescence-UpdateTesting-${ver}.zip"
    ditto -c -k --sequesterRsrc --keepParent "$bundle" "$dest_dir/$zip_name"
    printf '%b\n' "$notes" > "$dest_dir/Iridescence-UpdateTesting-${ver}.md"
}

# Stage 1: Stable 1.0.1 (with 1.0.0 base so delta is also generated)
STAGE_101="$FEEDS_DIR/stage-1.0.1"
mkdir -p "$STAGE_101"
package_zip "1.0.0" "$STAGE_101" "## 1.0.0\nInitial synthetic test build."
package_zip "1.0.1" "$STAGE_101" "## 1.0.1\n- Stable maintenance update for local verification.\n- Preserves preferences and workspaces."
"$SCRIPT_DIR/generate-appcast.sh" \
    --archives-dir "$STAGE_101" \
    --key-file "$PRIV_KEY_FILE" \
    --download-url-prefix "$URL_PREFIX" \
    --maximum-versions 5 \
    --maximum-deltas 5
"$SCRIPT_DIR/validate-release.sh" --bundle "$BUNDLES_DIR/1.0.1/Iridescence PDF Reader UpdateTesting.app" --mode update-testing --appcast "$STAGE_101/appcast.xml" >/dev/null

# Stage 2: Add 1.1.0-beta.1 on prerelease channel while keeping 1.0.1 on default stable channel
STAGE_BETA="$FEEDS_DIR/stage-beta"
mkdir -p "$STAGE_BETA"
cp -R "$STAGE_101/"* "$STAGE_BETA/"
package_zip "1.1.0-beta.1" "$STAGE_BETA" "## 1.1.0-beta.1 (Pre-release)\n- Early access preview build on the prerelease channel."
BETA_BUILD="$(semver_to_build_number 1.1.0-beta.1)"
"$SCRIPT_DIR/generate-appcast.sh" \
    --archives-dir "$STAGE_BETA" \
    --key-file "$PRIV_KEY_FILE" \
    --channel prerelease \
    --versions "$BETA_BUILD" \
    --download-url-prefix "$URL_PREFIX" \
    --maximum-versions 5 \
    --maximum-deltas 5

# Stage 3: Add stable 1.1.0 on default channel alongside 1.1.0-beta.1
STAGE_110="$FEEDS_DIR/stage-1.1.0"
mkdir -p "$STAGE_110"
cp -R "$STAGE_BETA/"* "$STAGE_110/"
package_zip "1.1.0" "$STAGE_110" "## 1.1.0\n- Official stable release superseding 1.1.0-beta.1."
STABLE_110_BUILD="$(semver_to_build_number 1.1.0)"
"$SCRIPT_DIR/generate-appcast.sh" \
    --archives-dir "$STAGE_110" \
    --key-file "$PRIV_KEY_FILE" \
    --versions "$STABLE_110_BUILD" \
    --download-url-prefix "$URL_PREFIX" \
    --maximum-versions 5 \
    --maximum-deltas 5

# Install initial 1.0.0 build into isolated test Applications directory
ditto "$BUNDLES_DIR/1.0.0/Iridescence PDF Reader UpdateTesting.app" "$INSTALLED_APP"

# Generate synthetic PDF fixture in isolated workspace
swift - "$SYNTH_WS/SyntheticPaper.pdf" <<'SWIFT'
import AppKit
import PDFKit
let out = CommandLine.arguments[1]
let data = NSMutableData()
var box = CGRect(x: 0, y: 0, width: 612, height: 792)
let consumer = CGDataConsumer(data: data as CFMutableData)!
let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)!
ctx.beginPDFPage(nil)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
NSString(string: "Iridescence Synthetic Update Test PDF").draw(at: NSPoint(x: 72, y: 700), withAttributes: [.font: NSFont.systemFont(ofSize: 18)])
NSGraphicsContext.restoreGraphicsState()
ctx.endPDFPage()
ctx.closePDF()
data.write(toFile: out, atomically: true)
SWIFT

# Seed isolated defaults for com.iridecence.pdfreader.updatetesting
defaults delete "$DEFAULT_TEST_BUNDLE_ID" 2>/dev/null || true
defaults write "$DEFAULT_TEST_BUNDLE_ID" PrefShowHiddenFiles -bool true
defaults write "$DEFAULT_TEST_BUNDLE_ID" PrefRestoreSession -bool true
defaults write "$DEFAULT_TEST_BUNDLE_ID" PrefReceivePrereleaseUpdates -bool false
defaults write "$DEFAULT_TEST_BUNDLE_ID" SUEnableAutomaticChecks -bool true
defaults write "$DEFAULT_TEST_BUNDLE_ID" RecentWorkspaces -array "$SYNTH_WS"
defaults write "$DEFAULT_TEST_BUNDLE_ID" RecentFiles -array "$SYNTH_WS/SyntheticPaper.pdf"

echo "✓ Local update test environment prepared:"
echo "  Installed app : $INSTALLED_APP (1.0.0 build $(semver_to_build_number 1.0.0))"
echo "  Feeds         : $FEEDS_DIR/{stage-1.0.1,stage-beta,stage-1.1.0}"
echo "  Synthetic PDF : $SYNTH_WS/SyntheticPaper.pdf"
