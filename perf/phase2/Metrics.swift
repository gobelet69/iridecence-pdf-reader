import AppKit
import Darwin

func measure(_ name: String, _ latency: Duration = .zero) {
    var vm = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &vm) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    precondition(result == KERN_SUCCESS)
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
        + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    let parts = latency.components
    let ms = Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    print(name, ms, vm.phys_footprint, vm.resident_size, usage.ru_maxrss, cpu)
}

@MainActor
func pump(_ window: NSWindow, _ seconds: Double = 0.18) {
    autoreleasepool {
        window.contentView?.layoutSubtreeIfNeeded()
        window.contentView?.displayIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
}

@MainActor
func capture(_ window: NSWindow, name: String, output: URL) throws {
    for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        window.appearance = NSAppearance(named: appearance)
        pump(window)
        let chrome = window.contentView!.superview!
        chrome.layoutSubtreeIfNeeded()
        let pixels = chrome.bitmapImageRepForCachingDisplay(in: chrome.bounds)!
        chrome.cacheDisplay(in: chrome.bounds, to: pixels)
        try pixels.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("\(name)-\(mode).png"))
    }
}
