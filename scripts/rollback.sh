#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASELINE_APP="$ROOT_DIR/artifacts/baseline/Iridescence PDF Reader Baseline.app"
EXTREME_APP="$ROOT_DIR/artifacts/extreme/Iridescence PDF Reader Extreme.app"
EXTREME2_APP="$ROOT_DIR/artifacts/extreme-v2/Iridescence PDF Reader Extreme II.app"
EXTREME3_APP="$ROOT_DIR/artifacts/extreme-v3/Iridescence PDF Reader Extreme III.app"

echo "=== Iridescence Extreme Rollback Helper ==="
if [ -d "$BASELINE_APP" ]; then
    echo "Untouched baseline bundle verified at: $BASELINE_APP"
else
    echo "Baseline bundle not found; rebuilding from tag baseline-ref..."
    WORKTREE="$(mktemp -d /tmp/iridescence-rollback.XXXXXX)"
    trap 'git -C "$ROOT_DIR" worktree remove --force "$WORKTREE" >/dev/null 2>&1 || rm -rf "$WORKTREE"' EXIT
    git -C "$ROOT_DIR" worktree add --detach "$WORKTREE" baseline-ref
    (cd "$WORKTREE" && BUILD_DIR=/tmp/iridescence-extreme-baseline-build APP_BUNDLE="$BASELINE_APP" ./build_app.sh)
fi

if [ "${1:-}" = "--remove-extreme" ] && [ -d "$EXTREME_APP" ]; then
    rm -rf "$EXTREME_APP"
    echo "Removed experimental app bundle: $EXTREME_APP"
elif [ "${1:-}" = "--remove-extreme2" ] && [ -d "$EXTREME2_APP" ]; then
    rm -rf "$EXTREME2_APP"
    echo "Removed experimental app bundle: $EXTREME2_APP"
elif [ "${1:-}" = "--remove-extreme3" ] && [ -d "$EXTREME3_APP" ]; then
    rm -rf "$EXTREME3_APP"
    echo "Removed experimental app bundle: $EXTREME3_APP"
fi
echo "Rollback ready. Original repository and baseline-ref remain untouched."
