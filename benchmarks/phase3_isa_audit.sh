#!/usr/bin/env bash
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$REPO/benchmarks/results/phase3/isa_audit"
mkdir -p "$OUT"
TMPD="$(mktemp -d /tmp/p3-isa-cmp.XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT

APP_BIN="$REPO/artifacts/extreme-v2/Iridescence PDF Reader Extreme II.app/Contents/MacOS/Iridescence"
HELPER_BIN="$REPO/artifacts/extreme-v2/Iridescence PDF Reader Extreme II.app/Contents/Helpers/IridescenceIndexer"

echo "=== 1. Binary headers, architecture, deployment target, linked frameworks, codesign ===" | tee "$OUT/static_compat.txt"
for bin in "$APP_BIN" "$HELPER_BIN"; do
  echo "--- $bin ---" | tee -a "$OUT/static_compat.txt"
  lipo -info "$bin" | tee -a "$OUT/static_compat.txt"
  otool -l "$bin" | grep -A 5 -E "LC_BUILD_VERSION|LC_VERSION_MIN" | tee -a "$OUT/static_compat.txt"
  otool -L "$bin" | tee -a "$OUT/static_compat.txt"
done
codesign -dv --entitlements - "$REPO/artifacts/extreme-v2/Iridescence PDF Reader Extreme II.app" 2>&1 | tee "$OUT/codesign_entitlements.txt"

echo "=== 2. Undefined symbols audit (private API check) ==="
nm -u "$APP_BIN" | sort -u > "$OUT/app_undefined_symbols.txt"
nm -u "$HELPER_BIN" | sort -u > "$OUT/helper_undefined_symbols.txt"
grep -E "^_?_[A-Z]|Private|SPI" "$OUT/app_undefined_symbols.txt" | grep -v -E "^(___stack_chk|___chkstk|___error|___stderrp|___stdoutp|___stdinp|___memset_chk|___memcpy_chk|___sprintf_chk|___snprintf_chk|___strlcpy_chk|___darwin_|___bzero|___tolower|___toupper|___maskrune|___assert_rtn|_NS|_CG|_CF|_OBJC_|_swift_|_PDF|_VN|_CT|_MT)" | head -n 40 > "$OUT/suspicious_symbols.txt" || true
wc -l "$OUT/app_undefined_symbols.txt" "$OUT/helper_undefined_symbols.txt" "$OUT/suspicious_symbols.txt"

echo "=== 3. Disassembly scan of Extreme II binaries for post-M1 ARM64 instructions ==="
otool -tV "$APP_BIN" > "$TMPD/app.dis"
otool -tV "$HELPER_BIN" > "$TMPD/helper.dis"

python3 - <<PY > "$OUT/isa_scan_extreme2.json"
import json, re
from pathlib import Path

# Post-M1 ARM64 / ARMv8.3-9.x instructions not guaranteed on M1 (Apple M1 = ARMv8.5-A subset without BF16/I8MM/SVE/SME/BTI/MOPS)
# Note: M1 supports ARMv8.4-A + dotprod/fp16/rcpc/jscvt/fcma/sb/pauth, does NOT support bf16, i8mm (smmla/ummla/usmmla/sudot/usdot), sve, sme, mops (cpyp/setp).
# Note: wait/bti/frint32/frint64/axflag/xaflag - M1 actually supports ARMv8.5 frint32/64 & axflag/xaflag & sb, let's check both strict post-M1 and ARMv8.5+ groups separately!
post_m1_strict = re.compile(r"\t(bfdot|bfmmla|bfmlal|bfcvt|bfcvtn|smmla|ummla|usmmla|sudot|usdot|sve|sme|cpyp|cpym|cpye|setp|setm|sete|bc\.|ld64b|st64b|st64bv|st64bv0|wfit|wfet)\b")
arm85_watch = re.compile(r"\t(bti|sb|axflag|xaflag|frint32z|frint32x|frint64z|frint64x|cssel)\b")

res = {}
for name, p in [("Iridescence", Path("$TMPD/app.dis")), ("IridescenceIndexer", Path("$TMPD/helper.dis"))]:
    text = p.read_text(errors="replace").splitlines()
    strict_hits = []
    watch_hits = []
    for i, line in enumerate(text):
        m1 = post_m1_strict.search(line)
        if m1:
            strict_hits.append({"line": i + 1, "mnemonic": m1.group(1), "text": line.strip()[:120]})
        m2 = arm85_watch.search(line)
        if m2:
            watch_hits.append({"line": i + 1, "mnemonic": m2.group(1), "text": line.strip()[:120]})
    res[name] = {
        "total_disasm_lines": len(text),
        "post_m1_strict_count": len(strict_hits),
        "post_m1_strict_samples": strict_hits[:20],
        "arm85_watch_count": len(watch_hits),
        "arm85_watch_samples": watch_hits[:20],
    }
print(json.dumps(res, indent=2))
PY
cat "$OUT/isa_scan_extreme2.json"

echo "=== 4. Compile & A/B benchmark NativeCore under M1, M1+tune=M2, and M2 ==="
for variant in m1 m1_tunem2 m2; do
  mkdir -p "$TMPD/$variant"
  case "$variant" in
    m1) CFLAGS="-O3 -mcpu=apple-m1 -fno-math-errno" ;;
    m1_tunem2) CFLAGS="-O3 -mcpu=apple-m1 -mtune=apple-m2 -fno-math-errno" ;;
    m2) CFLAGS="-O3 -mcpu=apple-m2 -fno-math-errno" ;;
  esac
  OBJS=()
  for c in "$REPO/Sources/IridescenceNativeCore"/*.c; do
    obj="$TMPD/$variant/$(basename "$c" .c).o"
    clang $CFLAGS -mmacosx-version-min=26.0 -std=c11 -I"$REPO/Sources/IridescenceNativeCore/include" -c "$c" -o "$obj"
    OBJS+=("$obj")
  done
  for s in "$REPO/Sources/IridescenceNativeCore"/*.s; do
    obj="$TMPD/$variant/$(basename "$s" .s).o"
    clang -mmacosx-version-min=26.0 -c "$s" -o "$obj"
    OBJS+=("$obj")
  done
  clang $CFLAGS -mmacosx-version-min=26.0 -std=c11 -I"$REPO/Sources/IridescenceNativeCore/include" \
    "$REPO/benchmarks/native_microbench.c" "${OBJS[@]}" -o "$TMPD/$variant/native_microbench"
  otool -tV "$TMPD/$variant/iridx_simd.o" > "$TMPD/$variant/iridx_simd.dis"
  otool -tV "$TMPD/$variant/iridx_store.o" > "$TMPD/$variant/iridx_store.dis"
done

diff -u "$TMPD/m1/iridx_simd.dis" "$TMPD/m2/iridx_simd.dis" > "$OUT/diff_m1_vs_m2_iridx_simd.diff" || true
diff -u "$TMPD/m1/iridx_store.dis" "$TMPD/m2/iridx_store.dis" > "$OUT/diff_m1_vs_m2_iridx_store.diff" || true
wc -l "$OUT/diff_m1_vs_m2_iridx_simd.diff" "$OUT/diff_m1_vs_m2_iridx_store.diff"

# Alternating 5-round paired benchmark across m1, m1_tunem2, m2
for round in 1 2 3 4 5; do
  for variant in m1 m1_tunem2 m2; do
    "$TMPD/$variant/native_microbench" > "$TMPD/${variant}_r${round}.txt"
  done
done

python3 - <<PY > "$OUT/isa_flag_ab_comparison.json"
import json, re, statistics
from pathlib import Path

tmp = Path("$TMPD")
pat = re.compile(r"^(\S+)\s+len=\s*(\d+)\s+align=\s*(\d+)\s+nlen=\s*(\d+)\s+median=\s*([\d.]+)\s+ns")
data = {}
for v in ["m1", "m1_tunem2", "m2"]:
    by_case = {}
    for r in range(1, 6):
        for line in (tmp / f"{v}_r{r}.txt").read_text().splitlines():
            m = pat.match(line)
            if m:
                key = f"{m.group(1)}|len={m.group(2)}|align={m.group(3)}"
                by_case.setdefault(key, []).append(float(m.group(5)))
    data[v] = {k: round(statistics.median(vals), 2) for k, vals in by_case.items()}

rows = []
for k in sorted(data["m1"]):
    m1, m1t, m2 = data["m1"][k], data["m1_tunem2"][k], data["m2"][k]
    rows.append({
        "case": k,
        "m1_ns": m1,
        "m1_tunem2_ns": m1t,
        "m2_ns": m2,
        "m1_vs_m2_pct": round((m1 - m2) / m2 * 100.0, 2) if m2 else 0.0,
        "m1_tunem2_vs_m2_pct": round((m1t - m2) / m2 * 100.0, 2) if m2 else 0.0,
    })
print(json.dumps({"rounds": 5, "rows": rows}, indent=2))
PY
head -n 45 "$OUT/isa_flag_ab_comparison.json"
