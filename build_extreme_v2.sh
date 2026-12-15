#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

PROFILE="${PROFILE:-release}"
BUILD_DIR="${BUILD_DIR:-/tmp/iridescence-extreme-v2-build}"
APP_BUNDLE="${APP_BUNDLE:-$ROOT_DIR/artifacts/extreme-v2/Iridescence PDF Reader Extreme II.app}"
EXTREME_BUNDLE_ID="com.iridecence.pdfreader.extreme2"
EXTREME_APP_NAME="Iridescence PDF Reader Extreme II"

mkdir -p "$(dirname "$APP_BUNDLE")"

if [ "$PROFILE" = "release" ]; then
    echo "Building Iridescence PDF Reader Extreme II (Release) via xcodebuild..."
    xcodebuild -project Iridescence.xcodeproj \
        -target Iridescence \
        -configuration Release \
        ARCHS=arm64 \
        ONLY_ACTIVE_ARCH=YES \
        SYMROOT="$BUILD_DIR" \
        OBJROOT="$BUILD_DIR/Intermediates" \
        build -quiet
    BIN_PATH="$BUILD_DIR/Release/Iridescence"
    DSYM_PATH="$BUILD_DIR/Release/Iridescence.dSYM"
else
    echo "Building Iridescence PDF Reader Extreme II (Debug) via xcodebuild..."
    xcodebuild -project Iridescence.xcodeproj \
        -target Iridescence \
        -configuration Debug \
        ARCHS=arm64 \
        ONLY_ACTIVE_ARCH=YES \
        SYMROOT="$BUILD_DIR" \
        OBJROOT="$BUILD_DIR/Intermediates" \
        build -quiet
    BIN_PATH="$BUILD_DIR/Debug/Iridescence"
    DSYM_PATH="$BUILD_DIR/Debug/Iridescence.dSYM"
fi

echo "Packaging Extreme II App Bundle ($APP_BUNDLE)..."
rm -rf "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Helpers"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_BUNDLE/Contents/Helpers"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/Iridescence"
chmod +x "$APP_BUNDLE/Contents/MacOS/Iridescence"

if [ -f "$BUILD_DIR/Release/IridescenceIndexer" ] && [ "$PROFILE" = "release" ]; then
    cp "$BUILD_DIR/Release/IridescenceIndexer" "$APP_BUNDLE/Contents/Helpers/IridescenceIndexer"
elif [ -f "$BUILD_DIR/Debug/IridescenceIndexer" ] && [ "$PROFILE" = "debug" ]; then
    cp "$BUILD_DIR/Debug/IridescenceIndexer" "$APP_BUNDLE/Contents/Helpers/IridescenceIndexer"
elif [ -d "$ROOT_DIR/Sources/IridescenceIndexer" ]; then
    echo "Building IridescenceIndexer helper..."
    HELPER_TMP="$(mktemp -d /tmp/iridescence-helper-build.XXXXXX)"
    HELPER_OBJS=()
    for cfile in "$ROOT_DIR/Sources/IridescenceNativeCore"/*.c; do
        [ -e "$cfile" ] || continue
        obj="$HELPER_TMP/$(basename "$cfile" .c).o"
        clang -O3 -mcpu=apple-m2 -mmacosx-version-min=26.0 -std=c11 -I"$ROOT_DIR/Sources/IridescenceNativeCore/include" -c "$cfile" -o "$obj"
        HELPER_OBJS+=("$obj")
    done
    for sfile in "$ROOT_DIR/Sources/IridescenceNativeCore"/*.s; do
        [ -e "$sfile" ] || continue
        obj="$HELPER_TMP/$(basename "$sfile" .s).o"
        clang -mmacosx-version-min=26.0 -c "$sfile" -o "$obj"
        HELPER_OBJS+=("$obj")
    done
    swiftc -O -whole-module-optimization -swift-version 6 -target arm64-apple-macosx26.0 \
        -Xcc -mcpu=apple-m2 -Xcc "-I$ROOT_DIR/Sources/IridescenceNativeCore/include" \
        -framework PDFKit -framework Foundation -parse-as-library \
        "$ROOT_DIR/Sources/IridescenceIndexer"/*.swift "${HELPER_OBJS[@]}" \
        -o "$APP_BUNDLE/Contents/Helpers/IridescenceIndexer"
    rm -rf "$HELPER_TMP"
fi
if [ -f "$APP_BUNDLE/Contents/Helpers/IridescenceIndexer" ]; then
    chmod +x "$APP_BUNDLE/Contents/Helpers/IridescenceIndexer"
fi

if [ -d "$DSYM_PATH" ]; then
    rm -rf "$ROOT_DIR/artifacts/extreme-v2/Iridescence.dSYM"
    cp -R "$DSYM_PATH" "$ROOT_DIR/artifacts/extreme-v2/Iridescence.dSYM"
fi

SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
ASSET_OUTPUT="$(mktemp -d /tmp/iridescence-extreme-v2-assets.XXXXXX)"
trap 'rm -rf "$ASSET_OUTPUT"' EXIT
ASSET_ARGS=(Resources/Appearance.xcassets --accent-color ReaderAccent)
ICON_NAME=""
if [ "${SDK_VERSION%%.*}" -ge 26 ]; then
    ASSET_ARGS+=(Resources/AppIcon.icon --app-icon AppIcon)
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
    cp "AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>Iridescence</string>
    <key>CFBundleIdentifier</key>
    <string>${EXTREME_BUNDLE_ID}</string>
    <key>CFBundleName</key>
    <string>${EXTREME_APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${EXTREME_APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>NSAccentColorName</key>
    <string>ReaderAccent</string>
    <key>CFBundleShortVersionString</key>
    <string>2.5.0-extreme2</string>
    <key>CFBundleVersion</key>
    <string>251</string>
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
        <key>CFBundleURLName</key><string>Iridescence Reader Extreme II handoff</string>
        <key>CFBundleURLSchemes</key><array><string>iridescence-reader-extreme2</string></array>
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

codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
echo "Done! Built Extreme II bundle at '$APP_BUNDLE' (BundleID: $EXTREME_BUNDLE_ID)"
