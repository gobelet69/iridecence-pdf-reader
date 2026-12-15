#!/usr/bin/env bash
set -euo pipefail

REPO="/Users/theodeville/Projets/Iridescence-Extreme"
OUT_DIR="$REPO/benchmarks/results/phase2/profiles_ae"
mkdir -p "$OUT_DIR"

run_stage() {
    local stage="$1"
    local rev="${2:-}"
    local tmpd
    tmpd="$(mktemp -d /tmp/ir-prof-ae.XXXXXX)"
    mkdir -p "$tmpd/native" "$tmpd/home" "$tmpd/cfhome" "$tmpd/cache"

    local swift_src native_dir=""
    if [[ -n "$rev" ]]; then
        git -C "$REPO" archive "$rev" Sources/IridescenceCore | tar -xf - -C "$tmpd"
        if git -C "$REPO" cat-file -e "$rev:Sources/IridescenceNativeCore/include/iridescence_native.h" 2>/dev/null; then
            git -C "$REPO" archive "$rev" Sources/IridescenceNativeCore | tar -xf - -C "$tmpd"
            native_dir="$tmpd/Sources/IridescenceNativeCore"
        fi
        swift_src="$tmpd/Sources/IridescenceCore"
    else
        swift_src="$REPO/Sources/IridescenceCore"
        native_dir="$REPO/Sources/IridescenceNativeCore"
    fi

    local c_objs=()
    local swift_flags=(-O -whole-module-optimization -swift-version 6 -framework AppKit -framework PDFKit)
    if [[ -n "$native_dir" && -d "$native_dir" ]]; then
        swift_flags+=(-target arm64-apple-macosx26.0 -Xcc -mcpu=apple-m2 -Xcc "-I$native_dir/include")
        for c in "$native_dir"/*.c; do
            [ -e "$c" ] || continue
            local obj="$tmpd/native/$(basename "$c" .c).o"
            clang -O3 -mcpu=apple-m2 -mmacosx-version-min=26.0 -std=c11 -I"$native_dir/include" -c "$c" -o "$obj"
            c_objs+=("$obj")
        done
        for s in "$native_dir"/*.s; do
            [ -e "$s" ] || continue
            local obj="$tmpd/native/$(basename "$s" .s).o"
            clang -mmacosx-version-min=26.0 -c "$s" -o "$obj"
            c_objs+=("$obj")
        done
    fi

    swiftc "${swift_flags[@]}" "$swift_src"/*.swift "$REPO/benchmarks/run_profiles_ae.swift" ${c_objs[@]+"${c_objs[@]}"} -o "$tmpd/ProfilesAE"

    if [[ -z "$rev" && -d "$REPO/Sources/IridescenceIndexer" ]]; then
        swiftc "${swift_flags[@]}" -parse-as-library "$REPO/Sources/IridescenceIndexer"/*.swift ${c_objs[@]+"${c_objs[@]}"} -o "$tmpd/IridescenceIndexer"
        export IRIDESCENCE_INDEXER_PATH="$tmpd/IridescenceIndexer"
    else
        unset IRIDESCENCE_INDEXER_PATH || true
    fi

    CFFIXED_USER_HOME="$tmpd/cfhome" HOME="$tmpd/home" IRIDESCENCE_QA_CACHE_DIR="$tmpd/cache" \
        "$tmpd/ProfilesAE" "$stage" "$OUT_DIR/${stage}.json" | tee -a "$OUT_DIR/summary.log"

    rm -rf "$tmpd"
}

: > "$OUT_DIR/summary.log"
run_stage "original_baseline" "ef4c5da"
run_stage "swift_opt" "2747848"
run_stage "native_c_simd" "65976fe"
run_stage "extreme1" "702ac33"
run_stage "extreme2" ""
