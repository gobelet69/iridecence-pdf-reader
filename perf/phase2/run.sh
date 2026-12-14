#!/bin/bash
set -euo pipefail

suite="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$suite/../.." && pwd)"
mode="${1:-index}"
count="${2:-1}"
revision="${3:-}"
run="$(mktemp -d /tmp/iridescence-reader-benchmark.XXXXXX)"
printf 'Evidence directory %s\n' "$run"
mkdir -p "$run/home" "$run/cache" "$run/shots"
python3 "$suite/fixtures.py" "$run/fixtures"

if [[ -n "$revision" ]]; then
    git -C "$repo" archive "$revision" Sources/IridescenceCore | tar -xf - -C "$run"
    source="$run/Sources/IridescenceCore"
else
    source="$repo/Sources/IridescenceCore"
fi
swiftc -O -whole-module-optimization -swift-version 6 "$suite/Metrics.swift" "$source"/*.swift "$suite/main.swift" -o "$run/ReaderProbe"
export CFFIXED_USER_HOME="$run/home" IRIDESCENCE_QA_CACHE_DIR="$run/cache"
case "$mode" in
    index) argument="$run/legacy.bin" ;;
    geometry) argument="$run/shots" ;;
    *) argument="$count" ;;
esac
"$run/ReaderProbe" "$run/fixtures" "$mode" "$argument" | tee "$run/stages.log"
