#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STAGE="${1:-extreme-v3}"
FIXTURES="${FIXTURES_DIR:-/tmp/iridescence-extreme-fixtures}"
OUT_DIR="$ROOT_DIR/benchmarks/results/$STAGE"
BUILD_TMP="$(mktemp -d /tmp/iridescence-extreme-bench-p3.XXXXXX)"
trap 'rm -rf "$BUILD_TMP"' EXIT

mkdir -p "$OUT_DIR" "$BUILD_TMP/home" "$BUILD_TMP/cache"

if [ ! -d "$FIXTURES/pdfs" ] || [ ! -d "$FIXTURES/workspace_10000" ]; then
    python3 "$ROOT_DIR/benchmarks/generate_fixtures.py" "$FIXTURES"
fi

echo "Compiling ExtremeBench for stage '$STAGE' (-O -whole-module-optimization -mcpu=apple-m1)..."
SWIFT_FLAGS=(-O -whole-module-optimization -swift-version 6 -target arm64-apple-macosx26.0 -Xcc -mcpu=apple-m1 -framework IOKit -framework Metal -framework CoreVideo)
C_OBJS=()
mkdir -p "$BUILD_TMP/native"
for cfile in "$ROOT_DIR"/Sources/IridescenceNativeCore/*.c; do
    [ -e "$cfile" ] || continue
    obj="$BUILD_TMP/native/$(basename "$cfile" .c).o"
    clang -O3 -mcpu=apple-m1 -mmacosx-version-min=26.0 -std=c11 -I"$ROOT_DIR/Sources/IridescenceNativeCore/include" -c "$cfile" -o "$obj"
    C_OBJS+=("$obj")
done
for sfile in "$ROOT_DIR"/Sources/IridescenceNativeCore/*.s; do
    [ -e "$sfile" ] || continue
    obj="$BUILD_TMP/native/$(basename "$sfile" .s).o"
    clang -mmacosx-version-min=26.0 -c "$sfile" -o "$obj"
    C_OBJS+=("$obj")
done
SWIFT_FLAGS+=(-Xcc -I"$ROOT_DIR/Sources/IridescenceNativeCore/include")

swiftc "${SWIFT_FLAGS[@]}" "$ROOT_DIR"/Sources/IridescenceCore/*.swift "$ROOT_DIR/benchmarks/ExtremeBench/main.swift" "${C_OBJS[@]}" -o "$BUILD_TMP/ExtremeBench"

export IRIDESCENCE_INDEXER_PATH="$ROOT_DIR/artifacts/extreme-v3/Iridescence PDF Reader Extreme III.app/Contents/Helpers/IridescenceIndexer"
export CFFIXED_USER_HOME="$BUILD_TMP/home"
export HOME="$BUILD_TMP/home"
export IRIDESCENCE_QA_CACHE_DIR="$BUILD_TMP/cache"

"$BUILD_TMP/ExtremeBench" "$FIXTURES" "$OUT_DIR/extreme_bench.json" "$OUT_DIR/extreme_bench.csv" "$STAGE"
echo "Done! Saved to $OUT_DIR/extreme_bench.{json,csv}"
