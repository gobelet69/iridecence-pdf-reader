import AppKit
import CoreGraphics
import CoreVideo
import Darwin
import Foundation
import PDFKit
import Vision

func nowNs() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
func ms(_ dtNs: UInt64) -> Double { Double(dtNs) / 1_000_000.0 }

private let sharedRGB = CGColorSpaceCreateDeviceRGB()
private let sharedGray = CGColorSpaceCreateDeviceGray()

private func makeZeroCopyCGImage(ptr: UnsafeMutableRawPointer, size: Int, width: Int, height: Int, bytesPerRow: Int, colorSpace: CGColorSpace, bitmapInfo: CGBitmapInfo) -> CGImage? {
    // Wait: using a non-freeing data provider because caller owns the reusable scratch buffer
    // across the synchronous VNImageRequestHandler.perform call inside autoreleasepool!
    guard let provider = CGDataProvider(dataInfo: nil, data: ptr, size: size, releaseData: { _, _, _ in }) else {
        return nil
    }
    return CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: (colorSpace.numberOfComponents == 1) ? 8 : 32,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: bitmapInfo,
        provider: provider,
        decode: nil,
        shouldInterpolate: true,
        intent: .defaultIntent
    )
}

@main
enum Phase3OCRProbe {
    static func main() throws {
        let outURL = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/p3_ocr_probe.json")
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("p3_ocr_\(UUID().uuidString)")
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        // Fixture 1: Dense English text page (text_100p.pdf page 0)
        let pdf100URL = URL(fileURLWithPath: "/tmp/iridescence-extreme-fixtures/pdfs/text_100p.pdf")
        let doc100 = PDFDocument(url: pdf100URL)!
        let enPage = doc100.page(at: 0)!

        // Fixture 2: French diacritics + ligatures PDF page
        let frURL = workDir.appendingPathComponent("french_diacritics.pdf")
        var frMedia = CGRect(x: 0, y: 0, width: 612, height: 792)
        if let ctx = CGContext(frURL as CFURL, mediaBox: &frMedia, nil) {
            ctx.beginPDFPage(nil)
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            NSColor.white.setFill()
            frMedia.fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 18),
                .foregroundColor: NSColor.black
            ]
            let lines = [
                "Évaluation de l'architecture adaptative Apple Silicon",
                "Résumé technique : cœur, œuvre, naïve, façade, château",
                "Caractères spéciaux : àâäçéèêëîïôöùûüÿ — 2026",
                "Indexation performante et économie d'énergie réelle."
            ]
            for (i, line) in lines.enumerated() {
                (line as NSString).draw(at: NSPoint(x: 56, y: 680 - CGFloat(i * 40)), withAttributes: attrs)
            }
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
            ctx.closePDF()
        }
        let frDoc = PDFDocument(url: frURL)!
        let frPage = frDoc.page(at: 0)!

        // Fixture 3: Simulated scanned full-page image PDF (1224x1584 rasterized scan)
        let scanURL = workDir.appendingPathComponent("scanned_page.pdf")
        let scanImg = NSImage(size: NSSize(width: 612, height: 792), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 16, weight: .regular),
                .foregroundColor: NSColor.black
            ]
            for row in 0..<24 {
                ("Line \(row + 1): Optical character recognition accuracy verification 2026-12-15" as NSString)
                    .draw(at: NSPoint(x: 42, y: 740 - CGFloat(row * 28)), withAttributes: attrs)
            }
            return true
        }
        let scanDoc = PDFDocument()
        scanDoc.insert(PDFPage(image: scanImg)!, at: 0)
        scanDoc.write(to: scanURL)
        let scanDocReloaded = PDFDocument(url: scanURL)!
        let scanPage = scanDocReloaded.page(at: 0)!

        let fixtures: [(name: String, page: PDFPage, url: URL)] = [
            ("english_dense", enPage, pdf100URL),
            ("french_accents", frPage, frURL),
            ("scanned_full", scanPage, scanURL)
        ]

        // Pre-allocate reusable buffers for zero-copy and CVPixelBuffer paths
        let maxW = 1600, maxH = 2000
        let maxBPR = ((maxW * 4) + 63) & ~63
        let scratchPtr = UnsafeMutableRawPointer.allocate(byteCount: maxBPR * maxH, alignment: 64)
        defer { scratchPtr.deallocate() }

        var cvBGRA: CVPixelBuffer?
        var cvGray: CVPixelBuffer?

        func runVariant(_ variant: String, page: PDFPage, cgDoc: CGPDFDocument?) throws -> (text: String, rasterMs: Double, imgMs: Double, visionMs: Double, totalMs: Double) {
            let tTotal0 = nowNs()
            let bounds = page.bounds(for: .mediaBox)
            let scale: CGFloat = 2.0
            let width = max(1, Int((bounds.width * scale).rounded()))
            let height = max(1, Int((bounds.height * scale).rounded()))

            var rasterMs = 0.0
            var imgMs = 0.0
            var visionMs = 0.0
            var text = ""

            try autoreleasepool {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true

                var handler: VNImageRequestHandler?

                switch variant {
                case "v0_original_cow":
                    let tR0 = nowNs()
                    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sharedRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                    ctx.saveGState()
                    ctx.scaleBy(x: scale, y: scale)
                    page.draw(with: .mediaBox, to: ctx)
                    ctx.restoreGState()
                    rasterMs = ms(nowNs() - tR0)

                    let tI0 = nowNs()
                    let cgImg = ctx.makeImage()!
                    handler = VNImageRequestHandler(cgImage: cgImg, options: [:])
                    imgMs = ms(nowNs() - tI0)

                case "v1_extreme2_malloc":
                    let bpr = ((width * 4) + 63) & ~63
                    let tR0 = nowNs()
                    let pPtr = malloc(bpr * height)!
                    defer { free(pPtr) }
                    let bi = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                    let ctx = CGContext(data: pPtr, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bpr, space: sharedRGB, bitmapInfo: bi)!
                    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                    ctx.saveGState()
                    ctx.scaleBy(x: scale, y: scale)
                    page.draw(with: .mediaBox, to: ctx)
                    ctx.restoreGState()
                    rasterMs = ms(nowNs() - tR0)

                    let tI0 = nowNs()
                    let cgImg = ctx.makeImage()!
                    handler = VNImageRequestHandler(cgImage: cgImg, options: [:])
                    imgMs = ms(nowNs() - tI0)

                case "v2_zerocopy_provider":
                    let bpr = ((width * 4) + 63) & ~63
                    let tR0 = nowNs()
                    let bi = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                    let ctx = CGContext(data: scratchPtr, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bpr, space: sharedRGB, bitmapInfo: bi)!
                    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                    ctx.saveGState()
                    ctx.scaleBy(x: scale, y: scale)
                    page.draw(with: .mediaBox, to: ctx)
                    ctx.restoreGState()
                    rasterMs = ms(nowNs() - tR0)

                    let tI0 = nowNs()
                    let cgImg = makeZeroCopyCGImage(ptr: scratchPtr, size: bpr * height, width: width, height: height, bytesPerRow: bpr, colorSpace: sharedRGB, bitmapInfo: CGBitmapInfo(rawValue: bi))!
                    handler = VNImageRequestHandler(cgImage: cgImg, options: [:])
                    imgMs = ms(nowNs() - tI0)

                case "v3_cvpixelbuffer_bgra":
                    let tR0 = nowNs()
                    if cvBGRA == nil || CVPixelBufferGetWidth(cvBGRA!) != width || CVPixelBufferGetHeight(cvBGRA!) != height {
                        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &cvBGRA)
                    }
                    let pb = cvBGRA!
                    CVPixelBufferLockBaseAddress(pb, [])
                    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
                    let base = CVPixelBufferGetBaseAddress(pb)!
                    let bpr = CVPixelBufferGetBytesPerRow(pb)
                    let bi = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                    let ctx = CGContext(data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bpr, space: sharedRGB, bitmapInfo: bi)!
                    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                    ctx.saveGState()
                    ctx.scaleBy(x: scale, y: scale)
                    page.draw(with: .mediaBox, to: ctx)
                    ctx.restoreGState()
                    rasterMs = ms(nowNs() - tR0)

                    let tI0 = nowNs()
                    handler = VNImageRequestHandler(cvPixelBuffer: pb, options: [:])
                    imgMs = ms(nowNs() - tI0)

                case "v4_cvpixelbuffer_gray8":
                    let tR0 = nowNs()
                    if cvGray == nil || CVPixelBufferGetWidth(cvGray!) != width || CVPixelBufferGetHeight(cvGray!) != height {
                        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_OneComponent8, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &cvGray)
                    }
                    let pb = cvGray!
                    CVPixelBufferLockBaseAddress(pb, [])
                    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
                    let base = CVPixelBufferGetBaseAddress(pb)!
                    let bpr = CVPixelBufferGetBytesPerRow(pb)
                    let ctx = CGContext(data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bpr, space: sharedGray, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
                    ctx.setFillColor(gray: 1.0, alpha: 1.0)
                    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                    ctx.saveGState()
                    ctx.scaleBy(x: scale, y: scale)
                    page.draw(with: .mediaBox, to: ctx)
                    ctx.restoreGState()
                    rasterMs = ms(nowNs() - tR0)

                    let tI0 = nowNs()
                    handler = VNImageRequestHandler(cvPixelBuffer: pb, options: [:])
                    imgMs = ms(nowNs() - tI0)

                case "v5_cgpdf_zerocopy":
                    let bpr = ((width * 4) + 63) & ~63
                    let tR0 = nowNs()
                    let bi = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                    let ctx = CGContext(data: scratchPtr, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bpr, space: sharedRGB, bitmapInfo: bi)!
                    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                    if let cgPg = cgDoc?.page(at: 1) {
                        let xf = cgPg.getDrawingTransform(.mediaBox, rect: CGRect(x: 0, y: 0, width: width, height: height), rotate: 0, preserveAspectRatio: true)
                        ctx.concatenate(xf)
                        ctx.drawPDFPage(cgPg)
                    }
                    rasterMs = ms(nowNs() - tR0)

                    let tI0 = nowNs()
                    let cgImg = makeZeroCopyCGImage(ptr: scratchPtr, size: bpr * height, width: width, height: height, bytesPerRow: bpr, colorSpace: sharedRGB, bitmapInfo: CGBitmapInfo(rawValue: bi))!
                    handler = VNImageRequestHandler(cgImage: cgImg, options: [:])
                    imgMs = ms(nowNs() - tI0)

                default:
                    fatalError("Unknown variant")
                }

                let tV0 = nowNs()
                try handler!.perform([request])
                visionMs = ms(nowNs() - tV0)

                let obs = request.results ?? []
                text = obs.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            }
            let totalMs = ms(nowNs() - tTotal0)
            return (text, rasterMs, imgMs, visionMs, totalMs)
        }

        // Warmup Vision once
        _ = try runVariant("v0_original_cow", page: enPage, cgDoc: CGPDFDocument(pdf100URL as CFURL))

        let variants = ["v0_original_cow", "v1_extreme2_malloc", "v2_zerocopy_provider", "v3_cvpixelbuffer_bgra", "v4_cvpixelbuffer_gray8", "v5_cgpdf_zerocopy"]
        var report: [[String: Any]] = []

        for fx in fixtures {
            let cgDoc = CGPDFDocument(fx.url as CFURL)
            var baselineText = ""
            var perVariant: [String: (r: [Double], i: [Double], v: [Double], t: [Double], text: String)] = [:]
            for v in variants { perVariant[v] = ([], [], [], [], "") }

            for _ in 0..<5 {
                for v in variants {
                    let res = try runVariant(v, page: fx.page, cgDoc: cgDoc)
                    perVariant[v]!.r.append(res.rasterMs)
                    perVariant[v]!.i.append(res.imgMs)
                    perVariant[v]!.v.append(res.visionMs)
                    perVariant[v]!.t.append(res.totalMs)
                    perVariant[v]!.text = res.text
                    if v == "v0_original_cow" && baselineText.isEmpty {
                        baselineText = res.text
                    }
                }
            }
            for v in variants {
                let d = perVariant[v]!
                let med = { (arr: [Double]) -> Double in (arr.sorted()[2] * 100).rounded() / 100 }
                let exactMatch = (d.text == baselineText)
                report.append([
                    "fixture": fx.name,
                    "variant": v,
                    "raster_median_ms": med(d.r),
                    "img_median_ms": med(d.i),
                    "vision_median_ms": med(d.v),
                    "total_median_ms": med(d.t),
                    "exact_text_match_v0": exactMatch,
                    "char_count": d.text.count,
                    "baseline_char_count": baselineText.count,
                ])
            }
        }

        let jData = try JSONSerialization.data(withJSONObject: ["rounds": 5, "results": report], options: [.prettyPrinted, .sortedKeys])
        try jData.write(to: outURL, options: .atomic)
        print("OCR_PROBE_DONE -> \(outURL.path)")
    }
}
