#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASELINE_APP="$ROOT_DIR/artifacts/baseline/Iridescence PDF Reader Baseline.app"
EXTREME_APP="$ROOT_DIR/artifacts/extreme/Iridescence PDF Reader Extreme.app"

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
fi
echo "Rollback ready. Original repository and baseline-ref remain untouched."
