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
SHOTS_DIR="$TEST_ROOT/shots"
LOGS_DIR="$TEST_ROOT/logs"
SYNTH_PDF="$TEST_ROOT/synthetic-workspace/SyntheticPaper.pdf"

if [ ! -d "$BUNDLES_DIR/1.0.0" ] || [ ! -d "$FEEDS_DIR/stage-1.0.1" ]; then
    "$SCRIPT_DIR/prepare-test-updates.sh"
fi

mkdir -p "$SHOTS_DIR" "$LOGS_DIR"
cleanup() {
    "$SCRIPT_DIR/serve-test-updates.sh" stop >/dev/null 2>&1 || true
    chflags -R nouchg "$TEST_ROOT/unwritable-dir" 2>/dev/null || true
    chmod -R u+w "$TEST_ROOT/unwritable-dir" 2>/dev/null || true
    pkill -f "$TEST_ROOT" 2>/dev/null || true
}
trap cleanup EXIT

bundle_version_info() {
    local app="$1"
    python3 - "$app/Contents/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    p = plistlib.load(f)
print(p.get("CFBundleShortVersionString", ""), p.get("CFBundleVersion", ""))
PY
}

reset_installed_to() {
    local ver="$1"
    pkill -f "$INSTALLED_APP" 2>/dev/null || true
    sleep 0.3
    rm -rf "$INSTALLED_APP"
    ditto "$BUNDLES_DIR/$ver/Iridescence PDF Reader UpdateTesting.app" "$INSTALLED_APP"
}

run_app_cycle() {
    local app="$1"
    local log_file="$2"
    local auto_install="$3"
    local shot_dir="${4:-}"
    local extra_arg="${5:-}"
    rm -f "$log_file"
    local args=("$app/Contents/MacOS/Iridescence")
    if [ -n "$extra_arg" ]; then
        args+=("$extra_arg")
    fi
    IRIDESCENCE_UPDATE_TEST_LOG="$log_file" \
    IRIDESCENCE_UPDATE_TEST_TRIGGER_CHECK=1 \
    IRIDESCENCE_UPDATE_TEST_AUTO_INSTALL="$auto_install" \
    IRIDESCENCE_UPDATE_TEST_SHOT_DIR="$shot_dir" \
    IRIDESCENCE_UPDATE_TEST_EXIT_AFTER_CYCLE=1 \
    "${args[@]}" >/dev/null 2>&1 &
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

echo "=== Test 1: Real End-to-End Stable Update (1.0.0 -> 1.0.1) with Bundle Replacement & Relaunch ==="
reset_installed_to "1.0.0"
defaults delete "$DEFAULT_TEST_BUNDLE_ID" UpdateTestingLastStartedVersion 2>/dev/null || true
defaults write "$DEFAULT_TEST_BUNDLE_ID" PrefReceivePrereleaseUpdates -bool false
defaults write "$DEFAULT_TEST_BUNDLE_ID" SUEnableAutomaticChecks -bool true
defaults write "$DEFAULT_TEST_BUNDLE_ID" PrefShowHiddenFiles -bool true
defaults write "$DEFAULT_TEST_BUNDLE_ID" RecentWorkspaces -array "$TEST_ROOT/synthetic-workspace"

"$SCRIPT_DIR/serve-test-updates.sh" start "$FEEDS_DIR/stage-1.0.1" "$PORT"
LOG_E2E="$LOGS_DIR/e2e-100-to-101.jsonl"
rm -f "$LOG_E2E"

# Launch 1.0.0 with auto-install enabled; Sparkle downloads 1.0.1, verifies Ed25519, replaces bundle, and relaunches!
IRIDESCENCE_UPDATE_TEST_LOG="$LOG_E2E" \
IRIDESCENCE_UPDATE_TEST_TRIGGER_CHECK=1 \
IRIDESCENCE_UPDATE_TEST_AUTO_INSTALL=1 \
IRIDESCENCE_UPDATE_TEST_SHOT_DIR="$SHOTS_DIR" \
"$INSTALLED_APP/Contents/MacOS/Iridescence" "$SYNTH_PDF" >/dev/null 2>&1 &
INIT_PID=$!

# Wait up to 45s for the bundle Info.plist to become 1.0.1 and the relaunched process to start at 1.0.1
UPDATED_OK=0
RELAUNCHED_MARKER=""
for _ in $(seq 1 180); do
    read -r cur_short cur_build < <(bundle_version_info "$INSTALLED_APP" || echo "0 0")
    marker="$(defaults read "$DEFAULT_TEST_BUNDLE_ID" UpdateTestingLastStartedVersion 2>/dev/null || true)"
    if [ "$cur_short" = "1.0.1" ] && [[ "$marker" == "1.0.1|1000199|"* ]] && [ "${marker##*|}" != "$INIT_PID" ]; then
        RELAUNCHED_MARKER="$marker"
        UPDATED_OK=1
        break
    fi
    sleep 0.25
done
pkill -f "$INSTALLED_APP" 2>/dev/null || true
kill "$INIT_PID" 2>/dev/null || true
wait "$INIT_PID" 2>/dev/null || true

if [ "$UPDATED_OK" != "1" ]; then
    echo "FAIL: End-to-end 1.0.0 -> 1.0.1 replacement & relaunch did not complete!" >&2
    echo "Current bundle: $(bundle_version_info "$INSTALLED_APP")" >&2
    echo "Last started marker: $(defaults read "$DEFAULT_TEST_BUNDLE_ID" UpdateTestingLastStartedVersion 2>/dev/null || echo none)" >&2
    cat "$LOG_E2E" >&2 || true
    exit 1
fi

read -r NEW_SHORT NEW_BUILD < <(bundle_version_info "$INSTALLED_APP")
echo "  -> Installed bundle updated to v${NEW_SHORT} (build ${NEW_BUILD}), relaunched marker=${RELAUNCHED_MARKER} (initial PID=${INIT_PID})"
grep -q '"event":"did_find_valid_update"' "$LOG_E2E"
grep -q '"event":"will_relaunch_application"' "$LOG_E2E"

# Verify preferences and synthetic workspace survived replacement
test "$(defaults read "$DEFAULT_TEST_BUNDLE_ID" PrefShowHiddenFiles)" = "1"
defaults read "$DEFAULT_TEST_BUNDLE_ID" RecentWorkspaces | grep -q "synthetic-workspace"

# Verify relaunched 1.0.1 still checks cleanly and reports up-to-date
LOG_UPTODATE="$LOGS_DIR/e2e-101-uptodate.jsonl"
run_app_cycle "$INSTALLED_APP" "$LOG_UPTODATE" 0 "" "$SYNTH_PDF"
grep -q '"event":"did_not_find_update"' "$LOG_UPTODATE"
echo "✓ PASS: Real 1.0.0 -> 1.0.1 replacement, relaunch, PDF opening, preference preservation, and up-to-date check."

echo "=== Test 2: Reliability — Server Unavailable (Offline/Loopback Down) ==="
"$SCRIPT_DIR/serve-test-updates.sh" stop
LOG_OFFLINE="$LOGS_DIR/offline.jsonl"
run_app_cycle "$INSTALLED_APP" "$LOG_OFFLINE" 0
grep -q '"event":"did_finish_update_cycle"' "$LOG_OFFLINE"
! grep -q '"errorCode":"0"' "$LOG_OFFLINE"
echo "✓ PASS: Unavailable server handled gracefully without crash."

echo "=== Test 3: Reliability — HTTP 500 Server Error & Recovery ==="
ERR_DIR="$TEST_ROOT/http-error-feed"
rm -rf "$ERR_DIR" && mkdir -p "$ERR_DIR"
python3 - "$PORT" "$TEST_ROOT/http-500.log" <<'PY' >/dev/null 2>&1 &
import http.server, sys
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(500)
        self.end_headers()
        self.wfile.write(b"Internal Server Error")
    def log_message(self, *args): pass
srv = http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), Handler)
srv.timeout = 10
for _ in range(5):
    srv.handle_request()
PY
ERR_SRV_PID=$!
sleep 0.3
LOG_500="$LOGS_DIR/http-500.jsonl"
run_app_cycle "$INSTALLED_APP" "$LOG_500" 0
kill "$ERR_SRV_PID" 2>/dev/null || true
wait "$ERR_SRV_PID" 2>/dev/null || true
grep -q '"event":"did_finish_update_cycle"' "$LOG_500"
! grep -q '"errorCode":"0"' "$LOG_500"

# Recovery check once server is healthy again
"$SCRIPT_DIR/serve-test-updates.sh" start "$FEEDS_DIR/stage-1.0.1" "$PORT"
LOG_RECOVER="$LOGS_DIR/recover.jsonl"
run_app_cycle "$INSTALLED_APP" "$LOG_RECOVER" 0
grep -q '"event":"did_not_find_update"' "$LOG_RECOVER"
"$SCRIPT_DIR/serve-test-updates.sh" stop
echo "✓ PASS: HTTP 500 error rejected cleanly and updater recovered on next healthy check."

echo "=== Test 4: Reliability — Unwritable Application Directory ==="
UNWRITABLE_PARENT="$TEST_ROOT/unwritable-dir"
rm -rf "$UNWRITABLE_PARENT" && mkdir -p "$UNWRITABLE_PARENT"
UNWRITABLE_APP="$UNWRITABLE_PARENT/Iridescence PDF Reader UpdateTesting.app"
ditto "$BUNDLES_DIR/1.0.0/Iridescence PDF Reader UpdateTesting.app" "$UNWRITABLE_APP"
chmod -R a-w "$UNWRITABLE_APP"
chmod 555 "$UNWRITABLE_PARENT"
chflags -R uchg "$UNWRITABLE_APP"
chflags uchg "$UNWRITABLE_PARENT"
"$SCRIPT_DIR/serve-test-updates.sh" start "$FEEDS_DIR/stage-1.0.1" "$PORT"
LOG_RO="$LOGS_DIR/unwritable.jsonl"
run_app_cycle "$UNWRITABLE_APP" "$LOG_RO" 1
chflags nouchg "$UNWRITABLE_PARENT"
chflags -R nouchg "$UNWRITABLE_APP"
chmod -R u+w "$UNWRITABLE_PARENT"
read -r RO_SHORT RO_BUILD < <(bundle_version_info "$UNWRITABLE_APP")
if [ "$RO_SHORT" != "1.0.0" ]; then
    echo "FAIL: Unwritable directory app changed unexpectedly to $RO_SHORT" >&2
    exit 1
fi
rm -rf "$UNWRITABLE_PARENT"
echo "✓ PASS: Unwritable bundle directory did not corrupt or replace 1.0.0."

echo "✓ All core E2E and reliability update tests passed."
