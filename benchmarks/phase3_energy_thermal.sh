#!/usr/bin/env bash
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$REPO/benchmarks/results/phase3/fluidity_energy"
mkdir -p "$OUT"
TMPD="$(mktemp -d /tmp/p3-energy.XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT

# Build Stage 3/4 executable + helper cleanly in TMPD
C_OBJS=()
for c in "$REPO/Sources/IridescenceNativeCore"/*.c; do
  obj="$TMPD/$(basename "$c" .c).o"
  clang -O3 -mcpu=apple-m1 -mmacosx-version-min=26.0 -std=c11 -I"$REPO/Sources/IridescenceNativeCore/include" -c "$c" -o "$obj"
  C_OBJS+=("$obj")
done
for s in "$REPO/Sources/IridescenceNativeCore"/*.s; do
  obj="$TMPD/$(basename "$s" .s).o"
  clang -mmacosx-version-min=26.0 -c "$s" -o "$obj"
  C_OBJS+=("$obj")
done
SWIFT_FLAGS=(-O -whole-module-optimization -swift-version 6 -target arm64-apple-macosx26.0 -Xcc -mcpu=apple-m1 -Xcc "-I$REPO/Sources/IridescenceNativeCore/include" -framework AppKit -framework PDFKit -framework Vision -framework QuartzCore -framework UniformTypeIdentifiers -framework IOKit -framework Metal -framework CoreVideo)

swiftc "${SWIFT_FLAGS[@]}" "$REPO/Sources/IridescenceCore"/*.swift "$REPO/Sources/IridescenceApp/main.swift" "${C_OBJS[@]}" -o "$TMPD/Iridescence_S3"
swiftc "${SWIFT_FLAGS[@]}" -parse-as-library "$REPO/Sources/IridescenceIndexer"/*.swift "${C_OBJS[@]}" -o "$TMPD/IridescenceIndexer"
swiftc "${SWIFT_FLAGS[@]}" "$REPO/Sources/IridescenceCore"/*.swift "$REPO/benchmarks/phase3_fluidity_bench.swift" "${C_OBJS[@]}" -o "$TMPD/fluid_s3"

# Build Extreme II (e0d3109) fluidity bench for paired comparison
mkdir -p "$TMPD/e2"
git -C "$REPO" archive e0d3109 Sources/IridescenceCore Sources/IridescenceNativeCore | tar -xf - -C "$TMPD/e2"
C_E2=()
for c in "$TMPD/e2/Sources/IridescenceNativeCore"/*.c; do
  obj="$TMPD/e2/$(basename "$c" .c).o"
  clang -O3 -mcpu=apple-m2 -mmacosx-version-min=26.0 -std=c11 -I"$TMPD/e2/Sources/IridescenceNativeCore/include" -c "$c" -o "$obj"
  C_E2+=("$obj")
done
for s in "$TMPD/e2/Sources/IridescenceNativeCore"/*.s; do
  obj="$TMPD/e2/$(basename "$s" .s).o"
  clang -mmacosx-version-min=26.0 -c "$s" -o "$obj"
  C_E2+=("$obj")
done
swiftc -O -whole-module-optimization -swift-version 6 -target arm64-apple-macosx26.0 -Xcc -mcpu=apple-m2 -Xcc "-I$TMPD/e2/Sources/IridescenceNativeCore/include" \
  -framework AppKit -framework PDFKit -framework Vision -framework QuartzCore -framework UniformTypeIdentifiers \
  "$TMPD/e2/Sources/IridescenceCore"/*.swift "$REPO/benchmarks/phase3_fluidity_bench.swift" "${C_E2[@]}" -o "$TMPD/fluid_e2"

echo "=== 1. Paired UI Fluidity Benchmark (Extreme II vs Stage 3) ==="
CFFIXED_USER_HOME="$TMPD/cf_e2" HOME="$TMPD/h_e2" "$TMPD/fluid_e2" "extreme2" "$OUT/fluidity_e2.json"
CFFIXED_USER_HOME="$TMPD/cf_s3" HOME="$TMPD/h_s3" "$TMPD/fluid_s3" "stage3" "$OUT/fluidity_s3.json"

python3 - <<PY > "$OUT/fluidity_p95_p99.json"
import json
from pathlib import Path
out = Path("$OUT")
e2 = json.loads((out / "fluidity_e2.json").read_text())
s3 = json.loads((out / "fluidity_s3.json").read_text())
print(json.dumps({"extreme2": e2, "stage3": s3}, indent=2))
PY
cat "$OUT/fluidity_p95_p99.json"

echo "=== 2. Idle Home & Idle Reader Energy/Wakeups Probe (Extreme II App vs Stage 3 Binary) ==="
E2_BIN="$REPO/artifacts/extreme-v2/Iridescence PDF Reader Extreme II.app/Contents/MacOS/Iridescence"
probe_idle() {
  local label="$1"
  local bin="$2"
  local arg="${3:-}"
  local pid=""
  mkdir -p "$TMPD/idle_${label}/h" "$TMPD/idle_${label}/cf" "$TMPD/idle_${label}/c"
  if [ -n "$arg" ]; then
    HOME="$TMPD/idle_${label}/h" CFFIXED_USER_HOME="$TMPD/idle_${label}/cf" IRIDESCENCE_QA_CACHE_DIR="$TMPD/idle_${label}/c" \
      "$bin" "$arg" >/dev/null 2>&1 &
  else
    HOME="$TMPD/idle_${label}/h" CFFIXED_USER_HOME="$TMPD/idle_${label}/cf" IRIDESCENCE_QA_CACHE_DIR="$TMPD/idle_${label}/c" \
      "$bin" >/dev/null 2>&1 &
  fi
  pid=$!
  sleep 5
  if kill -0 "$pid" 2>/dev/null; then
    top -l 7 -s 5 -pid "$pid" -stats pid,command,cpu,idlew,csw,mem,purg,th,ports > "$OUT/idle_top_${label}.txt"
    footprint "$pid" > "$OUT/idle_footprint_${label}.txt" 2>&1 || true
    kill -TERM "$pid" 2>/dev/null || true
    sleep 1
    kill -KILL "$pid" 2>/dev/null || true
  fi
}

probe_idle "e2_home" "$E2_BIN"
probe_idle "s3_home" "$TMPD/Iridescence_S3"
probe_idle "e2_reader" "$E2_BIN" "/tmp/iridescence-extreme-fixtures/pdfs/text_100p.pdf"
probe_idle "s3_reader" "$TMPD/Iridescence_S3" "/tmp/iridescence-extreme-fixtures/pdfs/text_100p.pdf"

echo "=== 3. Instruments Time Profiler Trace (8s headless) ==="
rm -rf /tmp/p3_timeprof.trace
if xctrace record --template "Time Profiler" --time-limit 8s --output /tmp/p3_timeprof.trace \
   --env "HOME=$TMPD/xt_h" --env "CFFIXED_USER_HOME=$TMPD/xt_cf" \
   --launch -- "$TMPD/Iridescence_S3" /tmp/iridescence-extreme-fixtures/pdfs/text_100p.pdf > "$OUT/xctrace.log" 2>&1; then
  xctrace export --input /tmp/p3_timeprof.trace --toc > "$OUT/xctrace_toc.xml" 2>> "$OUT/xctrace.log" || true
  rm -rf /tmp/p3_timeprof.trace
fi
tail -n 10 "$OUT/xctrace.log"

echo "=== 4. Thermal Scaling (3 consecutive cold-index passes on heavy_300: 8 fixed vs Adaptive 4) ==="
cat > "$TMPD/thermal_sweep.swift" <<SWIFT
import Foundation
@main enum ThermalSweep {
    static func main() throws {
        let mode = CommandLine.arguments[1]
        let ws = "/tmp/iridescence-phase2-heavy-ws"
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("p3_therm_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        setenv("IRIDESCENCE_INDEXER_MODE", "helper", 1)
        setenv("IRIDESCENCE_INDEXER_STATS", "1", 1)
        if mode == "fixed8" { setenv("IRIDESCENCE_INDEX_WORKERS", "8", 1) } else { unsetenv("IRIDESCENCE_INDEX_WORKERS") }
        var times: [Double] = []
        for r in 1...3 {
            let cDir = tmp.appendingPathComponent("c_\(r)")
            let idx = WorkspaceIndex()
            let t0 = DispatchTime.now().uptimeNanoseconds
            let g = idx.beginWorkspace()
            idx.indexWorkspaceDirectory(ws, generation: g, legacyCache: cDir.appendingPathComponent("leg.bin"))
            let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
            times.append(ms)
            let therm = ProcessInfo.processInfo.thermalState.rawValue
            print("THERM_ROUND mode=\(mode) r=\(r) ms=\(String(format: "%.1f", ms)) thermalState=\(therm)")
        }
        let driftPct = ((times[2] - times[0]) / times[0]) * 100.0
        print("THERM_SUMMARY mode=\(mode) r1=\(String(format: "%.1f", times[0])) r2=\(String(format: "%.1f", times[1])) r3=\(String(format: "%.1f", times[2])) drift=\(String(format: "%+.1f", driftPct))%")
    }
}
SWIFT
swiftc "${SWIFT_FLAGS[@]}" -parse-as-library "$REPO/Sources/IridescenceCore"/*.swift "$TMPD/thermal_sweep.swift" "${C_OBJS[@]}" -o "$TMPD/thermal_sweep"
export IRIDESCENCE_INDEXER_PATH="$TMPD/IridescenceIndexer"
: > "$OUT/thermal_scaling.log"
"$TMPD/thermal_sweep" "fixed8" 2>&1 | tee -a "$OUT/thermal_scaling.log"
"$TMPD/thermal_sweep" "adaptive" 2>&1 | tee -a "$OUT/thermal_scaling.log"
pmset -g therm >> "$OUT/thermal_scaling.log" 2>&1 || true
pmset -g batt >> "$OUT/thermal_scaling.log" 2>&1 || true
