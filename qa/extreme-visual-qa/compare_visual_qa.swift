import AppKit
import CryptoKit
import Foundation

struct PNGComparison: Encodable {
    let file: String
    let sameSize: Bool
    let width: Int
    let height: Int
    let byteIdentical: Bool
    let mae_0_255: Double
    let diffPixelsGt5Pct: Double
}

struct DiffReport: Encodable {
    let baselinePNGCount: Int
    let extremePNGCount: Int
    let missingInExtreme: [String]
    let extraInExtreme: [String]
    let maxMAE: Double
    let maxDiffPctGt5: Double
    let identicalCount: Int
    let baselineLayoutFailureCount: Int
    let extremeLayoutFailureCount: Int
    let comparisons: [PNGComparison]
}

func loadRGBA(_ url: URL) -> (width: Int, height: Int, bytes: [UInt8], rawData: Data)? {
    guard let data = try? Data(contentsOf: url),
          let rep = NSBitmapImageRep(data: data),
          let cg = rep.cgImage else { return nil }
    let w = cg.width
    let h = cg.height
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    let cs = CGColorSpaceCreateDeviceRGB()
    let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info) else {
        return nil
    }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (w, h, buf, data)
}

guard CommandLine.arguments.count >= 4 else { exit(2) }
let baseDir = URL(fileURLWithPath: CommandLine.arguments[1])
let extDir = URL(fileURLWithPath: CommandLine.arguments[2])
let outJSON = URL(fileURLWithPath: CommandLine.arguments[3])

let fm = FileManager.default
let basePNGs = (try? fm.contentsOfDirectory(atPath: baseDir.path))?.filter { $0.hasSuffix(".png") }.sorted() ?? []
let extPNGs = (try? fm.contentsOfDirectory(atPath: extDir.path))?.filter { $0.hasSuffix(".png") }.sorted() ?? []
let extSet = Set(extPNGs)
let baseSet = Set(basePNGs)

let missing = basePNGs.filter { !extSet.contains($0) }
let extra = extPNGs.filter { !baseSet.contains($0) }

var rows: [PNGComparison] = []
var identical = 0
for name in basePNGs where extSet.contains(name) {
    guard let b = loadRGBA(baseDir.appendingPathComponent(name)),
          let e = loadRGBA(extDir.appendingPathComponent(name)) else { continue }
    let sameSize = (b.width == e.width && b.height == e.height)
    if !sameSize {
        rows.append(PNGComparison(file: name, sameSize: false, width: e.width, height: e.height, byteIdentical: false, mae_0_255: -1, diffPixelsGt5Pct: 100))
        continue
    }
    let byteIdent = (b.rawData == e.rawData)
    if byteIdent { identical += 1 }
    let pxCount = b.width * b.height
    var absSum: UInt64 = 0
    var gt5 = 0
    for i in 0..<pxCount {
        let p = i * 4
        let dr = abs(Int(b.bytes[p]) - Int(e.bytes[p]))
        let dg = abs(Int(b.bytes[p + 1]) - Int(e.bytes[p + 1]))
        let db = abs(Int(b.bytes[p + 2]) - Int(e.bytes[p + 2]))
        let da = abs(Int(b.bytes[p + 3]) - Int(e.bytes[p + 3]))
        absSum += UInt64(dr + dg + db + da)
        if max(max(dr, dg), max(db, da)) > 5 { gt5 += 1 }
    }
    let mae = Double(absSum) / Double(pxCount * 4)
    let pct = (Double(gt5) / Double(pxCount)) * 100.0
    rows.append(PNGComparison(
        file: name,
        sameSize: true,
        width: b.width,
        height: b.height,
        byteIdentical: byteIdent,
        mae_0_255: (mae * 10000).rounded() / 10000,
        diffPixelsGt5Pct: (pct * 10000).rounded() / 10000
    ))
}

func failureCount(_ url: URL) -> Int {
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let arr = obj["failures"] as? [Any] else { return -1 }
    return arr.count
}

let bFail = failureCount(baseDir.appendingPathComponent("window-layout.json"))
let eFail = failureCount(extDir.appendingPathComponent("window-layout.json"))
let maxMAE = rows.filter(\.sameSize).map(\.mae_0_255).max() ?? -1
let maxPct = rows.filter(\.sameSize).map(\.diffPixelsGt5Pct).max() ?? -1

let report = DiffReport(
    baselinePNGCount: basePNGs.count,
    extremePNGCount: extPNGs.count,
    missingInExtreme: missing,
    extraInExtreme: extra,
    maxMAE: maxMAE,
    maxDiffPctGt5: maxPct,
    identicalCount: identical,
    baselineLayoutFailureCount: bFail,
    extremeLayoutFailureCount: eFail,
    comparisons: rows
)

let enc = JSONEncoder()
enc.outputFormatting = [.prettyPrinted, .sortedKeys]
if let out = try? enc.encode(report) {
    try? out.write(to: outJSON)
}

print("Compared \(rows.count) PNG pairs: missing=\(missing.count), identical=\(identical), max_mae=\(String(format: "%.4f", maxMAE))/255, max_diff_gt5=\(String(format: "%.4f", maxPct))%, layout_failures(base=\(bFail), extreme=\(eFail))")
for r in rows where r.diffPixelsGt5Pct > 0.05 || !r.sameSize {
    print("  delta \(r.file): mae=\(r.mae_0_255)/255, diff>5=\(r.diffPixelsGt5Pct)%")
}
