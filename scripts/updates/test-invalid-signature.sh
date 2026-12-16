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
KEYS_DIR="$TEST_ROOT/keys"
LOGS_DIR="$TEST_ROOT/logs"
TAMPER_DIR="$TEST_ROOT/tampered-feed"

if [ ! -d "$FEEDS_DIR/stage-1.0.1" ]; then
    "$SCRIPT_DIR/prepare-test-updates.sh"
fi

mkdir -p "$LOGS_DIR"
cleanup() {
    "$SCRIPT_DIR/serve-test-updates.sh" stop >/dev/null 2>&1 || true
    pkill -f "$TEST_ROOT" 2>/dev/null || true
    rm -rf "$TAMPER_DIR"
}
trap cleanup EXIT

bundle_short_version() {
    python3 - "$1/Contents/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    print(plistlib.load(f).get("CFBundleShortVersionString", ""))
PY
}

reset_100() {
    pkill -f "$INSTALLED_APP" 2>/dev/null || true
    sleep 0.2
    rm -rf "$INSTALLED_APP"
    ditto "$BUNDLES_DIR/1.0.0/Iridescence PDF Reader UpdateTesting.app" "$INSTALLED_APP"
    defaults write "$DEFAULT_TEST_BUNDLE_ID" PrefReceivePrereleaseUpdates -bool false
}

# Remove any delta files so tests exercise full archive validation unambiguously
prepare_full_only_stage() {
    rm -rf "$TAMPER_DIR"
    mkdir -p "$TAMPER_DIR"
    cp "$FEEDS_DIR/stage-1.0.1/Iridescence-UpdateTesting-1.0.1.zip" "$TAMPER_DIR/"
    "$SCRIPT_DIR/generate-appcast.sh" \
        --archives-dir "$TAMPER_DIR" \
        --key-file "$KEYS_DIR/test.ed25519" \
        --download-url-prefix "http://127.0.0.1:${PORT}/" \
        --maximum-deltas 0 >/dev/null
}

run_expect_reject() {
    local case_name="$1"
    local log_file="$LOGS_DIR/sec-${case_name}.jsonl"
    rm -f "$log_file"
    "$SCRIPT_DIR/serve-test-updates.sh" start "$TAMPER_DIR" "$PORT" >/dev/null
    IRIDESCENCE_UPDATE_TEST_LOG="$log_file" \
    IRIDESCENCE_UPDATE_TEST_TRIGGER_CHECK=1 \
    IRIDESCENCE_UPDATE_TEST_AUTO_INSTALL=1 \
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
    "$SCRIPT_DIR/serve-test-updates.sh" stop >/dev/null

    if [ "$(bundle_short_version "$INSTALLED_APP")" != "1.0.0" ]; then
        echo "FAIL [${case_name}]: Tampered/invalid update was installed!" >&2
        exit 1
    fi
    if [ ! -f "$log_file" ] || ! grep -q '"event":"did_finish_update_cycle"' "$log_file"; then
        echo "FAIL [${case_name}]: Update cycle did not complete cleanly." >&2
        cat "$log_file" >&2 || true
        exit 1
    fi
    if grep -q '"event":"will_relaunch_application"' "$log_file"; then
        echo "FAIL [${case_name}]: Relaunch attempted on rejected update!" >&2
        exit 1
    fi
    echo "✓ PASS [${case_name}]: Rejected safely; installed version remained 1.0.0."
}

reset_100

# 1. Modified archive (flip bytes in zip while keeping original appcast signature)
prepare_full_only_stage
python3 - "$TAMPER_DIR/Iridescence-UpdateTesting-1.0.1.zip" <<'PY'
import sys
p = sys.argv[1]
data = bytearray(open(p, "rb").read())
mid = len(data) // 2
data[mid] ^= 0xFF
data[mid + 1] ^= 0xFF
open(p, "wb").write(data)
PY
run_expect_reject "modified-archive"

# 2. Invalid Ed25519 signature in appcast
prepare_full_only_stage
python3 - "$TAMPER_DIR/appcast.xml" <<'PY'
import re, sys
p = sys.argv[1]
txt = open(p, "r").read()
txt = re.sub(r'sparkle:edSignature="[^"]+"', 'sparkle:edSignature="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=="', txt)
open(p, "w").write(txt)
PY
run_expect_reject "invalid-signature"

# 3. Missing signature in appcast
prepare_full_only_stage
python3 - "$TAMPER_DIR/appcast.xml" <<'PY'
import re, sys
p = sys.argv[1]
txt = open(p, "r").read()
txt = re.sub(r'\s*sparkle:edSignature="[^"]+"', '', txt)
open(p, "w").write(txt)
PY
run_expect_reject "missing-signature"

# 4. Signed with wrong Ed25519 key
rm -rf "$TAMPER_DIR" && mkdir -p "$TAMPER_DIR"
cp "$FEEDS_DIR/stage-1.0.1/Iridescence-UpdateTesting-1.0.1.zip" "$TAMPER_DIR/"
"$SCRIPT_DIR/generate-appcast.sh" \
    --archives-dir "$TAMPER_DIR" \
    --key-file "$KEYS_DIR/wrong.ed25519" \
    --download-url-prefix "http://127.0.0.1:${PORT}/" \
    --maximum-deltas 0 >/dev/null
run_expect_reject "wrong-key"

# 5. Truncated download archive
prepare_full_only_stage
python3 - "$TAMPER_DIR/Iridescence-UpdateTesting-1.0.1.zip" <<'PY'
import sys
p = sys.argv[1]
data = open(p, "rb").read()
open(p, "wb").write(data[:len(data)//3])
PY
run_expect_reject "truncated-archive"

# 6. Malformed XML appcast
prepare_full_only_stage
printf '%s\n' "<rss><channel><item><broken>" > "$TAMPER_DIR/appcast.xml"
run_expect_reject "malformed-appcast"

# 7. Wrong bundle identifier in appcast
prepare_full_only_stage
python3 - "$TAMPER_DIR/appcast.xml" <<'PY'
import sys
p = sys.argv[1]
txt = open(p, "r").read().replace("com.iridecence.pdfreader.updatetesting", "com.attacker.spoofed")
open(p, "w").write(txt)
PY
run_expect_reject "wrong-bundle-identifier"

echo "✓ All 7 cryptographic & feed integrity rejection tests passed."
