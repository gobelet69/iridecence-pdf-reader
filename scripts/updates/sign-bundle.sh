#!/usr/bin/env bash
set -euo pipefail

# Inside-out code signing for Iridescence PDF Reader + embedded Sparkle 2.11.0.
# Never uses --deep for signing; signs nested helpers/frameworks cleanly before the main bundle.

APP_BUNDLE=""
IDENTITY="-"
RUNTIME_OPTIONS=0

while [ $# -gt 0 ]; do
    case "$1" in
        --bundle)
            APP_BUNDLE="$2"
            shift 2
            ;;
        --identity)
            IDENTITY="$2"
            shift 2
            ;;
        --runtime)
            RUNTIME_OPTIONS=1
            shift
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

if [ -z "$APP_BUNDLE" ] || [ ! -d "$APP_BUNDLE" ]; then
    echo "ERROR: --bundle <path> must point to an existing .app bundle." >&2
    exit 1
fi

SIGN_ARGS=(--force --sign "$IDENTITY")
if [ "$IDENTITY" != "-" ]; then
    SIGN_ARGS+=(--options runtime --timestamp)
elif [ "$RUNTIME_OPTIONS" = "1" ]; then
    SIGN_ARGS+=(--options runtime)
fi

SPARKLE_DIR="$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
if [ -d "$SPARKLE_DIR" ]; then
    # Only re-sign Sparkle internals when using a real certificate or explicit runtime options.
    # Upstream Sparkle 2.11.0 ships with valid ad-hoc signatures on its nested helpers.
    if [ "$IDENTITY" != "-" ] || [ "$RUNTIME_OPTIONS" = "1" ]; then
        VERSION_DIR="$SPARKLE_DIR/Versions/B"
        if [ ! -d "$VERSION_DIR" ]; then
            VERSION_DIR="$SPARKLE_DIR/Versions/Current"
        fi
        for xpc in "$VERSION_DIR/XPCServices/Downloader.xpc" "$VERSION_DIR/XPCServices/Installer.xpc"; do
            if [ -d "$xpc" ]; then
                codesign "${SIGN_ARGS[@]}" --preserve-metadata=entitlements "$xpc"
            fi
        done
        if [ -f "$VERSION_DIR/Autoupdate" ]; then
            codesign "${SIGN_ARGS[@]}" "$VERSION_DIR/Autoupdate"
        fi
        if [ -d "$VERSION_DIR/Updater.app" ]; then
            codesign "${SIGN_ARGS[@]}" "$VERSION_DIR/Updater.app"
        fi
        codesign "${SIGN_ARGS[@]}" "$SPARKLE_DIR"
    fi
fi

HELPERS_DIR="$APP_BUNDLE/Contents/Helpers"
if [ -d "$HELPERS_DIR" ]; then
    while IFS= read -r -d '' helper; do
        codesign "${SIGN_ARGS[@]}" "$helper"
    done < <(find "$HELPERS_DIR" -maxdepth 1 -type f -perm +111 -print0)
fi

codesign "${SIGN_ARGS[@]}" "$APP_BUNDLE"
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
