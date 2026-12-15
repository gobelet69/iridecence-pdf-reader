import AppKit
import Darwin
import Foundation
import PDFKit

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
enum IsolateLeak2 {
    @MainActor
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()

        let fm = FileManager.default
        let pdf100 = URL(fileURLWithPath: "/tmp/iridescence-extreme-fixtures/pdfs/text_100p.pdf")
        let work = fm.temporaryDirectory.appendingPathComponent("ir_iso2_\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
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

        print("=== TEST 1: Bare PDFView + go(to:) jumps (6 cycles) ===")
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        let pv = PDFView(frame: win.contentView!.bounds)
        pv.autoScales = true
        pv.displayMode = .singlePageContinuous
        win.contentView?.addSubview(pv)
        for c in 0..<6 {
            for f in tabFiles { pv.document = PDFDocument(url: f) }
            for j in 0..<10 {
                if let d = pv.document, let pg = d.page(at: j * 8) { pv.go(to: pg) }
                pump(0.01)
            }
            pv.document = nil
            pump(0.05)
            let t = telemetry()
            print("  T1[\(c)] bare_with_jumps phys=\(String(format:"%.2f",t.physMB))MB ports=\(t.ports)")
        }
        pv.removeFromSuperview()
        win.close()

        print("=== TEST 2: AppDelegate WITHOUT go(to:) (6 cycles) ===")
        let d1 = AppDelegate()
        d1.buildMainWindowAndViews()
        for c in 0..<6 {
            for f in tabFiles { d1.openFile(at: f) }
            for s in 0..<10 { d1.switchToTab(at: s); pump(0.01) }
            d1.closeAllTabs()
            d1.pdfView.document = nil
            pump(0.05)
            let t = telemetry()
            print("  T2[\(c)] delegate_no_jumps phys=\(String(format:"%.2f",t.physMB))MB ports=\(t.ports) tabs=\(d1.tabManager.tabCount)")
        }
        d1.window.close()

        print("=== TEST 3: AppDelegate WITH displayIfNeeded / window visible vs go(to:) (6 cycles) ===")
        let d2 = AppDelegate()
        d2.buildMainWindowAndViews()
        d2.window.orderBack(nil)
        for c in 0..<6 {
            for f in tabFiles { d2.openFile(at: f) }
            for s in 0..<10 { d2.switchToTab(at: s); pump(0.01) }
            for j in 0..<10 {
                if let doc = d2.tabManager.activeTab?.document, let pg = doc.page(at: j * 8) { d2.pdfView.go(to: pg) }
                pump(0.01)
            }
            d2.closeAllTabs()
            d2.pdfView.document = nil
            pump(0.05)
            let t = telemetry()
            print("  T3[\(c)] delegate_visible_jumps phys=\(String(format:"%.2f",t.physMB))MB ports=\(t.ports)")
        }
        d2.window.orderOut(nil)
        d2.window.close()
    }
}
