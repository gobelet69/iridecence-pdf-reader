import AppKit
import Darwin
import Foundation
import PDFKit
#if canImport(IridescenceNativeCore)
import IridescenceNativeCore
#endif

struct ProbeMem {
    let physMB: Double
    let peakMB: Double
    let resMB: Double
    let compressedMB: Double
    let internalMB: Double
    let machPorts: Int
    let threads: Int

    static func capture() -> ProbeMem {
        var vm = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount)
            }
        }
        let mb = 1048576.0
        let phys = (kr == KERN_SUCCESS) ? Double(vm.phys_footprint) / mb : 0
        #if os(macOS)
        let peak = (kr == KERN_SUCCESS) ? Double(max(vm.phys_footprint, UInt64(max(0, vm.ledger_phys_footprint_peak)))) / mb : phys
        #else
        let peak = phys
        #endif
        let res = (kr == KERN_SUCCESS) ? Double(vm.resident_size) / mb : 0
        let comp = (kr == KERN_SUCCESS) ? Double(vm.compressed) / mb : 0
        let intr = (kr == KERN_SUCCESS) ? Double(vm.internal) / mb : 0

        var names: mach_port_name_array_t?
        var types: mach_port_type_array_t?
        var nCnt: mach_msg_type_number_t = 0
        var tCnt: mach_msg_type_number_t = 0
        var ports = 0
        if mach_port_names(mach_task_self_, &names, &nCnt, &types, &tCnt) == KERN_SUCCESS {
            ports = Int(nCnt)
            if let n = names {
                vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: n)), vm_size_t(Int(nCnt) * MemoryLayout<mach_port_name_t>.size))
            }
            if let t = types {
                vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: t)), vm_size_t(Int(tCnt) * MemoryLayout<mach_port_type_t>.size))
            }
        }

        var tList: thread_act_array_t?
        var thCnt: mach_msg_type_number_t = 0
        var threads = 0
        if task_threads(mach_task_self_, &tList, &thCnt) == KERN_SUCCESS {
            threads = Int(thCnt)
            if let tl = tList {
                vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: tl)), vm_size_t(Int(thCnt) * MemoryLayout<thread_act_t>.size))
            }
        }
        return ProbeMem(physMB: phys, peakMB: peak, resMB: res, compressedMB: comp, internalMB: intr, machPorts: ports, threads: threads)
    }
}

func spin(_ seconds: TimeInterval = 0.015) {
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(seconds))
}

func runVmmapSummary() -> [String: String] {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/vmmap")
    p.arguments = ["--summary", "\(getpid())"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do {
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let s = String(line)
            if s.contains("IOSurface") || s.contains("IOKit") || s.contains("CG image") || s.contains("CoreAnimation") || s.contains("MALLOC_SMALL") || s.contains("MALLOC_TINY") || s.contains("MALLOC_LARGE") || s.contains("TOTAL") {
                out[String(s.prefix(24)).trimmingCharacters(in: .whitespaces)] = s.trimmingCharacters(in: .whitespaces)
            }
        }
        return out
    } catch {
        return [:]
    }
}

@MainActor
func countLayerTree(_ layer: CALayer?) -> Int {
    guard let layer else { return 0 }
    var c = 1
    if let subs = layer.sublayers {
        for s in subs { c += countLayerTree(s) }
    }
    return c
}

@MainActor
func makeHostedPDFView(window: NSWindow) -> PDFView {
    window.isReleasedWhenClosed = false
    let pv = PDFView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
    pv.autoScales = true
    pv.displayMode = .singlePageContinuous
    pv.displaysPageBreaks = true
    pv.wantsLayer = true
    window.contentView = pv
    window.orderBack(nil)
    return pv
}

@main
enum Phase3PDFKitProbe {
    @MainActor
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()

        let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/p3_pdfkit_probe_out")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let pdf100URL = URL(fileURLWithPath: "/tmp/iridescence-extreme-fixtures/pdfs/text_100p.pdf")
        let pdf500URL = URL(fileURLWithPath: "/tmp/iridescence-extreme-fixtures/pdfs/text_500p.pdf")

        var results: [String: Any] = [:]

        // 1. Navigation Variants Comparison (isolated fresh PDFView in offscreen NSWindow per variant)
        fputs("PROBE: step 1 nav variants\n", stderr)
        var navVariants: [[String: Any]] = []
        for variant in ["go_page", "go_destination", "go_rect", "direct_scrollview"] {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            let pv = makeHostedPDFView(window: win)
            let doc = PDFDocument(url: pdf100URL)!
            pv.document = doc
            pv.layoutDocumentView()
            CATransaction.flush()
            spin(0.05)

            let before = ProbeMem.capture()
            var latenciesMs: [Double] = []
            for step in 1...25 {
                let targetIdx = (step * 3) % doc.pageCount
                guard let page = doc.page(at: targetIdx) else { continue }
                let t0 = DispatchTime.now().uptimeNanoseconds
                switch variant {
                case "go_page":
                    pv.go(to: page)
                case "go_destination":
                    let bounds = page.bounds(for: pv.displayBox)
                    let dest = PDFDestination(page: page, at: NSPoint(x: bounds.minX, y: bounds.maxY))
                    pv.go(to: dest)
                case "go_rect":
                    let bounds = page.bounds(for: pv.displayBox)
                    let topRect = NSRect(x: bounds.minX, y: max(bounds.minY, bounds.maxY - 200), width: bounds.width, height: 200)
                    pv.go(to: topRect, on: page)
                case "direct_scrollview":
                    if let docView = pv.documentView,
                       let scrollView = docView.enclosingScrollView {
                        let pageRectInPDFView = pv.convert(page.bounds(for: pv.displayBox), from: page)
                        let ptInDoc = docView.convert(NSPoint(x: pageRectInPDFView.minX, y: pageRectInPDFView.maxY), from: pv)
                        let clip = scrollView.contentView
                        let targetY = docView.isFlipped
                            ? max(0, ptInDoc.y - 24)
                            : max(0, ptInDoc.y - clip.bounds.height + 24)
                        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: targetY))
                        scrollView.reflectScrolledClipView(clip)
                    }
                default:
                    break
                }
                CATransaction.flush()
                spin(0.005)
                let dt = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
                latenciesMs.append(dt)
            }
            let after = ProbeMem.capture()
            let curPageIdx = pv.currentPage.map { doc.index(for: $0) } ?? -1
            let layers = countLayerTree(pv.layer)
            latenciesMs.sort()
            navVariants.append([
                "variant": variant,
                "phys_delta_mb": round((after.physMB - before.physMB) * 100) / 100,
                "port_delta": after.machPorts - before.machPorts,
                "thread_delta": after.threads - before.threads,
                "layers_after": layers,
                "final_page_idx": curPageIdx,
                "p50_ms": round(latenciesMs[latenciesMs.count / 2] * 100) / 100,
                "p95_ms": round(latenciesMs[Int(Double(latenciesMs.count - 1) * 0.95)] * 100) / 100,
            ])
            pv.document = nil
            win.contentView = nil
            win.close()
            spin(0.02)
        }
        results["navigation_variants_25_jumps"] = navVariants

        // 2. Weak-reference PDFView & PDFDocument deallocation check
        fputs("PROBE: step 2 weak liveness\n", stderr)
        weak var weakView: PDFView?
        weak var weakDoc: PDFDocument?
        autoreleasepool {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            let pv = makeHostedPDFView(window: win)
            let doc = PDFDocument(url: pdf100URL)!
            weakView = pv
            weakDoc = doc
            pv.document = doc
            pv.layoutDocumentView()
            CATransaction.flush()
            spin(0.05)
            pv.clearSelection()
            pv.highlightedSelections = nil
            pv.document = nil
            pv.removeFromSuperview()
            win.contentView = nil
            win.close()
        }
        spin(0.2)
        results["liveness_after_close"] = [
            "weakView_alive": weakView != nil,
            "weakDoc_alive": weakDoc != nil,
        ]

        // 3. Multi-Epoch Plateau Test (10 epochs of 25 jumps + zoom + doc switch in ONE PDFView)
        fputs("PROBE: step 3 plateau 10 epochs\n", stderr)
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        let pv = makeHostedPDFView(window: win)
        var epochRows: [[String: Any]] = []
        let e0 = ProbeMem.capture()
        epochRows.append(["epoch": 0, "phys_mb": round(e0.physMB * 100) / 100, "res_mb": round(e0.resMB * 100) / 100, "comp_mb": round(e0.compressedMB * 100) / 100, "ports": e0.machPorts, "threads": e0.threads, "layers": countLayerTree(pv.layer)])

        for ep in 1...10 {
            autoreleasepool {
                let doc = PDFDocument(url: ep % 2 == 0 ? pdf500URL : pdf100URL)!
                pv.document = doc
                pv.layoutDocumentView()
                for j in 1...25 {
                    let idx = (j * 4) % doc.pageCount
                    if let pg = doc.page(at: idx) {
                        let b = pg.bounds(for: pv.displayBox)
                        pv.go(to: PDFDestination(page: pg, at: NSPoint(x: b.minX, y: b.maxY)))
                    }
                    spin(0.002)
                }
                pv.autoScales = false
                for z in [CGFloat(1.0), 1.25, 1.5, 1.0] {
                    pv.scaleFactor = z
                }
                pv.autoScales = true
                pv.document = nil
                CATransaction.flush()
                spin(0.02)
            }
            let m = ProbeMem.capture()
            epochRows.append([
                "epoch": ep,
                "phys_mb": round(m.physMB * 100) / 100,
                "res_mb": round(m.resMB * 100) / 100,
                "comp_mb": round(m.compressedMB * 100) / 100,
                "ports": m.machPorts,
                "threads": m.threads,
                "layers": countLayerTree(pv.layer),
            ])
        }
        results["plateau_10_epochs_same_pdfview"] = epochRows
        results["vmmap_after_10_epochs"] = runVmmapSummary()

        // 4. Test public purge mechanisms after 10 epochs
        fputs("PROBE: step 4 purge tests\n", stderr)
        let beforePurge = ProbeMem.capture()
        // 4a: toggle isHidden
        pv.isHidden = true
        CATransaction.flush()
        spin(0.05)
        pv.isHidden = false
        CATransaction.flush()
        spin(0.05)
        let afterHidden = ProbeMem.capture()

        // 4b: toggle displayMode
        pv.displayMode = .singlePage
        pv.layoutDocumentView()
        CATransaction.flush()
        pv.displayMode = .singlePageContinuous
        pv.layoutDocumentView()
        CATransaction.flush()
        spin(0.05)
        let afterMode = ProbeMem.capture()

        // 4c: detach from window and reattach
        pv.removeFromSuperview()
        CATransaction.flush()
        spin(0.1)
        win.contentView = pv
        CATransaction.flush()
        spin(0.05)
        let afterDetach = ProbeMem.capture()

        // 4d: replace PDFView in window (and drop old reference)
        win.contentView = nil
        var freshPV: PDFView? = makeHostedPDFView(window: win)
        _ = freshPV
        CATransaction.flush()
        spin(0.1)
        let afterFresh = ProbeMem.capture()

        results["public_purge_tests"] = [
            "before_phys_mb": round(beforePurge.physMB * 100) / 100,
            "after_isHidden_phys_mb": round(afterHidden.physMB * 100) / 100,
            "after_displayMode_phys_mb": round(afterMode.physMB * 100) / 100,
            "after_detach_reattach_phys_mb": round(afterDetach.physMB * 100) / 100,
            "after_replace_pdfview_phys_mb": round(afterFresh.physMB * 100) / 100,
            "ports_before": beforePurge.machPorts,
            "ports_after_replace": afterFresh.machPorts,
        ]
        freshPV?.document = nil
        freshPV = nil
        win.contentView = nil
        win.close()

        let json = try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
        let outFile = outDir.appendingPathComponent("pdfkit_probe_results.json")
        try json.write(to: outFile, options: .atomic)
        print(String(decoding: json, as: UTF8.self))
    }
}
