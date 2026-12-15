#!/bin/bash
set -euo pipefail

REPO="/Users/theodeville/Projets/Iridescence-Extreme"
WS_DIR="${1:-/tmp/iridescence-phase2-heavy-ws}"
SCHEDULE="${2:-fast}" # fast (5s, 15s) or full (5s..120s)
STAGE="${3:-worktree}"
REV="${4:-}" # empty = current worktree

BUILD_DIR=$(mktemp -d /tmp/iridescence-mem-probe.XXXXXX)
CACHE_DIR="$BUILD_DIR/cache"
LOG_DIR="$REPO/benchmarks/results/mem_lifecycle_${STAGE}"
mkdir -p "$BUILD_DIR/native" "$CACHE_DIR" "$LOG_DIR"

if [[ -n "$REV" ]]; then
    git -C "$REPO" archive "$REV" Sources/IridescenceCore | tar -xf - -C "$BUILD_DIR"
    if git -C "$REPO" cat-file -e "$REV:Sources/IridescenceNativeCore/include/iridescence_native.h" 2>/dev/null; then
        git -C "$REPO" archive "$REV" Sources/IridescenceNativeCore | tar -xf - -C "$BUILD_DIR"
        NATIVE_DIR="$BUILD_DIR/Sources/IridescenceNativeCore"
    else
        NATIVE_DIR=""
    fi
    SWIFT_SRC="$BUILD_DIR/Sources/IridescenceCore"
else
    SWIFT_SRC="$REPO/Sources/IridescenceCore"
    NATIVE_DIR="$REPO/Sources/IridescenceNativeCore"
fi

C_OBJS=()
SWIFT_FLAGS=(-O -whole-module-optimization -swift-version 6 -framework AppKit -framework PDFKit)
if [[ -n "$NATIVE_DIR" && -d "$NATIVE_DIR" ]]; then
    SWIFT_FLAGS+=(-target arm64-apple-macosx26.0 -Xcc -mcpu=apple-m2 -Xcc "-I$NATIVE_DIR/include")
    for cfile in "$NATIVE_DIR"/*.c; do
        [ -e "$cfile" ] || continue
        obj="$BUILD_DIR/native/$(basename "$cfile" .c).o"
        clang -O3 -mcpu=apple-m2 -mmacosx-version-min=26.0 -std=c11 -I"$NATIVE_DIR/include" -c "$cfile" -o "$obj"
        C_OBJS+=("$obj")
    done
    for sfile in "$NATIVE_DIR"/*.s; do
        [ -e "$sfile" ] || continue
        obj="$BUILD_DIR/native/$(basename "$sfile" .s).o"
        clang -mmacosx-version-min=26.0 -c "$sfile" -o "$obj"
        C_OBJS+=("$obj")
    done
fi

swiftc "${SWIFT_FLAGS[@]}" "$SWIFT_SRC"/*.swift "$REPO/benchmarks/mem_lifecycle_probe.swift" ${C_OBJS[@]+"${C_OBJS[@]}"} -o "$BUILD_DIR/MemProbe"

if [[ -z "$REV" && -d "$REPO/Sources/IridescenceIndexer" ]]; then
    swiftc "${SWIFT_FLAGS[@]}" -parse-as-library "$REPO/Sources/IridescenceIndexer"/*.swift ${C_OBJS[@]+"${C_OBJS[@]}"} -o "$BUILD_DIR/IridescenceIndexer"
    export IRIDESCENCE_INDEXER_PATH="$BUILD_DIR/IridescenceIndexer"
fi

export CFFIXED_USER_HOME="$BUILD_DIR/cfhome"
export HOME="$BUILD_DIR/home"
export IRIDESCENCE_QA_CACHE_DIR="$CACHE_DIR"
mkdir -p "$CFFIXED_USER_HOME" "$HOME"

"$BUILD_DIR/MemProbe" "$WS_DIR" "$CACHE_DIR" "$LOG_DIR" "$STAGE" "$SCHEDULE" | tee "$LOG_DIR/probe.log"
rm -rf "$BUILD_DIR"
