import AppKit
import Darwin
import Foundation
import PDFKit
#if canImport(IridescenceNativeCore)
import IridescenceNativeCore
#endif

struct Metrics {
    let physMB: Double
    let peakMB: Double
    let resMB: Double
    let ports: Int
    let threads: Int

    static func capture() -> Metrics {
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
        return Metrics(physMB: phys, peakMB: peak, resMB: res, ports: ports, threads: threads)
    }
}

@MainActor
func pump(_ dt: TimeInterval) {
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(dt))
}

func runShellTool(_ path: String, _ args: [String]) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do {
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    } catch {
        return "ERROR: \(error)"
    }
}

@MainActor
func scrollDirectly(_ pv: PDFView, to page: PDFPage) {
    guard let docView = pv.documentView,
          let scrollView = docView.enclosingScrollView else { return }
    let clip = scrollView.contentView
    let pageRectInDoc = pv.convert(page.bounds(for: pv.displayBox), from: page)
    let ptInDoc = docView.convert(NSPoint(x: pageRectInDoc.minX, y: pageRectInDoc.maxY), from: pv)
    let targetY = docView.isFlipped
        ? max(0, ptInDoc.y - 24)
        : max(0, ptInDoc.y - clip.bounds.height + 24)
    clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: targetY))
    scrollView.reflectScrolledClipView(clip)
}

@main
enum Phase3PDFKitRootCause {
    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count >= 3 else {
            fputs("Usage: phase3_pdfkit_rootcause <mode> <out_dir>\n", stderr)
            exit(2)
        }
        let mode = CommandLine.arguments[1]
        let outDir = URL(fileURLWithPath: CommandLine.arguments[2])
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let fm = FileManager.default
        let fixtures = URL(fileURLWithPath: "/tmp/iridescence-extreme-fixtures")
        let pdf100URL = fixtures.appendingPathComponent("pdfs/text_100p.pdf")
        let workDir = fm.temporaryDirectory.appendingPathComponent("ir_rc_\(UUID().uuidString)")
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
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

        if mode == "appdelegate_no_thumbs" {
            UserDefaults.standard.set(2, forKey: SettingsKeys.rightSidebarMode)
        } else {
            UserDefaults.standard.set(0, forKey: SettingsKeys.rightSidebarMode)
        }
        let delegate = AppDelegate()
        delegate.buildMainWindowAndViews()

        var epochs: [Metrics] = []
        var keptDocs: [PDFDocument] = []
        var lastPageIdx = -1

        // Separate bare_pdfview_same_loop window if needed
        var bareWin: NSWindow?
        var barePV: PDFView?
        if mode == "bare_pdfview_same_loop" {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            let pv = PDFView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
            pv.autoScales = true
            pv.displayMode = .singlePageContinuous
            pv.displaysPageBreaks = true
            pv.pageBreakMargins = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
            pv.wantsLayer = true
            w.contentView = pv
            w.orderBack(nil)
            bareWin = w
            barePV = pv
        }

        let maxEpochs = (mode == "heap_dump") ? 3 : 5
        for ep in 0...maxEpochs {
            if ep > 0 {
                switch mode {
                case "baseline_appdelegate":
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

                case "bare_pdfview_same_loop":
                    if let pv = barePV {
                        for _ in 0..<2 {
                            let doc = PDFDocument(url: tabFiles[0])!
                            pv.document = doc
                            pv.autoScales = true
                            pv.displayMode = .singlePageContinuous
                            pv.navigateCleanly(to: doc.page(at: 0)!, forceAlign: true)
                            for j in 0..<25 {
                                if let pg = doc.page(at: (j * 4) % doc.pageCount) {
                                    pv.navigateCleanly(to: pg)
                                }
                                if j % 2 == 0 {
                                    pv.scaleFactor = 1.0 + CGFloat((j / 2) % 4) * 0.25
                                }
                                pump(0.015)
                            }
                            pv.document = nil
                            pump(0.05)
                        }
                    }

                case "appdelegate_no_autoscales_flip":
                    for _ in 0..<2 {
                        delegate.openFile(at: tabFiles[0])
                        delegate.pdfView.autoScales = false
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

                case "appdelegate_no_thumbs":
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

                case "appdelegate_scroll_nav":
                    for _ in 0..<2 {
                        delegate.openFile(at: tabFiles[0])
                        delegate.pdfView.layoutDocumentView()
                        for j in 0..<25 {
                            if let doc = delegate.tabManager.activeTab?.document,
                               let pg = doc.page(at: (j * 4) % doc.pageCount) {
                                scrollDirectly(delegate.pdfView, to: pg)
                                lastPageIdx = delegate.pdfView.currentPage.map { doc.index(for: $0) } ?? -1
                            }
                            if j % 2 == 0 {
                                delegate.pdfView.autoScales = false
                                delegate.pdfView.scaleFactor = 1.0 + CGFloat((j / 2) % 4) * 0.25
                            }
                            pump(0.015)
                        }
                        delegate.closeAllTabs()
                        delegate.pdfView.document = nil
                        pump(0.05)
                    }

                case "switch_default":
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

                case "switch_keep_docs_loaded":
                    if keptDocs.isEmpty {
                        keptDocs = tabFiles.compactMap { PDFDocument(url: $0) }
                    }
                    for _ in 0..<2 {
                        for i in 0..<10 {
                            delegate.pdfView.document = keptDocs[i]
                            if let p0 = keptDocs[i].page(at: 0) {
                                delegate.pdfView.navigateCleanly(to: p0, forceAlign: true)
                            }
                            pump(0.005)
                        }
                        for s in 0..<15 {
                            let d = keptDocs[s % 10]
                            delegate.pdfView.document = d
                            if let p0 = d.page(at: 0) {
                                delegate.pdfView.navigateCleanly(to: p0, forceAlign: true)
                            }
                            pump(0.015)
                        }
                        delegate.pdfView.document = nil
                        pump(0.05)
                    }

                case "switch_no_force_align":
                    if keptDocs.isEmpty {
                        keptDocs = tabFiles.compactMap { PDFDocument(url: $0) }
                    }
                    for _ in 0..<2 {
                        for i in 0..<10 {
                            delegate.pdfView.document = keptDocs[i]
                            pump(0.005)
                        }
                        for s in 0..<15 {
                            delegate.pdfView.document = keptDocs[s % 10]
                            pump(0.015)
                        }
                        delegate.pdfView.document = nil
                        pump(0.05)
                    }

                case "heap_dump":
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
                    fatalError("Unknown mode \(mode)")
                }
                pump(0.2)
            } else {
                pump(0.1)
            }
            epochs.append(Metrics.capture())
        }

        if mode == "baseline_appdelegate" || mode == "switch_default" {
            let vm = runShellTool("/usr/bin/vmmap", ["--summary", "\(getpid())"])
            try vm.write(to: outDir.appendingPathComponent("vmmap_\(mode).txt"), atomically: true, encoding: .utf8)
        }
        if mode == "heap_dump" {
            pump(0.5)
            let pidStr = "\(getpid())"
            let vm = runShellTool("/usr/bin/vmmap", ["--summary", pidStr])
            let hp = runShellTool("/usr/bin/heap", ["--sortBySize", pidStr])
            let lk = runShellTool("/usr/bin/leaks", ["--noContent", pidStr])
            let combined = "=== VMMAP SUMMARY ===\n\(vm)\n=== HEAP TOP 60 ===\n"
                + hp.split(separator: "\n").prefix(60).joined(separator: "\n")
                + "\n=== LEAKS ===\n"
                + lk.split(separator: "\n").prefix(80).joined(separator: "\n")
            try combined.write(to: outDir.appendingPathComponent("heap_and_vmmap_e3.txt"), atomically: true, encoding: .utf8)
        }

        let e1 = epochs[1]
        let eLast = epochs[maxEpochs]
        let payload: [String: Any] = [
            "mode": mode,
            "epochs": maxEpochs,
            "e0_phys_mb": round(epochs[0].physMB * 100) / 100,
            "e1_phys_mb": round(e1.physMB * 100) / 100,
            "eLast_phys_mb": round(eLast.physMB * 100) / 100,
            "dPhys_e1_to_eLast_mb": round((eLast.physMB - e1.physMB) * 100) / 100,
            "e1_ports": e1.ports,
            "eLast_ports": eLast.ports,
            "dPorts_e1_to_eLast": eLast.ports - e1.ports,
            "e1_threads": e1.threads,
            "eLast_threads": eLast.threads,
            "last_page_idx": lastPageIdx
        ]
        let jd = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        print(String(decoding: jd, as: UTF8.self))

        barePV?.document = nil
        bareWin?.contentView = nil
        bareWin?.close()
        delegate.window.close()
    }
}
