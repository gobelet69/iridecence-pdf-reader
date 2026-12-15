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
    native_dir="$run/Sources/IridescenceNativeCore"
else
    source="$repo/Sources/IridescenceCore"
    native_dir="$repo/Sources/IridescenceNativeCore"
fi

SWIFT_FLAGS=(-O -whole-module-optimization -swift-version 6)
C_OBJS=()
if [[ -d "$native_dir" ]]; then
    SWIFT_FLAGS=(-O -whole-module-optimization -swift-version 6 -target arm64-apple-macosx26.0 -Xcc -mcpu=apple-m2 -Xcc -I"$native_dir/include")
    mkdir -p "$run/native"
    for cfile in "$native_dir"/*.c; do
        [ -e "$cfile" ] || continue
        obj="$run/native/$(basename "$cfile" .c).o"
        clang -O3 -mcpu=apple-m2 -mmacosx-version-min=26.0 -std=c11 -I"$native_dir/include" -c "$cfile" -o "$obj"
        C_OBJS+=("$obj")
    done
    if [[ "$(uname -m)" = "arm64" ]]; then
        for sfile in "$native_dir"/*.s; do
            [ -e "$sfile" ] || continue
            obj="$run/native/$(basename "$sfile" .s).o"
            clang -mmacosx-version-min=26.0 -c "$sfile" -o "$obj"
            C_OBJS+=("$obj")
        done
    fi
fi

if [ ${#C_OBJS[@]} -gt 0 ]; then
    swiftc "${SWIFT_FLAGS[@]}" "$suite/Metrics.swift" "$source"/*.swift "$suite/main.swift" "${C_OBJS[@]}" -o "$run/ReaderProbe"
else
    swiftc "${SWIFT_FLAGS[@]}" "$suite/Metrics.swift" "$source"/*.swift "$suite/main.swift" -o "$run/ReaderProbe"
fi
export CFFIXED_USER_HOME="$run/home" IRIDESCENCE_QA_CACHE_DIR="$run/cache"
case "$mode" in
    index) argument="$run/legacy.bin" ;;
    geometry) argument="$run/shots" ;;
    *) argument="$count" ;;
esac
"$run/ReaderProbe" "$run/fixtures" "$mode" "$argument" | tee "$run/stages.log"
