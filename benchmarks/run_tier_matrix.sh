#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="$ROOT_DIR/benchmarks/results/tiers"
FIXTURES="${FIXTURES_DIR:-/tmp/iridescence-extreme-fixtures}"
TMP_DIR="$(mktemp -d /tmp/iridescence-tiers.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

mkdir -p "$OUT_DIR" "$TMP_DIR/home" "$TMP_DIR/cache"

# Build & run Lock microbenchmark (macOS 15+ Synchronization.Mutex vs NSLock vs os_unfair_lock)
swiftc -O -target arm64-apple-macosx26.0 -swift-version 6 "$ROOT_DIR/benchmarks/mutex_bench.swift" -o "$TMP_DIR/mutex_bench"
"$TMP_DIR/mutex_bench" | tee "$OUT_DIR/mutex_vs_nslock.txt"

CSV="$OUT_DIR/tier_comparison.csv"
echo "tier,deployment_target,arch,c_flags,swift_opt,lto,binary_bytes,text_bytes,data_bytes,build_sec,search_ascii_5k_ms,search_miss_5k_ms,fs_scan_10k_ms,warm_reload_1k_ms,ocr_ms" > "$CSV"

run_tier() {
    local tier="$1"
    local deploy="$2"
    local cflags="$3"
    local swiftopt="$4"
    local lto="$5"
    local extra_xcc="$6"

    echo "=== Running Tier: $tier (macOS $deploy, $swiftopt, lto=$lto) ==="
    local build_dir="$TMP_DIR/xcode_$tier"
    local bench_bin="$TMP_DIR/bench_$tier"

    local bt0 bt1 build_sec
    bt0=$(python3 -c 'import time; print(time.perf_counter())')
    xcodebuild -project "$ROOT_DIR/Iridescence.xcodeproj" \
        -target Iridescence \
        -configuration Release \
        ARCHS=arm64 \
        ONLY_ACTIVE_ARCH=YES \
        MACOSX_DEPLOYMENT_TARGET="$deploy" \
        SWIFT_OPTIMIZATION_LEVEL="$swiftopt" \
        LLVM_LTO="$lto" \
        DEAD_CODE_STRIPPING=YES \
        OTHER_CFLAGS="$cflags" \
        SYMROOT="$build_dir" \
        OBJROOT="$build_dir/Intermediates" \
        build -quiet
    bt1=$(python3 -c 'import time; print(time.perf_counter())')
    build_sec=$(python3 -c "print(f'{($bt1 - $bt0):.3f}')")

    local app_bin="$build_dir/Release/Iridescence"
    local bin_bytes text_bytes data_bytes
    bin_bytes=$(stat -f%z "$app_bin")
    text_bytes=$(size -m "$app_bin" | awk '/Segment __TEXT:/ {print $3}')
    data_bytes=$(size -m "$app_bin" | awk '/Segment __DATA:/ {print $3}')

    # Compile ExtremeBench with exact tier flags
    mkdir -p "$TMP_DIR/objs_$tier"
    local c_objs=()
    for cfile in "$ROOT_DIR"/Sources/IridescenceNativeCore/*.c; do
        local obj="$TMP_DIR/objs_$tier/$(basename "$cfile" .c).o"
        clang $cflags -std=c11 -mmacosx-version-min="$deploy" -I"$ROOT_DIR/Sources/IridescenceNativeCore/include" -c "$cfile" -o "$obj"
        c_objs+=("$obj")
    done
    for sfile in "$ROOT_DIR"/Sources/IridescenceNativeCore/*.s; do
        local obj="$TMP_DIR/objs_$tier/$(basename "$sfile" .s).o"
        clang -mmacosx-version-min="$deploy" -c "$sfile" -o "$obj"
        c_objs+=("$obj")
    done

    local swift_flags=($swiftopt -whole-module-optimization -swift-version 6 -target "arm64-apple-macosx$deploy" -Xcc -I"$ROOT_DIR/Sources/IridescenceNativeCore/include")
    if [ -n "$extra_xcc" ]; then
        swift_flags+=($extra_xcc)
    fi
    swiftc "${swift_flags[@]}" "$ROOT_DIR"/Sources/IridescenceCore/*.swift "$ROOT_DIR/benchmarks/ExtremeBench/main.swift" "${c_objs[@]}" -o "$bench_bin"

    export CFFIXED_USER_HOME="$TMP_DIR/home"
    export HOME="$TMP_DIR/home"
    export IRIDESCENCE_QA_CACHE_DIR="$TMP_DIR/cache"
    "$bench_bin" "$FIXTURES" "$OUT_DIR/bench_${tier}.json" "$OUT_DIR/bench_${tier}.csv" "$tier"

    local row_vals
    row_vals=$(python3 - "$OUT_DIR/bench_${tier}.csv" <<'PY'
import csv, sys
m = {}
with open(sys.argv[1]) as f:
    for r in csv.DictReader(f):
        m[r['name']] = float(r['median'])
print(f"{m['search_ascii_hit_5000docs']:.4f},{m['search_miss_fullscan_5000docs']:.4f},{m['fs_scan_workspace_10000']:.4f},{m['index_warm_reload_1000']:.4f},{m['ocr_accurate_page']:.4f}")
PY
)
    echo "$tier,$deploy,arm64,\"$cflags\",$swiftopt,$lto,$bin_bytes,$text_bytes,$data_bytes,$build_sec,$row_vals" >> "$CSV"
}

run_tier "tier1_macos14_portable" "14.0" "-O3" "-O" "NO" ""
run_tier "tier2_macos26_arm64" "26.0" "-O3" "-O" "NO" ""
run_tier "tier3_apple_m2_O" "26.0" "-O3 -mcpu=apple-m2" "-O" "YES_THIN" "-Xcc -mcpu=apple-m2"
run_tier "tier3_apple_m2_Osize" "26.0" "-O3 -mcpu=apple-m2" "-Osize" "YES_THIN" "-Xcc -mcpu=apple-m2"

python3 - "$CSV" "$OUT_DIR/tier_comparison.json" <<'PY'
import csv, json, sys
rows = list(csv.DictReader(open(sys.argv[1])))
with open(sys.argv[2], "w") as f:
    json.dump({"tiers": rows}, f, indent=2)
PY

echo "=== Tier Matrix Results ==="
cat "$CSV"
