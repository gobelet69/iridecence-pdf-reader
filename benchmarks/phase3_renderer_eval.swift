import AppKit
import CoreGraphics
import Darwin
import Foundation
import Metal
import PDFKit
#if canImport(IridescenceNativeCore)
import IridescenceNativeCore
#endif

struct EvalMem {
    let physMB: Double
    let peakMB: Double
    let ports: Int
    let cpuS: Double

    static func capture() -> EvalMem {
        var vm = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount)
            }
        }
        let phys = (kr == KERN_SUCCESS) ? Double(vm.phys_footprint) / 1048576.0 : 0
        #if os(macOS)
        let peak = (kr == KERN_SUCCESS) ? Double(max(vm.phys_footprint, UInt64(max(0, vm.ledger_phys_footprint_peak)))) / mb : phys
        #else
        let peak = phys
        #endif

        var names: mach_port_name_array_t?
        var types: mach_port_type_array_t?
        var nCnt: mach_msg_type_number_t = 0
        var tCnt: mach_msg_type_number_t = 0
        var ports = 0
        if mach_port_names(mach_task_self_, &names, &nCnt, &types, &tCnt) == KERN_SUCCESS {
            ports = Int(nCnt)
            if let n = names { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: n)), vm_size_t(Int(nCnt) * MemoryLayout<mach_port_name_t>.size)) }
            if let t = types { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: t)), vm_size_t(Int(tCnt) * MemoryLayout<mach_port_type_t>.size)) }
        }
        var ru = rusage()
        getrusage(RUSAGE_SELF, &ru)
        let cpu = Double(ru.ru_utime.tv_sec + ru.ru_stime.tv_sec) + Double(ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1e6
        return EvalMem(physMB: phys, peakMB: peak, ports: ports, cpuS: cpu)
    }
    private static let mb = 1048576.0
}

func percentile(_ sorted: [Double], _ p: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
    return (sorted[idx] * 100.0).rounded() / 100.0
}

@MainActor
func pump(_ dt: TimeInterval) {
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(dt))
}

@main
enum Phase3RendererEval {
    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count >= 3 else {
            fputs("Usage: phase3_renderer_eval <arch: A|B|C|D|E> <out_json>\n", stderr)
            exit(2)
        }
        let arch = CommandLine.arguments[1]
        let outURL = URL(fileURLWithPath: CommandLine.arguments[2])

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()

        let fixtures = URL(fileURLWithPath: "/tmp/iridescence-extreme-fixtures")
        let pdf100URL = fixtures.appendingPathComponent("pdfs/text_100p.pdf")
        let pdf500URL = fixtures.appendingPathComponent("pdfs/text_500p.pdf")
        var result: [String: Any] = ["arch": arch]

        switch arch {
        case "A":
            // Arch A: PDFKit optimized (single PDFView, PDFDestination navigation, autoScales=false during zoom)
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            let pv = PDFView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
            pv.autoScales = false
            pv.scaleFactor = 1.0
            pv.displayMode = .singlePageContinuous
            pv.displaysPageBreaks = true
            win.contentView = pv
            win.orderBack(nil)

            let doc100 = PDFDocument(url: pdf100URL)!
            let doc500 = PDFDocument(url: pdf500URL)!
            let m0 = EvalMem.capture()
            var jumpLatencies: [Double] = []
            for cycle in 0..<5 {
                let doc = (cycle % 2 == 0) ? doc100 : doc500
                pv.document = doc
                pv.layoutDocumentView()
                for j in 0..<50 {
                    let pIdx = (j * 2) % doc.pageCount
                    if let pg = doc.page(at: pIdx) {
                        let t0 = DispatchTime.now().uptimeNanoseconds
                        pv.navigateCleanly(to: pg)
                        CATransaction.flush()
                        let dt = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
                        jumpLatencies.append(dt)
                    }
                    if j % 3 == 0 {
                        pv.scaleFactor = 1.0 + CGFloat((j / 3) % 4) * 0.25
                    }
                }
                pv.document = nil
                pump(0.02)
            }
            let m1 = EvalMem.capture()
            jumpLatencies.sort()
            result["jumps"] = jumpLatencies.count
            result["p50_ms"] = percentile(jumpLatencies, 0.50)
            result["p95_ms"] = percentile(jumpLatencies, 0.95)
            result["p99_ms"] = percentile(jumpLatencies, 0.99)
            result["phys_start_mb"] = (m0.physMB * 100).rounded() / 100
            result["phys_end_mb"] = (m1.physMB * 100).rounded() / 100
            result["peak_mb"] = (m1.peakMB * 100).rounded() / 100
            result["port_delta"] = m1.ports - m0.ports
            result["cpu_delta_s"] = ((m1.cpuS - m0.cpuS) * 1000).rounded() / 1000
            win.contentView = nil
            win.close()

        case "B":
            // Arch B: CoreGraphics CGPDFDocument + CGContext reusable buffer vs per-call CGContext (50 full pages 2x + 120 thumbs)
            let cgDoc = CGPDFDocument(pdf500URL as CFURL)!
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

            // B1: Full-page 2x Retina render (50 pages) into reusable buffer + zero-copy CGDataProvider
            let w = 1224, h = 1584 // Letter @ 2x
            let bpr = ((w * 4) + 63) & ~63
            let bufSize = bpr * h
            let scratch = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 64)
            defer { scratch.deallocate() }
            let m0 = EvalMem.capture()
            var fullLatencies: [Double] = []
            for i in 0..<50 {
                guard let pg = cgDoc.page(at: (i * 5) + 1) else { continue }
                let t0 = DispatchTime.now().uptimeNanoseconds
                if let ctx = CGContext(data: scratch, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: colorSpace, bitmapInfo: bitmapInfo) {
                    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                    let xf = pg.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: w, height: h), rotate: 0, preserveAspectRatio: true)
                    ctx.concatenate(xf)
                    ctx.drawPDFPage(pg)
                    _ = ctx.makeImage()
                }
                fullLatencies.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0)
            }
            let m1 = EvalMem.capture()
            fullLatencies.sort()

            // B2: Thumbnail benchmark (120 thumbnails): fresh CGContext vs reusable scratch CGContext
            let tw = 212, th = 272, tbpr = ((tw * 4) + 63) & ~63
            var freshThumbLat: [Double] = []
            let mt0 = EvalMem.capture()
            for i in 0..<120 {
                guard let pg = cgDoc.page(at: (i % 100) + 1) else { continue }
                let t0 = DispatchTime.now().uptimeNanoseconds
                if let ctx = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: tw * 4, space: colorSpace, bitmapInfo: bitmapInfo) {
                    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: tw, height: th))
                    ctx.concatenate(pg.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: tw, height: th), rotate: 0, preserveAspectRatio: true))
                    ctx.drawPDFPage(pg)
                    _ = ctx.makeImage()
                }
                freshThumbLat.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0)
            }
            let mt1 = EvalMem.capture()
            freshThumbLat.sort()

            let tScratch = UnsafeMutableRawPointer.allocate(byteCount: tbpr * th, alignment: 64)
            defer { tScratch.deallocate() }
            var reuseThumbLat: [Double] = []
            let mr0 = EvalMem.capture()
            for i in 0..<120 {
                guard let pg = cgDoc.page(at: (i % 100) + 1) else { continue }
                let t0 = DispatchTime.now().uptimeNanoseconds
                if let ctx = CGContext(data: tScratch, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: tbpr, space: colorSpace, bitmapInfo: bitmapInfo) {
                    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: tw, height: th))
                    ctx.concatenate(pg.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: tw, height: th), rotate: 0, preserveAspectRatio: true))
                    ctx.drawPDFPage(pg)
                    _ = ctx.makeImage()
                }
                reuseThumbLat.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0)
            }
            let mr1 = EvalMem.capture()
            reuseThumbLat.sort()

            result["fullpage_50_p50_ms"] = percentile(fullLatencies, 0.50)
            result["fullpage_50_p95_ms"] = percentile(fullLatencies, 0.95)
            result["fullpage_phys_delta_mb"] = ((m1.physMB - m0.physMB) * 100).rounded() / 100
            result["fullpage_port_delta"] = m1.ports - m0.ports
            result["fullpage_cpu_s"] = ((m1.cpuS - m0.cpuS) * 1000).rounded() / 1000
            result["thumb120_fresh_total_ms"] = (freshThumbLat.reduce(0, +) * 100).rounded() / 100
            result["thumb120_fresh_phys_delta_mb"] = ((mt1.physMB - mt0.physMB) * 100).rounded() / 100
            result["thumb120_reuse_total_ms"] = (reuseThumbLat.reduce(0, +) * 100).rounded() / 100
            result["thumb120_reuse_phys_delta_mb"] = ((mr1.physMB - mr0.physMB) * 100).rounded() / 100
            result["functional_gaps"] = [
                "No native PDFView text selection / PDFSelection",
                "No built-in PDFAnnotation editing/hit-testing",
                "No AcroForm widget interaction",
                "No automatic PDF link / outline destination handling",
                "No built-in PDFKit NSAccessibility text tree"
            ]

        case "C":
            // Arch C: Metal unified-memory MTLTexture upload + blit/scale pass vs CoreGraphics CALayer baseline
            guard let device = MTLCreateSystemDefaultDevice(),
                  let queue = device.makeCommandQueue() else {
                result["error"] = "Metal unavailable"
                break
            }
            let cgDoc = CGPDFDocument(pdf500URL as CFURL)!
            let w = 1224, h = 1584
            let bpr = ((w * 4) + 63) & ~63
            let byteCount = bpr * h
            // Allocate page-aligned unified memory buffer for zero-copy MTLBuffer/MTLTexture on Apple Silicon
            var rawPtr: UnsafeMutableRawPointer?
            posix_memalign(&rawPtr, 16384, byteCount)
            guard let bufPtr = rawPtr else { break }
            defer { free(bufPtr) }

            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
            desc.storageMode = .shared
            desc.usage = [.shaderRead]
            let srcTex = device.makeTexture(descriptor: desc)!

            let dstDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
            dstDesc.storageMode = .private
            dstDesc.usage = [.shaderRead, .renderTarget]
            let dstTex = device.makeTexture(descriptor: dstDesc)!

            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

            let m0 = EvalMem.capture()
            var renderUploadLat: [Double] = []
            for i in 0..<50 {
                guard let pg = cgDoc.page(at: (i * 5) + 1) else { continue }
                let t0 = DispatchTime.now().uptimeNanoseconds
                if let ctx = CGContext(data: bufPtr, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: colorSpace, bitmapInfo: bitmapInfo) {
                    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                    ctx.concatenate(pg.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: w, height: h), rotate: 0, preserveAspectRatio: true))
                    ctx.drawPDFPage(pg)
                }
                srcTex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: bufPtr, bytesPerRow: bpr)
                if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
                    blit.copy(from: srcTex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: w, height: h, depth: 1),
                              to: dstTex, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
                    blit.endEncoding()
                    cb.commit()
                    cb.waitUntilCompleted()
                }
                renderUploadLat.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0)
            }
            let m1 = EvalMem.capture()
            renderUploadLat.sort()
            result["gpu_name"] = device.name
            result["has_unified_memory"] = device.hasUnifiedMemory
            result["fullpage_50_metal_p50_ms"] = percentile(renderUploadLat, 0.50)
            result["fullpage_50_metal_p95_ms"] = percentile(renderUploadLat, 0.95)
            result["phys_start_mb"] = (m0.physMB * 100).rounded() / 100
            result["phys_end_mb"] = (m1.physMB * 100).rounded() / 100
            result["peak_mb"] = (m1.peakMB * 100).rounded() / 100
            result["port_delta"] = m1.ports - m0.ports
            result["cpu_delta_s"] = ((m1.cpuS - m0.cpuS) * 1000).rounded() / 1000

        case "D":
            // Arch D: Virtualized viewport + directional prefetch (+1/-1) with cooperative cancellation vs uncanceled queue
            let cgDoc = CGPDFDocument(pdf500URL as CFURL)!
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            let tw = 212, th = 272

            // Simulate rapid scroll across 40 positions (jumping 10 pages at a time, 2ms apart)
            let jumps = stride(from: 0, to: 400, by: 10).map { $0 }
            let renderOne: @Sendable (Int) -> Void = { pIdx in
                autoreleasepool {
                    guard let doc = CGPDFDocument(pdf500URL as CFURL), let pg = doc.page(at: pIdx + 1) else { return }
                    if let ctx = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: tw * 4, space: colorSpace, bitmapInfo: bitmapInfo) {
                        ctx.concatenate(pg.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: tw, height: th), rotate: 0, preserveAspectRatio: true))
                        ctx.drawPDFPage(pg)
                        _ = ctx.makeImage()
                    }
                }
            }
            _ = cgDoc

            // Uncanceled queue: enqueues all 3 pages [p-1, p, p+1] per jump (120 renders)
            final class GenBox: @unchecked Sendable {
                let lock = NSLock()
                var gen = 0
                var rendered = 0
                var skipped = 0
                var uncancelled = 0
            }
            let box = GenBox()
            let q1 = DispatchQueue(label: "archD.uncancelled")
            let t1 = DispatchTime.now().uptimeNanoseconds
            let mU0 = EvalMem.capture()
            let grp1 = DispatchGroup()
            for j in jumps {
                for off in [-1, 0, 1] where (j + off) >= 0 && (j + off) < 500 {
                    grp1.enter()
                    q1.async {
                        renderOne(j + off)
                        box.lock.lock()
                        box.uncancelled += 1
                        box.lock.unlock()
                        grp1.leave()
                    }
                }
                usleep(2000)
            }
            grp1.wait()
            let uncancelledMs = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1_000_000.0
            let mU1 = EvalMem.capture()

            // Canceled generation-guarded queue: drops stale pages once viewport advances
            let q2 = DispatchQueue(label: "archD.cancelled")
            let t2 = DispatchTime.now().uptimeNanoseconds
            let mC0 = EvalMem.capture()
            let grp2 = DispatchGroup()
            for j in jumps {
                box.lock.lock()
                box.gen += 1
                let myGen = box.gen
                box.lock.unlock()
                for off in [0, 1, -1] where (j + off) >= 0 && (j + off) < 500 {
                    grp2.enter()
                    q2.async {
                        box.lock.lock()
                        let active = (box.gen == myGen)
                        if !active { box.skipped += 1 }
                        box.lock.unlock()
                        if active {
                            renderOne(j + off)
                            box.lock.lock()
                            box.rendered += 1
                            box.lock.unlock()
                        }
                        grp2.leave()
                    }
                }
                usleep(2000)
            }
            grp2.wait()
            let cancelledMs = Double(DispatchTime.now().uptimeNanoseconds - t2) / 1_000_000.0
            let mC1 = EvalMem.capture()

            result["uncancelled_renders"] = box.uncancelled
            result["uncancelled_wall_ms"] = (uncancelledMs * 100).rounded() / 100
            result["uncancelled_cpu_s"] = ((mU1.cpuS - mU0.cpuS) * 1000).rounded() / 1000
            result["cancelled_renders"] = box.rendered
            result["cancelled_skipped"] = box.skipped
            result["cancelled_wall_ms"] = (cancelledMs * 100).rounded() / 100
            result["cancelled_cpu_s"] = ((mC1.cpuS - mC0.cpuS) * 1000).rounded() / 1000

        case "E":
            // Arch E: Helper isolation cost sweep across workspace sizes and worker counts
            let heavyWS = fixtures.deletingLastPathComponent().appendingPathComponent("iridescence-phase2-heavy-ws")
            let ws1000 = fixtures.appendingPathComponent("workspace_1000")
            let fm = FileManager.default
            let tmpWork = fm.temporaryDirectory.appendingPathComponent("p3_archE_\(UUID().uuidString)")
            try fm.createDirectory(at: tmpWork, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmpWork) }

            func makeSubsetWS(name: String, count: Int) throws -> URL {
                let dir = tmpWork.appendingPathComponent(name)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let srcFiles = WorkspaceNode.collectAllPDFEntries(in: heavyWS.path).prefix(count)
                for (i, e) in srcFiles.enumerated() {
                    let dst = dir.appendingPathComponent("\(i)_\(URL(fileURLWithPath: e.path).lastPathComponent)")
                    try fm.copyItem(at: URL(fileURLWithPath: e.path), to: dst)
                }
                return dir
            }

            let tinyWS = try makeSubsetWS(name: "tiny_5", count: 5)
            let smallWS = try makeSubsetWS(name: "small_15", count: 15)
            let medWS = try makeSubsetWS(name: "med_40", count: 40)

            var matrix: [[String: Any]] = []
            for (label, wsURL) in [("tiny_5", tinyWS), ("small_15", smallWS), ("med_40", medWS), ("heavy_300", heavyWS), ("ws_1000", ws1000)] {
                for mode in ["inprocess", "helper"] {
                    let cacheDir = tmpWork.appendingPathComponent("cache_\(label)_\(mode)")
                    let legacyCache = cacheDir.appendingPathComponent("legacy.bin")
                    setenv("IRIDESCENCE_INDEXER_MODE", mode, 1)
                    setenv("IRIDESCENCE_INDEXER_STATS", "1", 1)
                    let idx = WorkspaceIndex()
                    let m0 = EvalMem.capture()
                    let t0 = DispatchTime.now().uptimeNanoseconds
                    let gen = idx.beginWorkspace()
                    idx.indexWorkspaceDirectory(wsURL.path, generation: gen, legacyCache: legacyCache)
                    let wallMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
                    let m1 = EvalMem.capture()
                    let docs = WorkspaceNode.collectAllPDFEntries(in: wsURL.path).count
                    matrix.append([
                        "workspace": label,
                        "mode": mode,
                        "docs": docs,
                        "wall_ms": (wallMs * 100).rounded() / 100,
                        "gui_phys_after_mb": (m1.physMB * 100).rounded() / 100,
                        "gui_phys_delta_mb": ((m1.physMB - m0.physMB) * 100).rounded() / 100,
                        "gui_peak_mb": (m1.peakMB * 100).rounded() / 100,
                        "gui_cpu_s": ((m1.cpuS - m0.cpuS) * 1000).rounded() / 1000,
                    ])
                }
            }

            // Worker count sweep on heavy_300 in helper mode
            var workerSweep: [[String: Any]] = []
            setenv("IRIDESCENCE_INDEXER_MODE", "helper", 1)
            for workers in [1, 2, 3, 4, 6, 8] {
                setenv("IRIDESCENCE_INDEX_WORKERS", "\(workers)", 1)
                var runsMs: [Double] = []
                for r in 0..<2 {
                    let cacheDir = tmpWork.appendingPathComponent("w_\(workers)_\(r)")
                    let idx = WorkspaceIndex()
                    let t0 = DispatchTime.now().uptimeNanoseconds
                    let gen = idx.beginWorkspace()
                    idx.indexWorkspaceDirectory(heavyWS.path, generation: gen, legacyCache: cacheDir.appendingPathComponent("legacy.bin"))
                    runsMs.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0)
                }
                workerSweep.append([
                    "workers": workers,
                    "r1_ms": (runsMs[0] * 100).rounded() / 100,
                    "r2_ms": (runsMs[1] * 100).rounded() / 100,
                    "median_ms": ((runsMs.reduce(0, +) / 2.0) * 100).rounded() / 100,
                ])
            }
            unsetenv("IRIDESCENCE_INDEX_WORKERS")
            unsetenv("IRIDESCENCE_INDEXER_MODE")
            result["matrix"] = matrix
            result["heavy300_helper_worker_sweep"] = workerSweep

        default:
            fatalError("Unknown arch \(arch)")
        }

        let jData = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        try jData.write(to: outURL, options: .atomic)
        print("ARCH_\(arch)_DONE -> \(outURL.lastPathComponent)")
    }
}
