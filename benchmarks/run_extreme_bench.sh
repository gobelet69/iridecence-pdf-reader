#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STAGE="${1:-baseline}"
FIXTURES="${FIXTURES_DIR:-/tmp/iridescence-extreme-fixtures}"
OUT_DIR="$ROOT_DIR/benchmarks/results/$STAGE"
BUILD_TMP="$(mktemp -d /tmp/iridescence-extreme-bench.XXXXXX)"
trap 'rm -rf "$BUILD_TMP"' EXIT

mkdir -p "$OUT_DIR" "$BUILD_TMP/home" "$BUILD_TMP/cache"

if [ ! -d "$FIXTURES/pdfs" ] || [ ! -d "$FIXTURES/workspace_10000" ]; then
    echo "Generating synthetic Extreme fixtures in $FIXTURES..."
    python3 "$ROOT_DIR/benchmarks/generate_fixtures.py" "$FIXTURES"
fi

echo "Compiling ExtremeBench for stage '$STAGE' (-O -whole-module-optimization)..."
SWIFT_FLAGS=(-O -whole-module-optimization -swift-version 6 -target arm64-apple-macosx26.0 -Xcc -mcpu=apple-m2)
C_OBJS=()
if [ -d "$ROOT_DIR/Sources/IridescenceNativeCore" ]; then
    mkdir -p "$BUILD_TMP/native"
    for cfile in "$ROOT_DIR"/Sources/IridescenceNativeCore/*.c; do
        [ -e "$cfile" ] || continue
        obj="$BUILD_TMP/native/$(basename "$cfile" .c).o"
        clang -O3 -mcpu=apple-m2 -mmacosx-version-min=26.0 -std=c11 -I"$ROOT_DIR/Sources/IridescenceNativeCore/include" -c "$cfile" -o "$obj"
        C_OBJS+=("$obj")
    done
    if [ "$(uname -m)" = "arm64" ]; then
        for sfile in "$ROOT_DIR"/Sources/IridescenceNativeCore/*.s; do
            [ -e "$sfile" ] || continue
            obj="$BUILD_TMP/native/$(basename "$sfile" .s).o"
            clang -mmacosx-version-min=26.0 -c "$sfile" -o "$obj"
            C_OBJS+=("$obj")
        done
    fi
    SWIFT_FLAGS+=(-Xcc -I"$ROOT_DIR/Sources/IridescenceNativeCore/include")
fi

if [ ${#C_OBJS[@]} -gt 0 ]; then
    swiftc "${SWIFT_FLAGS[@]}" "$ROOT_DIR"/Sources/IridescenceCore/*.swift "$ROOT_DIR/benchmarks/ExtremeBench/main.swift" "${C_OBJS[@]}" -o "$BUILD_TMP/ExtremeBench"
else
    swiftc "${SWIFT_FLAGS[@]}" "$ROOT_DIR"/Sources/IridescenceCore/*.swift "$ROOT_DIR/benchmarks/ExtremeBench/main.swift" -o "$BUILD_TMP/ExtremeBench"
fi

export CFFIXED_USER_HOME="$BUILD_TMP/home"
export HOME="$BUILD_TMP/home"
export IRIDESCENCE_QA_CACHE_DIR="$BUILD_TMP/cache"

"$BUILD_TMP/ExtremeBench" "$FIXTURES" "$OUT_DIR/extreme_bench.json" "$OUT_DIR/extreme_bench.csv" "$STAGE"
echo "Done! Saved to $OUT_DIR/extreme_bench.{json,csv}"
