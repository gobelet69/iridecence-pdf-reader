#!/usr/bin/env bash
# Shared constants and helpers for Iridescence PDF Reader software update tooling.

SPARKLE_VERSION="2.11.0"
SPARKLE_ARCHIVE_SHA256="34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e"

DEFAULT_PROD_BUNDLE_ID="com.iridecence.pdfreader"
DEFAULT_TEST_BUNDLE_ID="com.iridecence.pdfreader.updatetesting"
DEFAULT_PROD_FEED_URL="https://gobelet69.github.io/iridecence-pdf-reader/appcast.xml"

UPDATE_TEST_PORT="${UPDATE_TEST_PORT:-8080}"
UPDATE_TEST_ROOT="${UPDATE_TEST_ROOT:-/tmp/iridescence-update-test}"
SPARKLE_TOOLS_DIR="${SPARKLE_TOOLS_DIR:-/tmp/iridescence-sparkle-tools-${SPARKLE_VERSION}}"

# Deterministic monotonic CFBundleVersion mapping for SemVer strings.
# Format: MAJOR * 1_000_000 + MINOR * 10_000 + PATCH * 100 + STAGE_OFFSET
#   alpha.N -> N (1..19)
#   beta.N  -> 20 + N (21..49)
#   rc.N    -> 50 + N (51..98)
#   stable  -> 99
semver_to_build_number() {
    local version="${1#v}"
    python3 - "$version" <<'PY'
import re, sys

v = sys.argv[1].strip()
m = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)(?:-(alpha|beta|rc)\.(\d+))?", v)
if not m:
    print(f"Invalid semantic version '{v}' (expected X.Y.Z or X.Y.Z-(alpha|beta|rc).N)", file=sys.stderr)
    sys.exit(1)

major, minor, patch = int(m.group(1)), int(m.group(2)), int(m.group(3))
stage, num = m.group(4), int(m.group(5)) if m.group(5) else 0

if stage is None:
    offset = 99
elif stage == "alpha":
    if not (1 <= num <= 19):
        print(f"alpha prerelease number out of range (1..19): {num}", file=sys.stderr)
        sys.exit(1)
    offset = num
elif stage == "beta":
    if not (1 <= num <= 29):
        print(f"beta prerelease number out of range (1..29): {num}", file=sys.stderr)
        sys.exit(1)
    offset = 20 + num
elif stage == "rc":
    if not (1 <= num <= 48):
        print(f"rc prerelease number out of range (1..48): {num}", file=sys.stderr)
        sys.exit(1)
    offset = 50 + num
else:
    sys.exit(1)

build = major * 1_000_000 + minor * 10_000 + patch * 100 + offset
print(build)
PY
}

is_prerelease_version() {
    local version="${1#v}"
    [[ "$version" =~ -(alpha|beta|rc)\.[0-9]+$ ]]
}

require_cmd() {
    local cmd="$1"
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "ERROR: Required command '$cmd' not found in PATH." >&2
        exit 1
    fi
}
