#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/updates/common.sh
source "$SCRIPT_DIR/common.sh"

APP_BUNDLE=""
MODE="release"
APPCAST_PATH=""
EXPECTED_PUBLIC_KEY=""
REQUIRE_PUBLIC_KEY="${REQUIRE_SPARKLE_PUBLIC_KEY:-0}"

while [ $# -gt 0 ]; do
    case "$1" in
        --bundle) APP_BUNDLE="$2"; shift 2 ;;
        --mode) MODE="$2"; shift 2 ;;
        --appcast) APPCAST_PATH="$2"; shift 2 ;;
        --public-key) EXPECTED_PUBLIC_KEY="$2"; shift 2 ;;
        *) echo "Unknown argument: $1" >&2; exit 2 ;;
    esac
done

if [ -z "$APP_BUNDLE" ] || [ ! -d "$APP_BUNDLE" ]; then
    echo "ERROR: --bundle <path> must exist." >&2
    exit 1
fi

PLIST="$APP_BUNDLE/Contents/Info.plist"
EXE="$APP_BUNDLE/Contents/MacOS/Iridescence"
SPARKLE_FW="$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"

echo "Validating bundle: $APP_BUNDLE (mode=$MODE)"
test -f "$PLIST"
test -x "$EXE"
test -d "$SPARKLE_FW"
test -f "$SPARKLE_FW/Versions/B/Sparkle"
test -f "$SPARKLE_FW/Versions/B/Autoupdate"
test -d "$SPARKLE_FW/Versions/B/Updater.app"
test -d "$SPARKLE_FW/Versions/B/XPCServices/Downloader.xpc"
test -d "$SPARKLE_FW/Versions/B/XPCServices/Installer.xpc"

plutil -lint "$PLIST" >/dev/null

if ! otool -l "$EXE" | grep -q '@executable_path/../Frameworks'; then
    echo "ERROR: Missing @executable_path/../Frameworks rpath in $EXE" >&2
    exit 1
fi

if find "$APP_BUNDLE" \( -iname '*.ed25519' -o -iname '*.p12' -o -iname '*private*key*' \) | grep -q .; then
    echo "ERROR: Sensitive key material found inside $APP_BUNDLE!" >&2
    exit 1
fi

codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

python3 - "$PLIST" "$MODE" "$EXPECTED_PUBLIC_KEY" "$REQUIRE_PUBLIC_KEY" <<'PY'
import base64
import plistlib
import sys

plist_path, mode, expected_pub, require_pub = sys.argv[1:5]
with open(plist_path, "rb") as f:
    plist = plistlib.load(f)

min_sys = plist.get("LSMinimumSystemVersion", "")
if not str(min_sys).startswith("26."):
    raise SystemExit(f"ERROR: Expected macOS 26+ LSMinimumSystemVersion, got '{min_sys}'")

bundle_id = plist.get("CFBundleIdentifier", "")
feed_url = plist.get("SUFeedURL", "")
pub_key = plist.get("SUPublicEDKey", "")
ats = plist.get("NSAppTransportSecurity")

def check_ed_key(k):
    raw = base64.b64decode(k, validate=True)
    if len(raw) != 32:
        raise SystemExit(f"ERROR: SUPublicEDKey decoded length is {len(raw)}, expected 32 bytes")

if mode in ("release", "ci"):
    if bundle_id != "com.iridecence.pdfreader":
        raise SystemExit(f"ERROR: Release bundle ID mismatch: {bundle_id}")
    if not feed_url.startswith("https://"):
        raise SystemExit(f"ERROR: Release SUFeedURL must be HTTPS, got '{feed_url}'")
    if any(h in feed_url.lower() for h in ("localhost", "127.", "0.0.0.0", "::1", ".local")):
        raise SystemExit(f"ERROR: Release SUFeedURL must not point to localhost or .local: {feed_url}")
    if ats is not None:
        raise SystemExit(f"ERROR: Release Info.plist must not define NSAppTransportSecurity: {ats}")
    for key in ("SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed", "SURequireFeedBundleIdentifier", "SUEnableAutomaticChecks"):
        if plist.get(key) is not True:
            raise SystemExit(f"ERROR: Expected {key}=true in Release Info.plist")
    for key in ("SUAllowsPackageUpdates", "SUAllowsKeyRotationBeforeExtraction"):
        if plist.get(key) is not False:
            raise SystemExit(f"ERROR: Expected {key}=false in Release Info.plist")
    if pub_key:
        check_ed_key(pub_key)
    elif mode == "release" and require_pub == "1":
        raise SystemExit("ERROR: SUPublicEDKey missing in Release Info.plist")
    if expected_pub and pub_key != expected_pub:
        raise SystemExit("ERROR: SUPublicEDKey does not match expected production key")
elif mode == "update-testing":
    if bundle_id == "com.iridecence.pdfreader":
        raise SystemExit("ERROR: UpdateTesting build must not use production bundle identifier")
    if not feed_url.startswith("http://127.0.0.1:"):
        raise SystemExit(f"ERROR: UpdateTesting SUFeedURL must use 127.0.0.1, got '{feed_url}'")
    if not pub_key:
        raise SystemExit("ERROR: UpdateTesting build must include SUPublicEDKey")
    check_ed_key(pub_key)
    if expected_pub and pub_key != expected_pub:
        raise SystemExit("ERROR: SUPublicEDKey does not match expected testing key")
    if not isinstance(ats, dict) or ats.get("NSAllowsArbitraryLoads") is True:
        raise SystemExit(f"ERROR: UpdateTesting ATS must not set NSAllowsArbitraryLoads=true: {ats}")
else:
    raise SystemExit(f"Unknown validation mode: {mode}")

print(f"Info.plist validation passed (mode={mode}, bundle_id={bundle_id}, version={plist.get('CFBundleShortVersionString')} build={plist.get('CFBundleVersion')})")
PY

if [ -n "$APPCAST_PATH" ]; then
    python3 - "$APPCAST_PATH" "$MODE" <<'PY'
import sys
import xml.etree.ElementTree as ET

path, mode = sys.argv[1:3]
SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
tree = ET.parse(path)
root = tree.getroot()
channel = root.find("channel")
if channel is None:
    raise SystemExit("ERROR: appcast.xml missing <channel>")
items = channel.findall("item")
if not items:
    raise SystemExit("ERROR: appcast.xml contains no <item> entries")

for item in items:
    enc = item.find("enclosure")
    if enc is None:
        raise SystemExit("ERROR: appcast item missing <enclosure>")
    url = enc.attrib.get("url", "")
    ed_sig = enc.attrib.get(f"{{{SPARKLE_NS}}}edSignature", "")
    ver = (item.findtext(f"{{{SPARKLE_NS}}}version") or enc.attrib.get(f"{{{SPARKLE_NS}}}version", "")).strip()
    short_ver = (item.findtext(f"{{{SPARKLE_NS}}}shortVersionString") or enc.attrib.get(f"{{{SPARKLE_NS}}}shortVersionString", "")).strip()
    length = enc.attrib.get("length", "")
    if not url or not ed_sig or not ver or not short_ver or not length:
        raise SystemExit(f"ERROR: appcast item missing required Sparkle metadata (url={url}, ver={ver}, short_ver={short_ver}, enc={enc.attrib})")
    if mode in ("release", "ci"):
        if not url.startswith("https://"):
            raise SystemExit(f"ERROR: Release appcast enclosure URL must be HTTPS: {url}")
        for delta_enc in item.findall(f"./{{{SPARKLE_NS}}}deltas/enclosure"):
            delta_url = delta_enc.attrib.get("url", "")
            if not delta_url.startswith("https://"):
                raise SystemExit(f"ERROR: Release delta URL must be HTTPS: {delta_url}")
        rel_notes = item.findtext(f"{{{SPARKLE_NS}}}releaseNotesLink")
        if rel_notes and not rel_notes.strip().startswith("https://"):
            raise SystemExit(f"ERROR: Release releaseNotesLink must be HTTPS: {rel_notes}")

raw_xml = open(path, "r", encoding="utf-8").read()
if "<!-- sparkle-signatures:" not in raw_xml or "edSignature:" not in raw_xml:
    raise SystemExit("ERROR: appcast.xml is missing embedded Sparkle feed signature")

print(f"Appcast validation passed ({len(items)} items in {path})")
PY
fi

echo "✓ Release validation passed."
