#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

VERSION="${1:-3.0.0-beta.3}"
CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY:--}"
APP_NAME="Iridecence PDF Reader.app"
VOL_NAME="Iridescence PDF Reader"
DMG_NAME="Iridescence-PDF-Reader-v${VERSION}-macOS-arm64.dmg"

STAGE_DIR="$(mktemp -d /tmp/iridescence-dmg-stage.XXXXXX)"
trap 'rm -rf "$STAGE_DIR"' EXIT
OUT_DIR="$ROOT_DIR/dist"

echo "=== Packaging ${DMG_NAME} ==="

APP_VERSION="$VERSION" PROFILE=release CODE_SIGN_IDENTITY="$CODE_SIGN_IDENTITY" APP_BUNDLE="$ROOT_DIR/$APP_NAME" ./build_app.sh --release

mkdir -p "$OUT_DIR"

echo "Staging $APP_NAME and /Applications symlink..."
ditto --norsrc --noextattr --noqtn "$APP_NAME" "$STAGE_DIR/$APP_NAME"
xattr -cr "$STAGE_DIR/$APP_NAME"

"$ROOT_DIR/scripts/updates/sign-bundle.sh" --bundle "$STAGE_DIR/$APP_NAME" --identity "$CODE_SIGN_IDENTITY"
ln -s /Applications "$STAGE_DIR/Applications"

echo "Creating DMG at $OUT_DIR/$DMG_NAME..."
rm -f "$OUT_DIR/$DMG_NAME"
hdiutil create \
    -volname "$VOL_NAME" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$OUT_DIR/$DMG_NAME"

rm -rf "$STAGE_DIR"

(cd "$OUT_DIR" && shasum -a 256 "$DMG_NAME" > SHA256SUMS.txt && cat SHA256SUMS.txt)
echo "✓ DMG ready at: $OUT_DIR/$DMG_NAME"
