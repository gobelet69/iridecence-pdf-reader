import Accelerate
import CoreGraphics
import Foundation
import Metal
import MetalPerformanceShaders
import PDFKit

func measureMs(reps: Int = 20, _ block: () -> Void) -> (median: Double, mean: Double) {
    block() // warmup
    var samples: [Double] = []
    samples.reserveCapacity(reps)
    for _ in 0..<reps {
        let t0 = CFAbsoluteTimeGetCurrent()
        block()
        samples.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
    }
    samples.sort()
    let median = samples.count % 2 == 0
        ? 0.5 * (samples[samples.count / 2 - 1] + samples[samples.count / 2])
        : samples[samples.count / 2]
    let mean = samples.reduce(0, +) / Double(samples.count)
    return (median, mean)
}

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: gpu_vimage_eval <pdf_path> [out_csv]\n", stderr)
    exit(2)
}

let pdfPath = CommandLine.arguments[1]
let outCSV = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : nil
guard let cgDoc = CGPDFDocument(URL(fileURLWithPath: pdfPath) as CFURL),
      let page = cgDoc.page(at: 1) else {
    fputs("Failed to open PDF page\n", stderr)
    exit(1)
}

let mediaBox = page.getBoxRect(.mediaBox)
let cs = CGColorSpaceCreateDeviceRGB()
let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

// Target thumbnail size: 160x208 (matching PDFPageThumbnailController Retina 2x)
let thumbW = 160, thumbH = 208
// Source full raster (e.g. 2x DPI page for OCR / downscale): 1224x1584
let fullW = 1224, fullH = 1584

// Method A: Direct CGPDFPage draw at thumbnail size (what PDFPageThumbnailController does today)
let directStats = measureMs(reps: 25) {
    guard let ctx = CGContext(data: nil, width: thumbW, height: thumbH, bitsPerComponent: 8, bytesPerRow: thumbW * 4, space: cs, bitmapInfo: bitmapInfo) else { return }
    ctx.setFillColor(.white)
    ctx.fill(CGRect(x: 0, y: 0, width: thumbW, height: thumbH))
    let sx = CGFloat(thumbW) / mediaBox.width
    let sy = CGFloat(thumbH) / mediaBox.height
    ctx.scaleBy(x: sx, y: sy)
    ctx.drawPDFPage(page)
    _ = ctx.makeImage()
}

// Pre-render high-res buffer once to isolate pure downscale cost (CGContext vs vImage vs Metal MPS)
guard let srcCtx = CGContext(data: nil, width: fullW, height: fullH, bitsPerComponent: 8, bytesPerRow: fullW * 4, space: cs, bitmapInfo: bitmapInfo) else {
    exit(1)
}
srcCtx.setFillColor(.white)
srcCtx.fill(CGRect(x: 0, y: 0, width: fullW, height: fullH))
srcCtx.scaleBy(x: CGFloat(fullW) / mediaBox.width, y: CGFloat(fullH) / mediaBox.height)
srcCtx.drawPDFPage(page)
guard let srcImage = srcCtx.makeImage(), let srcData = srcCtx.data else { exit(1) }

let cgDownscaleStats = measureMs(reps: 25) {
    guard let dst = CGContext(data: nil, width: thumbW, height: thumbH, bitsPerComponent: 8, bytesPerRow: thumbW * 4, space: cs, bitmapInfo: bitmapInfo) else { return }
    dst.interpolationQuality = .high
    dst.draw(srcImage, in: CGRect(x: 0, y: 0, width: thumbW, height: thumbH))
    _ = dst.makeImage()
}

let dstData = UnsafeMutableRawPointer.allocate(byteCount: thumbW * 4 * thumbH, alignment: 64)
defer { dstData.deallocate() }
var vSrc = vImage_Buffer(data: srcData, height: vImagePixelCount(fullH), width: vImagePixelCount(fullW), rowBytes: fullW * 4)
var vDst = vImage_Buffer(data: dstData, height: vImagePixelCount(thumbH), width: vImagePixelCount(thumbW), rowBytes: thumbW * 4)

let vImageStats = measureMs(reps: 25) {
    vImageScale_ARGB8888(&vSrc, &vDst, nil, vImage_Flags(kvImageHighQualityResampling))
}

var metalMedian = -1.0
var metalMean = -1.0
if let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() {
    let srcDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: fullW, height: fullH, mipmapped: false)
    srcDesc.usage = .shaderRead
    let dstDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: thumbW, height: thumbH, mipmapped: false)
    dstDesc.usage = [.shaderWrite, .shaderRead]
    if let srcTex = device.makeTexture(descriptor: srcDesc),
       let dstTex = device.makeTexture(descriptor: dstDesc) {
        srcTex.replace(region: MTLRegionMake2D(0, 0, fullW, fullH), mipmapLevel: 0, withBytes: srcData, bytesPerRow: fullW * 4)
        let scaler = MPSImageLanczosScale(device: device)
        let mStats = measureMs(reps: 25) {
            guard let cmd = queue.makeCommandBuffer() else { return }
            scaler.encode(commandBuffer: cmd, sourceTexture: srcTex, destinationTexture: dstTex)
            cmd.commit()
            cmd.waitUntilCompleted()
        }
        metalMedian = mStats.median
        metalMean = mStats.mean
    }
}

print(String(format: "Direct CGPDFPage->160x208:   median=%.3f ms  mean=%.3f ms", directStats.median, directStats.mean))
print(String(format: "CGContext downscale 1224->160: median=%.3f ms  mean=%.3f ms", cgDownscaleStats.median, cgDownscaleStats.mean))
print(String(format: "vImageScale_ARGB8888 HQ:     median=%.3f ms  mean=%.3f ms", vImageStats.median, vImageStats.mean))
print(String(format: "MPSImageLanczosScale GPU:    median=%.3f ms  mean=%.3f ms", metalMedian, metalMean))

if let outCSV {
    let csv = """
    method,median_ms,mean_ms
    direct_cgpdfpage_160x208,\(String(format: "%.4f", directStats.median)),\(String(format: "%.4f", directStats.mean))
    cgcontext_downscale_1224_to_160,\(String(format: "%.4f", cgDownscaleStats.median)),\(String(format: "%.4f", cgDownscaleStats.mean))
    vimage_scale_argb8888_hq,\(String(format: "%.4f", vImageStats.median)),\(String(format: "%.4f", vImageStats.mean))
    metal_mps_lanczos,\(String(format: "%.4f", metalMedian)),\(String(format: "%.4f", metalMean))
    """
    try? csv.write(toFile: outCSV, atomically: true, encoding: .utf8)
}
