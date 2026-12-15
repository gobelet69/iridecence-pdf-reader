#!/usr/bin/env bash
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$REPO/benchmarks/results/phase3/competitors"
mkdir -p "$OUT"
TMPD="$(mktemp -d /tmp/p3-comp.XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT

# Benchmark the packaged Extreme III bundle directly against Preview, Baseline, and Extreme II
E3_APP="$REPO/artifacts/extreme-v3/Iridescence PDF Reader Extreme III.app"
if [ ! -x "$E3_APP/Contents/MacOS/Iridescence" ]; then
  echo "ERROR: $E3_APP not found; run ./build_extreme_v3.sh first"
  exit 1
fi

PDF100="/tmp/iridescence-extreme-fixtures/pdfs/text_100p.pdf"
PDF500="/tmp/iridescence-extreme-fixtures/pdfs/text_500p.pdf"
PDF2500="/tmp/iridescence-extreme-fixtures/pdfs/text_2500p.pdf"

bench_app() {
  local name="$1"
  local bin="$2"
  local pdf="$3"
  local label="$4"
  local pid=""

  mkdir -p "$TMPD/${name}_${label}/h" "$TMPD/${name}_${label}/cf" "$TMPD/${name}_${label}/c"
  local t0 t1 open_ms
  t0=$(python3 -c 'import time; print(time.monotonic())')
  if [ "$name" = "Preview" ]; then
    open -n -W -a "/System/Applications/Preview.app" "$pdf" >/dev/null 2>&1 &
    local open_pid=$!
    sleep 3
    pid=$(pgrep -n -x Preview || true)
    kill "$open_pid" 2>/dev/null || true
  else
    HOME="$TMPD/${name}_${label}/h" CFFIXED_USER_HOME="$TMPD/${name}_${label}/cf" IRIDESCENCE_QA_CACHE_DIR="$TMPD/${name}_${label}/c" \
      "$bin" "$pdf" >/dev/null 2>&1 &
    pid=$!
    sleep 3
  fi
  t1=$(python3 -c 'import time; print(time.monotonic())')
  open_ms=$(python3 -c "print(round(($t1 - $t0) * 1000.0, 1))")

  if [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; then
    echo "{\"app\":\"$name\",\"pdf\":\"$label\",\"status\":\"failed_or_exited\"}"
    return
  fi

  local fp_kb rss_kb th ports cpu_idle
  fp_kb=$(footprint "$pid" 2>/dev/null | awk '/phys_footprint:/{val=$2; unit=$3; if(unit=="MB") printf "%.0f", val*1024; else if(unit=="GB") printf "%.0f", val*1048576; else printf "%.0f", val; exit}' || echo "0")
  rss_kb=$(ps -o rss= -p "$pid" 2>/dev/null | tr -d ' ' || echo "0")
  top -l 3 -s 3 -pid "$pid" -stats pid,cpu,idlew,th,ports > "$TMPD/top_${name}_${label}.txt"
  cpu_idle=$(awk -v p="$pid" '$1==p {last=$2} END {print (last=="" ? "0" : last)}' "$TMPD/top_${name}_${label}.txt")
  th=$(awk -v p="$pid" '$1==p {last=$4} END {print (last=="" ? "0" : last)}' "$TMPD/top_${name}_${label}.txt")
  ports=$(awk -v p="$pid" '$1==p {last=$5} END {print (last=="" ? "0" : last)}' "$TMPD/top_${name}_${label}.txt")

  kill -TERM "$pid" 2>/dev/null || true
  sleep 1
  kill -KILL "$pid" 2>/dev/null || true

  echo "{\"app\":\"$name\",\"pdf\":\"$label\",\"phys_footprint_kb\":$fp_kb,\"rss_kb\":$rss_kb,\"threads\":\"$th\",\"ports\":\"$ports\",\"idle_cpu_pct\":\"$cpu_idle\"}"
}

JSON_OUT="$OUT/competitor_bench.json"
echo '{"results": [' > "$JSON_OUT"
FIRST=1
for pdf_spec in "100p:$PDF100" "500p:$PDF500" "2500p:$PDF2500"; do
  lbl="${pdf_spec%%:*}"
  ppath="${pdf_spec#*:}"
  for app_spec in \
    "Preview:/System/Applications/Preview.app/Contents/MacOS/Preview" \
    "Baseline:$REPO/artifacts/baseline/Iridescence PDF Reader Baseline.app/Contents/MacOS/Iridescence" \
    "Extreme2:$REPO/artifacts/extreme-v2/Iridescence PDF Reader Extreme II.app/Contents/MacOS/Iridescence" \
    "Extreme3:$E3_APP/Contents/MacOS/Iridescence"; do
    aname="${app_spec%%:*}"
    abin="${app_spec#*:}"
    ROW=$(bench_app "$aname" "$abin" "$ppath" "$lbl")
    echo "$ROW"
    if [ "$FIRST" -eq 0 ]; then echo "," >> "$JSON_OUT"; fi
    echo "  $ROW" >> "$JSON_OUT"
    FIRST=0
  done
done

# Non-intrusive Adobe Acrobat DC check
ACROBAT_NOTE="not_installed"
if [ -d "/Applications/Adobe Acrobat DC/Adobe Acrobat.app" ]; then
  if pgrep -x "AdobeAcrobat" >/dev/null 2>&1; then
    ACROBAT_NOTE="already_running_user_session_untouched"
  else
    ACROBAT_NOTE="installed_not_benchmarked_headless_requires_interactive_license_or_dialog"
  fi
fi
echo "], \"adobe_acrobat_status\": \"$ACROBAT_NOTE\"}" >> "$JSON_OUT"
cat "$JSON_OUT"
