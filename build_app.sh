#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
if [[ "${1:-}" != "--bundle-only" ]]; then
    exec ./scripts/verify.sh "$@"
fi
PROFILE="${PROFILE:-release}"
BUILD_DIR="${BUILD_DIR:-/tmp/iridescence-pdf-reader-build}"

if [ "$PROFILE" = "release" ]; then
    echo "Building native Swift Release binary via xcodebuild..."
    xcodebuild -project Iridescence.xcodeproj \
        -target Iridescence \
        -configuration Release \
        ARCHS=arm64 \
        MODULE_CACHE_DIR="$BUILD_DIR/ModuleCache" \
        ONLY_ACTIVE_ARCH=YES \
        SYMROOT="$BUILD_DIR" \
        OBJROOT="$BUILD_DIR/Intermediates" \
        build -quiet
    BIN_PATH="$BUILD_DIR/Release/Iridescence"
else
    echo "Building native Swift Debug binary via xcodebuild..."
    xcodebuild -project Iridescence.xcodeproj \
        -target Iridescence \
        -configuration Debug \
        ARCHS=arm64 \
        MODULE_CACHE_DIR="$BUILD_DIR/ModuleCache" \
        ONLY_ACTIVE_ARCH=YES \
        SYMROOT="$BUILD_DIR" \
        OBJROOT="$BUILD_DIR/Intermediates" \
        build -quiet
    BIN_PATH="$BUILD_DIR/Debug/Iridescence"
fi

APP_BUNDLE="${APP_BUNDLE:-Iridecence PDF Reader.app}"

echo "Creating App Bundle structure ($APP_BUNDLE)..."
rm -rf "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

echo "Copying native Swift binary ($BIN_PATH)..."
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/Iridescence"
chmod +x "$APP_BUNDLE/Contents/MacOS/Iridescence"

# Icon Composer is available with the macOS 26 SDK and later.
# Older toolchains still package the checked-in default rendition.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
ASSET_OUTPUT="$(mktemp -d /tmp/iridecence-pdf-reader-assets.XXXXXX)"
trap 'rm -rf "$ASSET_OUTPUT"' EXIT
ASSET_ARGS=(Resources/Appearance.xcassets --accent-color ReaderAccent)
ICON_NAME=""
if [ "${SDK_VERSION%%.*}" -ge 26 ]; then
    ASSET_ARGS+=(Resources/AppIcon.icon --app-icon AppIcon)
    ICON_NAME="AppIcon"
fi
xcrun actool "${ASSET_ARGS[@]}" --compile "$ASSET_OUTPUT" --platform macosx \
    --minimum-deployment-target 14.0 --output-partial-info-plist "$ASSET_OUTPUT/partial.plist" \
    --output-format human-readable-text --warnings --errors
test -s "$ASSET_OUTPUT/Assets.car"
cp "$ASSET_OUTPUT/Assets.car" "$APP_BUNDLE/Contents/Resources/"
if [ -n "$ICON_NAME" ]; then
    test -s "$ASSET_OUTPUT/AppIcon.icns"
    cp "$ASSET_OUTPUT/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/"
else
    cp "AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

echo "Creating Info.plist..."
cat > "$APP_BUNDLE/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>Iridescence</string>
    <key>CFBundleIdentifier</key>
    <string>com.iridecence.pdfreader</string>
    <key>CFBundleName</key>
    <string>Iridescence PDF Reader</string>
    <key>CFBundleDisplayName</key>
    <string>Iridescence PDF Reader</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>NSAccentColorName</key>
    <string>ReaderAccent</string>
    <key>CFBundleShortVersionString</key>
    <string>2.5.0</string>
    <key>CFBundleVersion</key>
    <string>250</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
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

if [ -n "$ICON_NAME" ]; then
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string $ICON_NAME" "$APP_BUNDLE/Contents/Info.plist"
fi

echo "Ad-hoc signing $APP_BUNDLE..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "Done! Built 100% Native Swift '$APP_BUNDLE' (v2.5.0)."
