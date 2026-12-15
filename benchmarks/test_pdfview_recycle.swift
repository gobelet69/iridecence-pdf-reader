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
enum TestPDFViewRecycle {
    @MainActor
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()

        let fm = FileManager.default
        let pdf100 = URL(fileURLWithPath: "/tmp/iridescence-extreme-fixtures/pdfs/text_100p.pdf")
        let work = fm.temporaryDirectory.appendingPathComponent("ir_rec_\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        var tabFiles: [URL] = []
        for i in 0..<10 {
            let u = work.appendingPathComponent("t_\(i).pdf")
            try fm.copyItem(at: pdf100, to: u)
            tabFiles.append(u)
        }

        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        for c in 0..<6 {
            autoreleasepool {
                for f in tabFiles {
                    let pv = PDFView(frame: win.contentView!.bounds)
                    pv.autoScales = true
                    pv.displayMode = .singlePageContinuous
                    win.contentView?.addSubview(pv)
                    let doc = PDFDocument(url: f)!
                    pv.document = doc
                    if let pg = doc.page(at: 40) { pv.go(to: pg) }
                    pump(0.01)
                    pv.document = nil
                    pv.removeFromSuperview()
                }
                pump(0.05)
            }
            let t = telemetry()
            print("  RECYCLE_PER_DOC[\(c)] phys=\(String(format:"%.2f",t.physMB))MB ports=\(t.ports)")
        }
        win.close()
    }
}
