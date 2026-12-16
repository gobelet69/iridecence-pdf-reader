#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/updates/common.sh
source "$SCRIPT_DIR/common.sh"

"$SCRIPT_DIR/serve-test-updates.sh" stop || true

# Terminate only test app processes launched from the isolated test root.
pkill -f "${UPDATE_TEST_ROOT}" 2>/dev/null || true

case "$UPDATE_TEST_ROOT" in
    /tmp/*|/private/tmp/*)
        chflags -R nouchg "$UPDATE_TEST_ROOT" 2>/dev/null || true
        chmod -R u+w "$UPDATE_TEST_ROOT" 2>/dev/null || true
        rm -rf "$UPDATE_TEST_ROOT"
        ;;
    *)
        echo "Refusing to remove non-/tmp UPDATE_TEST_ROOT: $UPDATE_TEST_ROOT" >&2
        exit 1
        ;;
esac

defaults delete "$DEFAULT_TEST_BUNDLE_ID" 2>/dev/null || true
rm -rf "$HOME/Library/Caches/${DEFAULT_TEST_BUNDLE_ID}" \
       "$HOME/Library/Application Support/${DEFAULT_TEST_BUNDLE_ID}" \
       "$HOME/Library/HTTPStorages/${DEFAULT_TEST_BUNDLE_ID}"

echo "Cleaned up isolated update testing artifacts and preferences."
