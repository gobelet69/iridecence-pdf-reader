import AppKit
import Darwin
import Foundation
import PDFKit
import Vision

func telemetry() -> (physMB: Double, ports: Int) {
    var vm = task_vm_info_data_t()
    var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &vm) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount)
        }
    }
    var names: mach_port_name_array_t?
    var nCount: mach_msg_type_number_t = 0
    var types: mach_port_type_array_t?
    var tyCount: mach_msg_type_number_t = 0
    _ = mach_port_names(mach_task_self_, &names, &nCount, &types, &tyCount)
    if let nm = names { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: nm)), vm_size_t(Int(nCount) * MemoryLayout<mach_port_name_t>.size)) }
    if let ty = types { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: ty)), vm_size_t(Int(tyCount) * MemoryLayout<mach_port_type_t>.size)) }
    return (Double(vm.phys_footprint) / 1048576.0, Int(nCount))
}

func pump(_ dt: TimeInterval) {
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(dt))
}

@main
enum IsolateLeak {
    @MainActor
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()

        let fm = FileManager.default
        let fixtures = URL(fileURLWithPath: "/tmp/iridescence-extreme-fixtures")
        let pdf100 = fixtures.appendingPathComponent("pdfs/text_100p.pdf")
        let ws100 = fixtures.appendingPathComponent("workspace_100")
        let work = fm.temporaryDirectory.appendingPathComponent("ir_iso_\(UUID().uuidString)")
        let cacheDir = work.appendingPathComponent("cache")
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        var tabFiles: [URL] = []
        for i in 0..<10 {
            let u = work.appendingPathComponent("t_\(i).pdf")
            try fm.copyItem(at: pdf100, to: u)
            tabFiles.append(u)
        }

        SettingsManager.shared.rememberRecents = false
        SettingsManager.shared.restoreWorkspaceDocument = false
        SettingsManager.shared.restoreWorkspaceTabs = false

        print("=== LOOP A: WorkspaceIndex cold/warm/search (10 cycles) ===")
        let wsIdx = WorkspaceIndex()
        let cacheBin = cacheDir.appendingPathComponent("legacy.bin")
        for c in 0..<10 {
            if c % 3 == 0 { try? fm.removeItem(at: WorkspaceIndex.workspaceCacheDirectory(beside: cacheBin)) }
            let g = wsIdx.beginWorkspace()
            wsIdx.indexWorkspaceDirectory(ws100.path, generation: g, legacyCache: cacheBin)
            _ = wsIdx.search("cryptanalyse", within: ws100.path)
            if c == 1 || c == 9 { let t = telemetry(); print("  A[\(c)] phys=\(String(format:"%.2f",t.physMB))MB ports=\(t.ports)") }
        }
        _ = wsIdx.beginWorkspace()

        print("=== LOOP B: OCRService (12 cycles) ===")
        let ocrImg = NSImage(size: NSSize(width: 720, height: 320), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            ("Isolate Leak Check" as NSString).draw(at: NSPoint(x: 24, y: 140), withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black])
            return true
        }
        let ocrDoc = PDFDocument()
        ocrDoc.insert(PDFPage(image: ocrImg)!, at: 0)
        let ocrPage = ocrDoc.page(at: 0)!
        for c in 0..<12 {
            autoreleasepool { _ = try? OCRService.recognizeText(on: ocrPage, pageIndex: 0, recognitionLevel: .accurate) }
            OCRService.releaseScratchBuffer()
            if c == 1 || c == 11 { let t = telemetry(); print("  B[\(c)] phys=\(String(format:"%.2f",t.physMB))MB ports=\(t.ports)") }
        }

        print("=== LOOP C: AppDelegate tabs + switch + closeAllTabs (6 cycles) ===")
        let delegate = AppDelegate()
        delegate.buildMainWindowAndViews()
        for c in 0..<6 {
            for f in tabFiles { delegate.openFile(at: f) }
            for s in 0..<10 { delegate.switchToTab(at: s); pump(0.01) }
            for j in 0..<10 {
                if let d = delegate.tabManager.activeTab?.document, let pg = d.page(at: j * 8) { delegate.pdfView.go(to: pg) }
                pump(0.01)
            }
            delegate.closeAllTabs()
            delegate.pdfView.document = nil
            pump(0.05)
            let t = telemetry()
            print("  C[\(c)] phys=\(String(format:"%.2f",t.physMB))MB ports=\(t.ports)")
        }
        delegate.window.close()

        print("=== LOOP D: Bare PDFView swap without AppDelegate (6 cycles) ===")
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        var pv = PDFView(frame: win.contentView!.bounds)
        pv.autoScales = true
        pv.displayMode = .singlePageContinuous
        win.contentView?.addSubview(pv)
        for c in 0..<6 {
            autoreleasepool {
                for f in tabFiles {
                    pv.document = PDFDocument(url: f)
                    pump(0.01)
                }
                pv.document = nil
                pump(0.05)
            }
            let t = telemetry()
            print("  D[\(c)] bare_keep_pv phys=\(String(format:"%.2f",t.physMB))MB ports=\(t.ports)")
        }
        pv.removeFromSuperview()
        win.close()

        print("=== LOOP E: Bare PDFView recreated on close (6 cycles) ===")
        let win2 = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        for c in 0..<6 {
            autoreleasepool {
                let pv2 = PDFView(frame: win2.contentView!.bounds)
                pv2.autoScales = true
                pv2.displayMode = .singlePageContinuous
                win2.contentView?.addSubview(pv2)
                for f in tabFiles {
                    pv2.document = PDFDocument(url: f)
                    pump(0.01)
                }
                pv2.document = nil
                pv2.removeFromSuperview()
                pump(0.05)
            }
            let t = telemetry()
            print("  E[\(c)] recreate_pv phys=\(String(format:"%.2f",t.physMB))MB ports=\(t.ports)")
        }
        win2.close()
    }
}
