#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/updates/common.sh
source "$SCRIPT_DIR/common.sh"

require_cmd curl
require_cmd tar
require_cmd shasum

BIN_DIR="$SPARKLE_TOOLS_DIR/bin"
ARCHIVE_URL="https://github.com/sparkle-project/Sparkle/releases/download/${SPARKLE_VERSION}/Sparkle-${SPARKLE_VERSION}.tar.xz"
ARCHIVE_PATH="$SPARKLE_TOOLS_DIR/Sparkle-${SPARKLE_VERSION}.tar.xz"

if [ -x "$BIN_DIR/generate_keys" ] && [ -x "$BIN_DIR/generate_appcast" ] && [ -x "$BIN_DIR/sign_update" ]; then
    echo "$BIN_DIR"
    exit 0
fi

mkdir -p "$SPARKLE_TOOLS_DIR"
echo "Downloading Sparkle ${SPARKLE_VERSION} tools to ${SPARKLE_TOOLS_DIR}..." >&2
curl -fsSL -o "$ARCHIVE_PATH" "$ARCHIVE_URL"

ACTUAL_SHA="$(shasum -a 256 "$ARCHIVE_PATH" | awk '{print $1}')"
if [ "$ACTUAL_SHA" != "$SPARKLE_ARCHIVE_SHA256" ]; then
    echo "ERROR: SHA-256 mismatch for Sparkle-${SPARKLE_VERSION}.tar.xz (expected $SPARKLE_ARCHIVE_SHA256, got $ACTUAL_SHA)" >&2
    rm -f "$ARCHIVE_PATH"
    exit 1
fi

tar -xJf "$ARCHIVE_PATH" -C "$SPARKLE_TOOLS_DIR"
for tool in generate_keys generate_appcast sign_update BinaryDelta; do
    if [ ! -x "$BIN_DIR/$tool" ]; then
        echo "ERROR: Expected Sparkle tool missing after extraction: $BIN_DIR/$tool" >&2
        exit 1
    fi
done

echo "$BIN_DIR"
