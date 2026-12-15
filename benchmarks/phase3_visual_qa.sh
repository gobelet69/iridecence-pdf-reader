#!/usr/bin/env bash
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
QA_ROOT="$REPO/qa/phase3-visual-qa"
OUT_JSON="$REPO/benchmarks/results/phase3/visual_qa_phase3.json"
TMPD="$(mktemp -d /tmp/p3-vqa.XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT

mkdir -p "$QA_ROOT"/{baseline,extreme1,extreme2,extreme3} "$(dirname "$OUT_JSON")"

run_vqa() {
  local name="$1"
  local bin="$2"
  local dir="$QA_ROOT/$name"
  rm -rf "$dir"/*.png
  mkdir -p "$TMPD/${name}/home" "$TMPD/${name}/cf" "$TMPD/${name}/cache"
  echo "Running VisualQA on $name..."
  HOME="$TMPD/${name}/home" \
  CFFIXED_USER_HOME="$TMPD/${name}/cf" \
  IRIDESCENCE_QA_CACHE_DIR="$TMPD/${name}/cache" \
  IRIDESCENCE_SWIFT_VISUAL_QA=1 \
  IRIDESCENCE_SWIFT_QA_DIR="$dir" \
  IRIDESCENCE_QA_EXIT=1 \
  "$bin" \
    -PrefDocumentTabsEnabled YES \
    -ApplePersistenceIgnoreState YES \
    "-NSWindow Frame MainWindowGeometry" "270 24 1200 600 0 0 1470 923 "
  ls "$dir"/*.png | wc -l | xargs echo "  captured screens:"
}

run_vqa "baseline" "$REPO/artifacts/baseline/Iridescence PDF Reader Baseline.app/Contents/MacOS/Iridescence"
run_vqa "extreme1" "$REPO/artifacts/extreme/Iridescence PDF Reader Extreme.app/Contents/MacOS/Iridescence"
run_vqa "extreme2" "$REPO/artifacts/extreme-v2/Iridescence PDF Reader Extreme II.app/Contents/MacOS/Iridescence"
run_vqa "extreme3" "$REPO/artifacts/extreme-v3/Iridescence PDF Reader Extreme III.app/Contents/MacOS/Iridescence"

cat > "$TMPD/imgdiff.swift" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation

func loadRGBA(_ path: String) -> (w: Int, h: Int, bytes: [UInt8])? {
    guard let img = NSImage(contentsOfFile: path),
          let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    let w = cg.width, h = cg.height
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (w, h, buf)
}

func compare(_ aPath: String, _ bPath: String) -> [String: Any] {
    guard let a = loadRGBA(aPath), let b = loadRGBA(bPath) else {
        return ["error": "load_failed"]
    }
    if a.w != b.w || a.h != b.h {
        return ["dim_match": false, "a": "\(a.w)x\(a.h)", "b": "\(b.w)x\(b.h)", "diff_pct": 100.0]
    }
    var diffPixels = 0
    var sumAbs = 0
    let totalPixels = a.w * a.h
    var i = 0
    while i < a.bytes.count {
        let dr = abs(Int(a.bytes[i]) - Int(b.bytes[i]))
        let dg = abs(Int(a.bytes[i+1]) - Int(b.bytes[i+1]))
        let db = abs(Int(a.bytes[i+2]) - Int(b.bytes[i+2]))
        let da = abs(Int(a.bytes[i+3]) - Int(b.bytes[i+3]))
        let m = max(max(dr, dg), max(db, da))
        if m > 4 { diffPixels += 1 }
        sumAbs += dr + dg + db + da
        i += 4
    }
    let diffPct = Double(diffPixels) / Double(max(1, totalPixels)) * 100.0
    let mae = Double(sumAbs) / Double(max(1, a.bytes.count))
    return [
        "dim_match": true,
        "size": "\(a.w)x\(a.h)",
        "diff_pixels_gt4": diffPixels,
        "diff_pct": (diffPct * 1000).rounded() / 1000,
        "mean_abs_channel_diff": (mae * 1000).rounded() / 1000,
    ]
}

let qaRoot = CommandLine.arguments[1]
let outJson = CommandLine.arguments[2]
let fm = FileManager.default
let e3Dir = "\(qaRoot)/extreme3"
let files = ((try? fm.contentsOfDirectory(atPath: e3Dir)) ?? []).filter { $0.hasSuffix(".png") }.sorted()

var screens: [[String: Any]] = []
for f in files {
    let p3 = "\(qaRoot)/extreme3/\(f)"
    let p2 = "\(qaRoot)/extreme2/\(f)"
    let p1 = "\(qaRoot)/extreme1/\(f)"
    let pb = "\(qaRoot)/baseline/\(f)"
    screens.append([
        "screen": f,
        "vs_baseline": compare(pb, p3),
        "vs_extreme1": compare(p1, p3),
        "vs_extreme2": compare(p2, p3),
    ])
}
let payload: [String: Any] = ["screen_count": files.count, "screens": screens]
let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
try data.write(to: URL(fileURLWithPath: outJson), options: .atomic)
print("VisualQA comparison saved -> \(outJson) (\(files.count) screens)")
SWIFT

swiftc -O -swift-version 6 -framework AppKit -framework CoreGraphics "$TMPD/imgdiff.swift" -o "$TMPD/imgdiff"
"$TMPD/imgdiff" "$QA_ROOT" "$OUT_JSON"
python3 - <<PY
import json
d = json.loads(open("$OUT_JSON").read())
print("Screens:", d["screen_count"])
for s in d["screens"]:
    v2 = s["vs_extreme2"].get("diff_pct", -1)
    vb = s["vs_baseline"].get("diff_pct", -1)
    print(f"  {s['screen']:34s} vs_baseline={vb:6.3f}%  vs_extreme2={v2:6.3f}%")
PY
