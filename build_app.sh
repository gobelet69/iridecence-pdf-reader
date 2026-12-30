#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"
if [[ "${1:-}" != "--bundle-only" ]]; then
    exec ./scripts/verify.sh "$@"
fi
# shellcheck source=scripts/updates/common.sh
source "$SCRIPT_DIR/scripts/updates/common.sh"

PROFILE="${PROFILE:-release}"
BUILD_DIR="${BUILD_DIR:-/tmp/iridescence-pdf-reader-build}"
APP_VERSION="${APP_VERSION:-3.0.0-beta.3}"
APP_BUILD="${APP_BUILD:-$(semver_to_build_number "$APP_VERSION")}"
CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY:--}"
SPARKLE_PUBLIC_ED_KEY="${SPARKLE_PUBLIC_ED_KEY:-}"
SPARKLE_FEED_URL="${SPARKLE_FEED_URL:-}"
REQUIRE_SPARKLE_PUBLIC_KEY="${REQUIRE_SPARKLE_PUBLIC_KEY:-0}"

PROFILE_LOWER="$(printf '%s' "$PROFILE" | tr '[:upper:]' '[:lower:]')"
case "$PROFILE_LOWER" in
    release)
        XCODE_CONFIG="Release"
        DEFAULT_BUNDLE_ID="$DEFAULT_PROD_BUNDLE_ID"
        DEFAULT_APP_BUNDLE="Iridecence PDF Reader.app"
        ;;
    debug)
        XCODE_CONFIG="Debug"
        DEFAULT_BUNDLE_ID="$DEFAULT_PROD_BUNDLE_ID"
        DEFAULT_APP_BUNDLE="Iridecence PDF Reader.app"
        ;;
    update-testing|updatetesting)
        XCODE_CONFIG="UpdateTesting"
        DEFAULT_BUNDLE_ID="$DEFAULT_TEST_BUNDLE_ID"
        DEFAULT_APP_BUNDLE="Iridescence PDF Reader UpdateTesting.app"
        ;;
    *)
        echo "ERROR: Unsupported PROFILE '$PROFILE' (expected release, debug, or update-testing)." >&2
        exit 1
        ;;
esac

APP_BUNDLE="${APP_BUNDLE:-$DEFAULT_APP_BUNDLE}"
APP_BUNDLE_ID="${APP_BUNDLE_ID:-$DEFAULT_BUNDLE_ID}"

if [ "$XCODE_CONFIG" = "Release" ]; then
    FEED_URL="${SPARKLE_FEED_URL:-$DEFAULT_PROD_FEED_URL}"
    case "$FEED_URL" in
        https://*) ;;
        *)
            echo "ERROR: Release SUFeedURL must use HTTPS (got '$FEED_URL')." >&2
            exit 1
            ;;
    esac
    if printf '%s' "$FEED_URL" | grep -qiE '(localhost|127\.|0\.0\.0\.0|\[::1\]|\.local([:/]|$))'; then
        echo "ERROR: Release SUFeedURL must never reference localhost, loopback, or .local (got '$FEED_URL')." >&2
        exit 1
    fi
    if [ "$REQUIRE_SPARKLE_PUBLIC_KEY" = "1" ] && [ -z "$SPARKLE_PUBLIC_ED_KEY" ]; then
        echo "ERROR: SPARKLE_PUBLIC_ED_KEY is required when REQUIRE_SPARKLE_PUBLIC_KEY=1." >&2
        exit 1
    fi
elif [ "$XCODE_CONFIG" = "UpdateTesting" ]; then
    FEED_URL="${SPARKLE_FEED_URL:-http://127.0.0.1:${UPDATE_TEST_PORT}/appcast.xml}"
    if [ -z "$SPARKLE_PUBLIC_ED_KEY" ]; then
        echo "ERROR: UpdateTesting builds require SPARKLE_PUBLIC_ED_KEY." >&2
        exit 1
    fi
else
    FEED_URL=""
fi

echo "Building native Swift ${XCODE_CONFIG} binary (arm64) via xcodebuild..."
xcodebuild -project "$SCRIPT_DIR/Iridescence.xcodeproj" \
    -target Iridescence \
    -configuration "$XCODE_CONFIG" \
    -clonedSourcePackagesDirPath "$BUILD_DIR/SourcePackages" \
    MODULE_CACHE_DIR="$BUILD_DIR/ModuleCache" \
    ARCHS=arm64 \
    ONLY_ACTIVE_ARCH=YES \
    SYMROOT="$BUILD_DIR" \
    OBJROOT="$BUILD_DIR/Intermediates" \
    build -quiet

BIN_PATH="$BUILD_DIR/${XCODE_CONFIG}/Iridescence"
if [ ! -x "$BIN_PATH" ]; then
    echo "ERROR: Built executable not found at $BIN_PATH" >&2
    exit 1
fi

INDEXER_CONFIG="release"
if [ "$XCODE_CONFIG" = "Debug" ]; then
    INDEXER_CONFIG="debug"
fi
echo "Building IridescenceIndexer helper (${INDEXER_CONFIG}, arm64) via SwiftPM..."
swift build -c "$INDEXER_CONFIG" \
    --package-path "$SCRIPT_DIR" \
    --scratch-path "$BUILD_DIR/spm-indexer" \
    --product IridescenceIndexer

INDEXER_PATH="$BUILD_DIR/spm-indexer/${INDEXER_CONFIG}/IridescenceIndexer"
if [ ! -x "$INDEXER_PATH" ]; then
    echo "ERROR: Built IridescenceIndexer helper not found at $INDEXER_PATH" >&2
    exit 1
fi

SPARKLE_SRC=""
for candidate in \
    "$BUILD_DIR/${XCODE_CONFIG}/Sparkle.framework" \
    "$BUILD_DIR/SourcePackages/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
do
    if [ -d "$candidate" ]; then
        SPARKLE_SRC="$candidate"
        break
    fi
done

if [ -z "$SPARKLE_SRC" ]; then
    echo "ERROR: Could not locate Sparkle.framework in $BUILD_DIR" >&2
    exit 1
fi

echo "Creating App Bundle structure ($APP_BUNDLE)..."
rm -rf "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Frameworks" "$APP_BUNDLE/Contents/Helpers"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Frameworks" "$APP_BUNDLE/Contents/Helpers" "$APP_BUNDLE/Contents/Resources"

echo "Copying native Swift binary ($BIN_PATH)..."
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/Iridescence"
chmod +x "$APP_BUNDLE/Contents/MacOS/Iridescence"

echo "Copying IridescenceIndexer helper ($INDEXER_PATH)..."
cp "$INDEXER_PATH" "$APP_BUNDLE/Contents/Helpers/IridescenceIndexer"
chmod +x "$APP_BUNDLE/Contents/Helpers/IridescenceIndexer"
if [ "$XCODE_CONFIG" != "Debug" ]; then
    strip -x "$APP_BUNDLE/Contents/Helpers/IridescenceIndexer"
fi

if ! otool -l "$APP_BUNDLE/Contents/MacOS/Iridescence" | grep -q '@executable_path/../Frameworks'; then
    echo "Adding @executable_path/../Frameworks rpath..."
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_BUNDLE/Contents/MacOS/Iridescence"
fi

echo "Embedding Sparkle.framework ($SPARKLE_SRC)..."
ditto "$SPARKLE_SRC" "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"

# Icon Composer is available with the macOS 26 SDK and later.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
ASSET_OUTPUT="$(mktemp -d /tmp/iridecence-pdf-reader-assets.XXXXXX)"
trap 'rm -rf "$ASSET_OUTPUT"' EXIT
ASSET_ARGS=("$SCRIPT_DIR/Resources/Appearance.xcassets" --accent-color ReaderAccent)
ICON_NAME=""
if [ "${SDK_VERSION%%.*}" -ge 26 ]; then
    ASSET_ARGS+=("$SCRIPT_DIR/Resources/AppIcon.icon" --app-icon AppIcon)
    ICON_NAME="AppIcon"
fi
xcrun actool "${ASSET_ARGS[@]}" --compile "$ASSET_OUTPUT" --platform macosx \
    --minimum-deployment-target 26.0 --output-partial-info-plist "$ASSET_OUTPUT/partial.plist" \
    --output-format human-readable-text --warnings --errors
test -s "$ASSET_OUTPUT/Assets.car"
cp "$ASSET_OUTPUT/Assets.car" "$APP_BUNDLE/Contents/Resources/"
if [ -n "$ICON_NAME" ]; then
    test -s "$ASSET_OUTPUT/AppIcon.icns"
    cp "$ASSET_OUTPUT/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/"
else
    cp "$SCRIPT_DIR/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

echo "Creating Info.plist (${XCODE_CONFIG}, v${APP_VERSION}, build ${APP_BUILD}, id ${APP_BUNDLE_ID})..."
cat > "$APP_BUNDLE/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>Iridescence</string>
    <key>CFBundleIdentifier</key>
    <string>${APP_BUNDLE_ID}</string>
    <key>CFBundleName</key>
    <string>Iridescence PDF Reader</string>
    <key>CFBundleDisplayName</key>
    <string>Iridescence PDF Reader</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>NSAccentColorName</key>
    <string>ReaderAccent</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>CFBundleURLTypes</key>
    <array><dict>
        <key>CFBundleURLName</key><string>Iridescence Reader document handoff</string>
        <key>CFBundleURLSchemes</key><array><string>iridescence-reader</string></array>
    </dict></array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>PDF Document</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.adobe.pdf</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Folder</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.folder</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

PLIST_PATH="$APP_BUNDLE/Contents/Info.plist"
if [ -n "$ICON_NAME" ]; then
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string $ICON_NAME" "$PLIST_PATH"
fi

if [ "$XCODE_CONFIG" = "Debug" ]; then
    /usr/libexec/PlistBuddy -c "Add :SUEnableAutomaticChecks bool false" "$PLIST_PATH"
else
    /usr/libexec/PlistBuddy -c "Add :SUFeedURL string ${FEED_URL}" "$PLIST_PATH"
    /usr/libexec/PlistBuddy -c "Add :SUEnableAutomaticChecks bool true" "$PLIST_PATH"
    /usr/libexec/PlistBuddy -c "Add :SUScheduledCheckInterval integer 86400" "$PLIST_PATH"
    /usr/libexec/PlistBuddy -c "Add :SUVerifyUpdateBeforeExtraction bool true" "$PLIST_PATH"
    /usr/libexec/PlistBuddy -c "Add :SUAllowsPackageUpdates bool false" "$PLIST_PATH"
    /usr/libexec/PlistBuddy -c "Add :SUAllowsKeyRotationBeforeExtraction bool false" "$PLIST_PATH"
    /usr/libexec/PlistBuddy -c "Add :SURequireSignedFeed bool true" "$PLIST_PATH"
    /usr/libexec/PlistBuddy -c "Add :SURequireFeedBundleIdentifier bool true" "$PLIST_PATH"
    if [ -n "$SPARKLE_PUBLIC_ED_KEY" ]; then
        /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string ${SPARKLE_PUBLIC_ED_KEY}" "$PLIST_PATH"
    fi
    if [ "$XCODE_CONFIG" = "UpdateTesting" ]; then
        /usr/libexec/PlistBuddy -c "Add :NSAppTransportSecurity dict" "$PLIST_PATH"
        /usr/libexec/PlistBuddy -c "Add :NSAppTransportSecurity:NSExceptionDomains dict" "$PLIST_PATH"
        /usr/libexec/PlistBuddy -c "Add :NSAppTransportSecurity:NSExceptionDomains:127.0.0.1 dict" "$PLIST_PATH"
        /usr/libexec/PlistBuddy -c "Add :NSAppTransportSecurity:NSExceptionDomains:127.0.0.1:NSExceptionAllowsInsecureHTTPLoads bool true" "$PLIST_PATH"
    fi
fi

plutil -lint "$PLIST_PATH" >/dev/null

echo "Code signing $APP_BUNDLE (identity=${CODE_SIGN_IDENTITY})..."
"$SCRIPT_DIR/scripts/updates/sign-bundle.sh" --bundle "$APP_BUNDLE" --identity "$CODE_SIGN_IDENTITY"

echo "Done! Built 100% Native Swift '$APP_BUNDLE' (${XCODE_CONFIG} v${APP_VERSION}, build ${APP_BUILD})."
