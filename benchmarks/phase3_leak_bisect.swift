import AppKit
import Darwin
import Foundation
import PDFKit
import Vision
#if canImport(IridescenceNativeCore)
import IridescenceNativeCore
#endif

struct Res {
    let physMB: Double
    let ports: Int
    let threads: Int

    static func now() -> Res {
        var vm = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount)
            }
        }
        let phys = (kr == KERN_SUCCESS) ? Double(vm.phys_footprint) / 1048576.0 : 0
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
        var tList: thread_act_array_t?
        var thCnt: mach_msg_type_number_t = 0
        var threads = 0
        if task_threads(mach_task_self_, &tList, &thCnt) == KERN_SUCCESS {
            threads = Int(thCnt)
            if let tl = tList { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: tl)), vm_size_t(Int(thCnt) * MemoryLayout<thread_act_t>.size)) }
        }
        return Res(physMB: phys, ports: ports, threads: threads)
    }
}

@MainActor
func pump(_ dt: TimeInterval) {
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(dt))
}

@main
enum Phase3LeakBisect {
    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count >= 2 else {
            fputs("Usage: phase3_leak_bisect <mode>\n", stderr)
            exit(2)
        }
        let mode = CommandLine.arguments[1]
        let fm = FileManager.default
        let fixtures = URL(fileURLWithPath: "/tmp/iridescence-extreme-fixtures")
        let pdf100URL = fixtures.appendingPathComponent("pdfs/text_100p.pdf")
        let ws100URL = fixtures.appendingPathComponent("workspace_100")
        let workDir = fm.temporaryDirectory.appendingPathComponent("ir_bisect_\(UUID().uuidString)")
        let cacheDir = workDir.appendingPathComponent("cache")
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()

        let settings = SettingsManager.shared
        settings.rememberRecents = false
        settings.deepWorkspaceSearch = true
        settings.restoreWorkspaceDocument = false
        settings.restoreWorkspaceTabs = false
        settings.documentTabsEnabled = true

        var tabFiles: [URL] = []
        for i in 0..<10 {
            let dst = workDir.appendingPathComponent("tab_\(i).pdf")
            try fm.copyItem(at: pdf100URL, to: dst)
            tabFiles.append(dst)
        }

        let delegate = AppDelegate()
        delegate.buildMainWindowAndViews()
        let wsCache = cacheDir.appendingPathComponent("legacy.bin")
        let wsIdx = WorkspaceIndex()

        let ocrImg = NSImage(size: NSSize(width: 720, height: 320), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            return true
        }
        let ocrDoc = PDFDocument()
        ocrDoc.insert(PDFPage(image: ocrImg)!, at: 0)
        nonisolated(unsafe) let ocrPage = ocrDoc.page(at: 0)!

        var stats: [Res] = []
        for epoch in 0...5 {
            if epoch > 0 {
                switch mode {
                case "ws_only":
                    for w in 0..<5 {
                        let gen = wsIdx.beginWorkspace()
                        if w == 0 { try? fm.removeItem(at: cacheDir.appendingPathComponent("workspace_indexes")) }
                        wsIdx.indexWorkspaceDirectory(ws100URL.path, generation: gen, legacyCache: wsCache)
                        for qIdx in 0..<40 {
                            _ = wsIdx.search("Differential_\(qIdx)", maxResults: 30, within: ws100URL.path)
                        }
                    }
                case "ocr_only":
                    for _ in 0..<5 {
                        let sem = DispatchSemaphore(value: 0)
                        DispatchQueue.global(qos: .userInitiated).async {
                            autoreleasepool {
                                _ = try? OCRService.recognizeText(on: ocrPage, pageIndex: 0, recognitionLevel: .accurate)
                            }
                            sem.signal()
                        }
                        while sem.wait(timeout: .now()) != .success { pump(0.01) }
                    }
                    OCRService.releaseScratchBuffer()
                case "open_close_only":
                    for _ in 0..<2 {
                        for f in tabFiles { delegate.openFile(at: f) }
                        delegate.closeAllTabs()
                        delegate.pdfView.document = nil
                        pump(0.05)
                    }
                case "open_switch_close":
                    for _ in 0..<2 {
                        for f in tabFiles { delegate.openFile(at: f) }
                        for s in 0..<15 {
                            delegate.switchToTab(at: s % 10)
                            pump(0.015)
                        }
                        delegate.closeAllTabs()
                        delegate.pdfView.document = nil
                        pump(0.05)
                    }
                case "single_doc_nav_zoom":
                    for _ in 0..<2 {
                        delegate.openFile(at: tabFiles[0])
                        for j in 0..<25 {
                            if let doc = delegate.tabManager.activeTab?.document,
                               let pg = doc.page(at: (j * 4) % doc.pageCount) {
                                delegate.pdfView.navigateCleanly(to: pg)
                            }
                            if j % 2 == 0 {
                                delegate.pdfView.scaleFactor = 1.0 + CGFloat((j / 2) % 4) * 0.25
                            }
                            pump(0.015)
                        }
                        delegate.closeAllTabs()
                        delegate.pdfView.document = nil
                        pump(0.05)
                    }
                case "full_appdelegate_ui":
                    for _ in 0..<2 {
                        for f in tabFiles { delegate.openFile(at: f) }
                        for s in 0..<15 {
                            delegate.switchToTab(at: s % 10)
                            pump(0.015)
                        }
                        for j in 0..<25 {
                            if let doc = delegate.tabManager.activeTab?.document,
                               let pg = doc.page(at: (j * 4) % doc.pageCount) {
                                delegate.pdfView.navigateCleanly(to: pg)
                            }
                            if j % 2 == 0 {
                                delegate.pdfView.scaleFactor = 1.0 + CGFloat((j / 2) % 4) * 0.25
                            }
                            pump(0.015)
                        }
                        delegate.closeAllTabs()
                        delegate.pdfView.document = nil
                        pump(0.05)
                    }
                default:
                    fatalError("unknown mode")
                }
                pump(0.2)
            } else {
                // warmup
                pump(0.1)
            }
            stats.append(Res.now())
        }
        let dPhys = stats[5].physMB - stats[1].physMB
        let dPorts = stats[5].ports - stats[1].ports
        let dThreads = stats[5].threads - stats[1].threads
        print(String(format: "BISECT mode=%@ E0=%.1fMB E1=%.1fMB E5=%.1fMB dPhys(E1->E5)=%+.2fMB dPorts=%+d (E1=%d->E5=%d) dThreads=%+d",
                     mode as NSString, stats[0].physMB, stats[1].physMB, stats[5].physMB, dPhys, dPorts, stats[1].ports, stats[5].ports, dThreads))
        delegate.window.close()
    }
}
