#!/usr/bin/env bash
# Same-session Visual QA control: captures Baseline, Extreme I and Extreme II back-to-back
# from temporary bundle copies with unique QA bundle identifiers so no real app
# preferences (com.iridecence.pdfreader) are read or written.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${1:-$ROOT/qa/extreme-visual-qa/same-session}"
WORK="$(mktemp -d /tmp/iridescence-vqa-same.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

declare -a NAMES=(baseline extreme1 extreme2)
declare -a APPS=(
  "$ROOT/artifacts/baseline/Iridescence PDF Reader Baseline.app"
  "$ROOT/artifacts/extreme/Iridescence PDF Reader Extreme.app"
  "$ROOT/artifacts/extreme-v2/Iridescence PDF Reader Extreme II.app"
)

rm -rf "$OUT"
for i in 0 1 2; do
  name="${NAMES[$i]}"
  qa_id="org.111iridescence.pdfreader.vqa.$name"
  copy="$WORK/$name/QA $name.app"
  mkdir -p "$WORK/$name/home/cache" "$OUT/$name"
  cp -R "${APPS[$i]}" "$copy"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $qa_id" "$copy/Contents/Info.plist"
  codesign --force --deep --sign - "$copy" >/dev/null 2>&1
  defaults delete "$qa_id" >/dev/null 2>&1 || true
  CFFIXED_USER_HOME="$WORK/$name/home" HOME="$WORK/$name/home" \
  IRIDESCENCE_QA_CACHE_DIR="$WORK/$name/home/cache" \
  IRIDESCENCE_SWIFT_VISUAL_QA=1 IRIDESCENCE_SWIFT_QA_DIR="$OUT/$name" IRIDESCENCE_QA_EXIT=1 \
    "$copy/Contents/MacOS/Iridescence" >/dev/null 2>&1
  defaults delete "$qa_id" >/dev/null 2>&1 || true
  echo "captured $name -> $OUT/$name ($(ls "$OUT/$name" | wc -l | tr -d ' ') files)"
done

cd "$ROOT"
swift qa/extreme-visual-qa/compare_visual_qa.swift "$OUT/baseline" "$OUT/extreme1" "$OUT/diff_baseline_vs_extreme1.json"
swift qa/extreme-visual-qa/compare_visual_qa.swift "$OUT/baseline" "$OUT/extreme2" "$OUT/diff_baseline_vs_extreme2.json"
swift qa/extreme-visual-qa/compare_visual_qa.swift "$OUT/extreme1" "$OUT/extreme2" "$OUT/diff_extreme1_vs_extreme2.json"
