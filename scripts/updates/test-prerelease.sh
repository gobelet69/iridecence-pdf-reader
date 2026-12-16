#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/updates/common.sh
source "$SCRIPT_DIR/common.sh"

PORT="${UPDATE_TEST_PORT}"
TEST_ROOT="${UPDATE_TEST_ROOT}"
INSTALLED_APP="$TEST_ROOT/Applications/Iridescence PDF Reader UpdateTesting.app"
BUNDLES_DIR="$TEST_ROOT/bundles"
FEEDS_DIR="$TEST_ROOT/feeds"
LOGS_DIR="$TEST_ROOT/logs"

if [ ! -d "$FEEDS_DIR/stage-beta" ] || [ ! -d "$FEEDS_DIR/stage-1.1.0" ]; then
    "$SCRIPT_DIR/prepare-test-updates.sh"
fi

mkdir -p "$LOGS_DIR"
cleanup() {
    "$SCRIPT_DIR/serve-test-updates.sh" stop >/dev/null 2>&1 || true
    pkill -f "$TEST_ROOT" 2>/dev/null || true
}
trap cleanup EXIT

bundle_short_version() {
    python3 - "$1/Contents/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    print(plistlib.load(f).get("CFBundleShortVersionString", ""))
PY
}

reset_installed_to() {
    pkill -f "$INSTALLED_APP" 2>/dev/null || true
    sleep 0.3
    rm -rf "$INSTALLED_APP"
    ditto "$BUNDLES_DIR/$1/Iridescence PDF Reader UpdateTesting.app" "$INSTALLED_APP"
}

run_check() {
    local log_file="$1"
    local auto_install="$2"
    rm -f "$log_file"
    IRIDESCENCE_UPDATE_TEST_LOG="$log_file" \
    IRIDESCENCE_UPDATE_TEST_TRIGGER_CHECK=1 \
    IRIDESCENCE_UPDATE_TEST_AUTO_INSTALL="$auto_install" \
    IRIDESCENCE_UPDATE_TEST_EXIT_AFTER_CYCLE=1 \
    "$INSTALLED_APP/Contents/MacOS/Iridescence" >/dev/null 2>&1 &
    local pid=$!
    for _ in $(seq 1 120); do
        if ! kill -0 "$pid" 2>/dev/null; then
            break
        fi
        sleep 0.25
    done
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
}

wait_for_replacement() {
    local expected_ver="$1"
    local log_file="$2"
    local expected_build
    expected_build="$(semver_to_build_number "$expected_ver")"
    rm -f "$log_file"
    defaults delete "$DEFAULT_TEST_BUNDLE_ID" UpdateTestingLastStartedVersion 2>/dev/null || true
    IRIDESCENCE_UPDATE_TEST_LOG="$log_file" \
    IRIDESCENCE_UPDATE_TEST_TRIGGER_CHECK=1 \
    IRIDESCENCE_UPDATE_TEST_AUTO_INSTALL=1 \
    "$INSTALLED_APP/Contents/MacOS/Iridescence" >/dev/null 2>&1 &
    local pid=$!
    local ok=0
    for _ in $(seq 1 180); do
        local marker
        marker="$(defaults read "$DEFAULT_TEST_BUNDLE_ID" UpdateTestingLastStartedVersion 2>/dev/null || true)"
        if [ "$(bundle_short_version "$INSTALLED_APP")" = "$expected_ver" ] \
           && [[ "$marker" == "${expected_ver}|${expected_build}|"* ]] \
           && [ "${marker##*|}" != "$pid" ]; then
            echo "  -> Replaced & relaunched into ${expected_ver} (marker=${marker}, initial PID=${pid})"
            ok=1
            break
        fi
        sleep 0.25
    done
    pkill -f "$INSTALLED_APP" 2>/dev/null || true
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    if [ "$ok" != "1" ]; then
        echo "FAIL: Expected update to $expected_ver, current=$(bundle_short_version "$INSTALLED_APP"), marker=$(defaults read "$DEFAULT_TEST_BUNDLE_ID" UpdateTestingLastStartedVersion 2>/dev/null || echo none)" >&2
        cat "$log_file" >&2 || true
        exit 1
    fi
}

echo "=== Pre-release Test 1: Stable user (1.0.1) ignores 1.1.0-beta.1 ==="
reset_installed_to "1.0.1"
defaults write "$DEFAULT_TEST_BUNDLE_ID" PrefReceivePrereleaseUpdates -bool false
"$SCRIPT_DIR/serve-test-updates.sh" start "$FEEDS_DIR/stage-beta" "$PORT"
run_check "$LOGS_DIR/pre-stable-ignores-beta.jsonl" 0
grep -q '"event":"did_not_find_update"' "$LOGS_DIR/pre-stable-ignores-beta.jsonl"
test "$(bundle_short_version "$INSTALLED_APP")" = "1.0.1"
echo "✓ PASS: Stable channel ignored 1.1.0-beta.1."

echo "=== Pre-release Test 2: Opt-in updates 1.0.1 -> 1.1.0-beta.1 ==="
defaults write "$DEFAULT_TEST_BUNDLE_ID" PrefReceivePrereleaseUpdates -bool true
wait_for_replacement "1.1.0-beta.1" "$LOGS_DIR/pre-101-to-beta.jsonl"
test "$(bundle_short_version "$INSTALLED_APP")" = "1.1.0-beta.1"
echo "✓ PASS: Opt-in updated 1.0.1 -> 1.1.0-beta.1 and relaunched."

echo "=== Pre-release Test 3: Opt-out while on 1.1.0-beta.1 does NOT downgrade ==="
defaults write "$DEFAULT_TEST_BUNDLE_ID" PrefReceivePrereleaseUpdates -bool false
run_check "$LOGS_DIR/pre-optout-no-downgrade.jsonl" 0
grep -q '"event":"did_not_find_update"' "$LOGS_DIR/pre-optout-no-downgrade.jsonl"
test "$(bundle_short_version "$INSTALLED_APP")" = "1.1.0-beta.1"
echo "✓ PASS: Opting out retained 1.1.0-beta.1 without downgrade."

echo "=== Pre-release Test 4: Opted-out user on 1.1.0-beta.1 receives stable 1.1.0 ==="
"$SCRIPT_DIR/serve-test-updates.sh" start "$FEEDS_DIR/stage-1.1.0" "$PORT"
wait_for_replacement "1.1.0" "$LOGS_DIR/pre-beta-to-110.jsonl"
test "$(bundle_short_version "$INSTALLED_APP")" = "1.1.0"
echo "✓ PASS: Pre-release 1.1.0-beta.1 transitioned cleanly to stable 1.1.0."
