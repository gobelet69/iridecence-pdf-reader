#!/usr/bin/env bash
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$REPO/benchmarks/results/phase3/compiler_eval"
mkdir -p "$OUT"
TMPD="$(mktemp -d /tmp/p3-compiler.XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT

echo "=== 1. LTO Comparison (NO vs YES_THIN vs YES Full LTO) ==="
LTO_JSON="$TMPD/lto.json"
echo "[" > "$LTO_JSON"
FIRST=1
for mode in NO YES_THIN YES; do
  BDIR="$TMPD/build_$mode"
  T0=$(python3 -c 'import time; print(time.monotonic())')
  xcodebuild -project "$REPO/Iridescence.xcodeproj" \
    -target Iridescence \
    -configuration Release \
    ARCHS=arm64 \
    ONLY_ACTIVE_ARCH=YES \
    LLVM_LTO="$mode" \
    SYMROOT="$BDIR" \
    OBJROOT="$BDIR/Intermediates" \
    build -quiet >/dev/null 2>&1
  T1=$(python3 -c 'import time; print(time.monotonic())')
  WALL=$(python3 -c "print(round($T1 - $T0, 2))")
  BIN="$BDIR/Release/Iridescence"
  DSYM="$BDIR/Release/Iridescence.dSYM"
  BYTES=$(stat -f%z "$BIN")
  HAS_DSYM="false"
  [ -d "$DSYM" ] && HAS_DSYM="true"
  MINOS=$(otool -l "$BIN" | awk '/minos/{print $2; exit}')
  POST_M1=$(otool -tV "$BIN" | grep -cE "\t(bfdot|bfmmla|bfmlal|bfcvt|smmla|ummla|usmmla|sudot|usdot|sve|sme|cpyp|setp|ld64b|st64b)\b" || true)

  ROW=$(python3 -c "import json; print(json.dumps({'lto': '$mode', 'build_s': $WALL, 'bin_bytes': $BYTES, 'has_dsym': ('$HAS_DSYM' == 'true'), 'minos': '$MINOS', 'post_m1_insns': $POST_M1}))")
  echo "$ROW"
  if [ "$FIRST" -eq 0 ]; then echo "," >> "$LTO_JSON"; fi
  echo "  $ROW" >> "$LTO_JSON"
  FIRST=0
done
echo "]" >> "$LTO_JSON"

echo "=== 2. PGO Evaluation on IridescenceNativeCore (-O3 -mcpu=apple-m1) ==="
mkdir -p "$TMPD/pgo"
# Baseline non-PGO binary
OBJS_NO=()
for c in "$REPO/Sources/IridescenceNativeCore"/*.c; do
  obj="$TMPD/pgo/$(basename "$c" .c)_nopgo.o"
  clang -O3 -mcpu=apple-m1 -mmacosx-version-min=26.0 -std=c11 -I"$REPO/Sources/IridescenceNativeCore/include" -c "$c" -o "$obj"
  OBJS_NO+=("$obj")
done
for s in "$REPO/Sources/IridescenceNativeCore"/*.s; do
  obj="$TMPD/pgo/$(basename "$s" .s).o"
  clang -mmacosx-version-min=26.0 -c "$s" -o "$obj"
  OBJS_NO+=("$obj")
done
clang -O3 -mcpu=apple-m1 -mmacosx-version-min=26.0 -std=c11 -I"$REPO/Sources/IridescenceNativeCore/include" \
  "$REPO/benchmarks/native_microbench.c" "${OBJS_NO[@]}" -o "$TMPD/pgo/bench_nopgo"

# Profile-generate build
OBJS_GEN=()
for c in "$REPO/Sources/IridescenceNativeCore"/*.c; do
  obj="$TMPD/pgo/$(basename "$c" .c)_gen.o"
  clang -O3 -mcpu=apple-m1 -fprofile-instr-generate -mmacosx-version-min=26.0 -std=c11 -I"$REPO/Sources/IridescenceNativeCore/include" -c "$c" -o "$obj"
  OBJS_GEN+=("$obj")
done
clang -O3 -mcpu=apple-m1 -fprofile-instr-generate -mmacosx-version-min=26.0 -std=c11 -I"$REPO/Sources/IridescenceNativeCore/include" \
  "$REPO/benchmarks/native_microbench.c" "${OBJS_GEN[@]}" "$TMPD/pgo/iridx_neon_arm64.o" -o "$TMPD/pgo/bench_gen"

LLVM_PROFILE_FILE="$TMPD/pgo/default.profraw" "$TMPD/pgo/bench_gen" >/dev/null
xcrun llvm-profdata merge -output="$TMPD/pgo/merged.profdata" "$TMPD/pgo/default.profraw"

# Profile-use build
OBJS_USE=()
for c in "$REPO/Sources/IridescenceNativeCore"/*.c; do
  obj="$TMPD/pgo/$(basename "$c" .c)_use.o"
  clang -O3 -mcpu=apple-m1 -fprofile-instr-use="$TMPD/pgo/merged.profdata" -mmacosx-version-min=26.0 -std=c11 -I"$REPO/Sources/IridescenceNativeCore/include" -c "$c" -o "$obj"
  OBJS_USE+=("$obj")
done
clang -O3 -mcpu=apple-m1 -fprofile-instr-use="$TMPD/pgo/merged.profdata" -mmacosx-version-min=26.0 -std=c11 -I"$REPO/Sources/IridescenceNativeCore/include" \
  "$REPO/benchmarks/native_microbench.c" "${OBJS_USE[@]}" "$TMPD/pgo/iridx_neon_arm64.o" -o "$TMPD/pgo/bench_pgo"

for r in 1 2 3; do
  "$TMPD/pgo/bench_nopgo" > "$TMPD/pgo/nopgo_r$r.txt"
  "$TMPD/pgo/bench_pgo"   > "$TMPD/pgo/pgo_r$r.txt"
done

# Also probe whether swiftc supports -profile-generate / -profile-use cleanly
SWIFT_PGO_SUPPORTED="false"
echo 'print("hi")' > "$TMPD/pgo/t.swift"
if swiftc -O -profile-generate -profile-use="$TMPD/pgo/merged.profdata" "$TMPD/pgo/t.swift" -o "$TMPD/pgo/ts" >/dev/null 2>&1; then
  SWIFT_PGO_SUPPORTED="true"
elif swiftc -O -profile-generate "$TMPD/pgo/t.swift" -o "$TMPD/pgo/ts_gen" >/dev/null 2>&1; then
  SWIFT_PGO_SUPPORTED="generate_only_or_separate"
fi

python3 - <<PY > "$OUT/compiler_eval.json"
import json, re, statistics
from pathlib import Path

tmp = Path("$TMPD/pgo")
pat = re.compile(r"^(\S+)\s+len=\s*(\d+)\s+align=\s*(\d+)\s+nlen=\s*(\d+)\s+median=\s*([\d.]+)\s+ns")
nopgo, pgo = {}, {}
for r in (1, 2, 3):
    for label, target in [("nopgo", nopgo), ("pgo", pgo)]:
        for line in (tmp / f"{label}_r{r}.txt").read_text().splitlines():
            m = pat.match(line)
            if m:
                k = f"{m.group(1)}|len={m.group(2)}|align={m.group(3)}"
                target.setdefault(k, []).append(float(m.group(5)))

deltas = []
for k in sorted(nopgo):
    a = statistics.median(nopgo[k])
    b = statistics.median(pgo[k])
    deltas.append((b - a) / a * 100.0 if a else 0.0)

lto_rows = json.loads(Path("$LTO_JSON").read_text())
out = {
    "lto_comparison": lto_rows,
    "pgo_native_core": {
        "cases": len(deltas),
        "nopgo_bin_bytes": (tmp / "bench_nopgo").stat().st_size,
        "pgo_bin_bytes": (tmp / "bench_pgo").stat().st_size,
        "pgo_vs_nopgo_median_pct": round(statistics.median(deltas), 2),
        "pgo_vs_nopgo_min_pct": round(min(deltas), 2),
        "pgo_vs_nopgo_max_pct": round(max(deltas), 2),
        "swift_pgo_flag_probe": "$SWIFT_PGO_SUPPORTED",
    }
}
print(json.dumps(out, indent=2))
PY
cat "$OUT/compiler_eval.json"
