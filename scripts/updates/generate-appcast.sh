#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/updates/common.sh
source "$SCRIPT_DIR/common.sh"

ARCHIVES_DIR=""
OUTPUT_PATH=""
CHANNEL=""
DOWNLOAD_URL_PREFIX=""
VERSIONS=""
MAXIMUM_VERSIONS="10"
MAXIMUM_DELTAS="5"
KEY_FILE=""
ACCOUNT="ed25519"
EMBED_RELEASE_NOTES=1

while [ $# -gt 0 ]; do
    case "$1" in
        --archives-dir) ARCHIVES_DIR="$2"; shift 2 ;;
        --output) OUTPUT_PATH="$2"; shift 2 ;;
        --channel) CHANNEL="$2"; shift 2 ;;
        --download-url-prefix) DOWNLOAD_URL_PREFIX="$2"; shift 2 ;;
        --versions) VERSIONS="$2"; shift 2 ;;
        --maximum-versions) MAXIMUM_VERSIONS="$2"; shift 2 ;;
        --maximum-deltas) MAXIMUM_DELTAS="$2"; shift 2 ;;
        --key-file) KEY_FILE="$2"; shift 2 ;;
        --account) ACCOUNT="$2"; shift 2 ;;
        --no-embed-release-notes) EMBED_RELEASE_NOTES=0; shift ;;
        *) echo "Unknown argument: $1" >&2; exit 2 ;;
    esac
done

if [ -z "$ARCHIVES_DIR" ] || [ ! -d "$ARCHIVES_DIR" ]; then
    echo "ERROR: --archives-dir <dir> is required and must exist." >&2
    exit 1
fi

BIN_DIR="$("$SCRIPT_DIR/ensure-sparkle-tools.sh")"
GEN_APPCAST="$BIN_DIR/generate_appcast"

ARGS=()
if [ -n "$OUTPUT_PATH" ]; then
    ARGS+=(-o "$OUTPUT_PATH")
fi
if [ -n "$CHANNEL" ]; then
    ARGS+=(--channel "$CHANNEL")
fi
if [ -n "$DOWNLOAD_URL_PREFIX" ]; then
    ARGS+=(--download-url-prefix "$DOWNLOAD_URL_PREFIX")
fi
if [ -n "$VERSIONS" ]; then
    ARGS+=(--versions "$VERSIONS")
fi
ARGS+=(--maximum-versions "$MAXIMUM_VERSIONS")
ARGS+=(--maximum-deltas "$MAXIMUM_DELTAS")
if [ "$EMBED_RELEASE_NOTES" = "1" ]; then
    ARGS+=(--embed-release-notes)
fi

if [ -n "$KEY_FILE" ]; then
    if [ ! -f "$KEY_FILE" ]; then
        echo "ERROR: Key file not found: $KEY_FILE" >&2
        exit 1
    fi
    "$GEN_APPCAST" --ed-key-file "$KEY_FILE" "${ARGS[@]}" "$ARCHIVES_DIR"
elif [ -n "${SPARKLE_PRIVATE_ED_KEY:-}" ]; then
    # Pass private key exclusively over stdin pipe, never as a command-line argument.
    printf '%s\n' "$SPARKLE_PRIVATE_ED_KEY" | "$GEN_APPCAST" --ed-key-file - "${ARGS[@]}" "$ARCHIVES_DIR"
else
    "$GEN_APPCAST" --account "$ACCOUNT" "${ARGS[@]}" "$ARCHIVES_DIR"
fi
