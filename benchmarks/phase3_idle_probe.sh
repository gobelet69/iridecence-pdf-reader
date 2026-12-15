#!/usr/bin/env bash
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$REPO/benchmarks/results/phase3/ocr_idle"
mkdir -p "$OUT"
TMPD="$(mktemp -d /tmp/p3-idle.XXXXXX)"
APP_BIN="$REPO/artifacts/extreme-v2/Iridescence PDF Reader Extreme II.app/Contents/MacOS/Iridescence"
PID=""

cleanup() {
  if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
    kill -TERM "$PID" 2>/dev/null || true
    sleep 1
    kill -KILL "$PID" 2>/dev/null || true
  fi
  rm -rf "$TMPD"
}
trap cleanup EXIT

mkdir -p "$TMPD/home" "$TMPD/cfhome" "$TMPD/cache"
HOME="$TMPD/home" CFFIXED_USER_HOME="$TMPD/cfhome" IRIDESCENCE_QA_CACHE_DIR="$TMPD/cache" \
  "$APP_BIN" /tmp/iridescence-extreme-fixtures/pdfs/text_100p.pdf >/dev/null 2>&1 &
PID=$!

echo "Launched Extreme II PID=$PID, settling 5s..."
sleep 5

if ! kill -0 "$PID" 2>/dev/null; then
  echo "ERROR: App exited unexpectedly"
  exit 1
fi

echo "Sampling 30s idle window with top..."
top -l 7 -s 5 -pid "$PID" -stats pid,command,cpu,idlew,csw,mem,purg,th,ports > "$OUT/idle_top_30s.txt"

echo "Sampling 5s callstack with sample..."
sample "$PID" 5 -file "$OUT/idle_sample_5s.txt" >/dev/null 2>&1 || true

echo "Capturing footprint & vmmap..."
footprint "$PID" > "$OUT/idle_footprint.txt" 2>&1 || true
vmmap --summary "$PID" > "$OUT/idle_vmmap.txt" 2>&1 || true

grep -E "Iridescence|PID|CPU|idlew" "$OUT/idle_top_30s.txt" | head -n 20
echo "Idle probe saved to $OUT"
