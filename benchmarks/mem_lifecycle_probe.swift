import AppKit
import Darwin
import Foundation
import PDFKit

func vmMetrics() -> (physMB: Double, resMB: Double, peakMB: Double) {
    var vm = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &vm) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard kr == KERN_SUCCESS else { return (0, 0, 0) }
    let mb = 1024.0 * 1024.0
    var peak: UInt64 = vm.phys_footprint
    #if os(macOS)
    peak = max(peak, UInt64(max(0, vm.ledger_phys_footprint_peak)))
    #endif
    return (
        Double(vm.phys_footprint) / mb,
        Double(vm.resident_size) / mb,
        Double(peak) / mb
    )
}

func runExternalSummary(_ tool: String, args: [String]) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do {
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    } catch {
        return "ERROR running \(tool): \(error)"
    }
}

func parseVmmapSummary(_ text: String) -> (phys: String, peak: String, mallocAlloc: String, allocCount: String, defFrag: String, defFragPct: String, totFragPct: String, swapped: String, smallEmpty: String) {
    func extract(_ regex: String) -> String {
        guard let r = try? NSRegularExpression(pattern: regex),
              let m = r.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1,
              let range = Range(m.range(at: 1), in: text) else { return "n/a" }
        return String(text[range]).trimmingCharacters(in: .whitespaces)
    }
    let phys = extract(#"Physical footprint:\s+([^\n]+)"#)
    let peak = extract(#"Physical footprint \(peak\):\s+([^\n]+)"#)
        var mallocAlloc = "n/a"
        var allocCount = "n/a"
        var defFragLine = "n/a"
        var swapped = "0"
        var smallEmpty = "0"
        var totalLine = "n/a"
        for line in text.split(separator: "\n") {
            let s = String(line).trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("Malloc allocated:") {
                mallocAlloc = s.replacingOccurrences(of: "Malloc allocated:", with: "").trimmingCharacters(in: .whitespaces)
            } else if s.hasPrefix("Allocation count:") {
                allocCount = s.replacingOccurrences(of: "Allocation count:", with: "").trimmingCharacters(in: .whitespaces)
            } else if s.hasPrefix("DefaultMallocZone_") {
                defFragLine = s
            } else if s.hasPrefix("Malloc Small (empty)") {
                smallEmpty = s
            } else if s.hasPrefix("TOTAL") && s.contains("%") {
                totalLine = s
            } else if s.hasPrefix("Swapped:") || s.contains("swapped regions") {
                swapped = s
            }
        }
        return (phys, peak, mallocAlloc, allocCount, defFragLine, totalLine, totalLine, swapped, smallEmpty)
}

func snapshot(stage: String, label: String, logDir: URL, runFullVmmap: Bool = true) {
    let m = vmMetrics()
    let pid = "\(getpid())"
    var line = String(format: "PROBE [%@] %-28s | task_vm phys=%.2f MB  res=%.2f MB  peak=%.2f MB",
                      stage, (label as NSString).utf8String!, m.physMB, m.resMB, m.peakMB)
    if runFullVmmap {
        let vmOut = runExternalSummary("/usr/bin/vmmap", args: ["-summary", pid])
        let outFile = logDir.appendingPathComponent("\(stage)_\(label)_vmmap.txt")
        try? vmOut.write(to: outFile, atomically: true, encoding: .utf8)
        let parsed = parseVmmapSummary(vmOut)
        line += " | vmmap phys=\(parsed.phys) peak=\(parsed.peak) malloc=\(parsed.mallocAlloc) count=\(parsed.allocCount)"
        if parsed.defFrag != "n/a" { line += "\n    defZone: \(parsed.defFrag)" }
        if parsed.smallEmpty != "0" { line += "\n    smallEmpty: \(parsed.smallEmpty)" }
    }
    print(line)
    fflush(stdout)
}

func pumpRunLoop(_ seconds: TimeInterval) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
}

@main
enum MemLifecycleProbe {
    @MainActor
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 5 else {
            fputs("Usage: mem_lifecycle_probe <ws_dir> <cache_dir> <log_dir> <stage_name> [wait_schedule: fast|full]\n", stderr)
            exit(2)
        }
        let wsURL = URL(fileURLWithPath: args[1])
        let cacheDir = URL(fileURLWithPath: args[2])
        let logDir = URL(fileURLWithPath: args[3])
        let stage = args[4]
        let schedule = args.count >= 6 ? args[5] : "fast"

        let fm = FileManager.default
        try? fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: logDir, withIntermediateDirectories: true)

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()

        let settings = SettingsManager.shared
        settings.rememberRecents = false
        settings.deepWorkspaceSearch = true
        settings.restoreWorkspaceDocument = false
        settings.restoreWorkspaceTabs = false

        let legacyCache = cacheDir.appendingPathComponent("ws_legacy.bin")
        try? fm.removeItem(at: legacyCache)
        let wsCacheDir = WorkspaceIndex.workspaceCacheDirectory(beside: legacyCache)
        try? fm.removeItem(at: wsCacheDir)

        snapshot(stage: stage, label: "T0_home_baseline", logDir: logDir)

        let idx = WorkspaceIndex()
        let pdfPaths = WorkspaceNode.collectAllPDFPaths(in: wsURL.path)
        print("PROBE [\(stage)] workspace PDF count = \(pdfPaths.count)")
        snapshot(stage: stage, label: "T1_after_fs_scan", logDir: logDir, runFullVmmap: false)

        // Peak sampler thread during cold indexing
        final class PeakTracker: @unchecked Sendable {
            var stop = false
            var maxPhysMB: Double = 0
            var maxResMB: Double = 0
            let q = DispatchQueue(label: "probe.peak")
        }
        let tracker = PeakTracker()
        tracker.q.async {
            while !tracker.stop {
                let m = vmMetrics()
                if m.physMB > tracker.maxPhysMB { tracker.maxPhysMB = m.physMB }
                if m.resMB > tracker.maxResMB { tracker.maxResMB = m.resMB }
                usleep(10_000)
            }
        }

        let t0 = ContinuousClock.now
        let gen = idx.beginWorkspace()
        let grp = DispatchGroup()
        grp.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            idx.indexWorkspaceDirectory(wsURL.path, generation: gen, legacyCache: legacyCache)
            grp.leave()
        }
        grp.wait()
        let dur = t0.duration(to: .now).components
        let coldMs = Double(dur.seconds) * 1000.0 + Double(dur.attoseconds) / 1e15
        tracker.stop = true
        tracker.q.sync {}

        print(String(format: "PROBE [%@] T2_cold_index_done in %.1f ms | docs=%d | sampled_peak phys=%.2f MB res=%.2f MB",
                     stage, coldMs, idx.allDocuments().count, tracker.maxPhysMB, tracker.maxResMB))
        snapshot(stage: stage, label: "T3_post_cold_0s", logDir: logDir)

        // Check heap summary right after cold index
        let heapOut = runExternalSummary("/usr/bin/heap", args: ["-s", "\(getpid())"])
        try? heapOut.write(to: logDir.appendingPathComponent("\(stage)_T3_heap.txt"), atomically: true, encoding: .utf8)

        // Run searches
        let hits = idx.search("cryptanalyse", maxResults: 50, within: wsURL.path)
        let misses = idx.search("NONEXISTENT_SENTINEL_XYZ_987", maxResults: 50, within: wsURL.path)
        print("PROBE [\(stage)] search hits=\(hits.count) misses=\(misses.count)")

        let waits: [Int] = (schedule == "full") ? [5, 10, 30, 60, 120] : [5, 15]
        var elapsed = 0
        for target in waits {
            let dt = target - elapsed
            if dt > 0 { pumpRunLoop(TimeInterval(dt)) }
            elapsed = target
            snapshot(stage: stage, label: "T4_idle_\(target)s", logDir: logDir, runFullVmmap: (target == waits.last || target == 30 || target == 120))
        }

        // Open 3 PDFs + thumbnails to mirror realistic active session then close/return Home
        var openDocs: [PDFDocument] = []
        for p in pdfPaths.prefix(3) {
            if let doc = PDFDocument(url: URL(fileURLWithPath: p)) {
                _ = doc.page(at: 0)?.thumbnail(of: NSSize(width: 212, height: 272), for: .cropBox)
                openDocs.append(doc)
            }
        }
        snapshot(stage: stage, label: "T4b_with_3_open_pdfs", logDir: logDir, runFullVmmap: false)
        openDocs.removeAll()

        // T5: Close workspace / return to Home
        _ = idx.beginWorkspace()
        pumpRunLoop(1.0)
        snapshot(stage: stage, label: "T5_after_close_home", logDir: logDir)

        // T6: Warm reopen from cache
        let tWarm = ContinuousClock.now
        let gen2 = idx.beginWorkspace()
        let grp2 = DispatchGroup()
        grp2.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            idx.indexWorkspaceDirectory(wsURL.path, generation: gen2, legacyCache: legacyCache)
            grp2.leave()
        }
        grp2.wait()
        let durWarm = tWarm.duration(to: .now).components
        let warmMs = Double(durWarm.seconds) * 1000.0 + Double(durWarm.attoseconds) / 1e15
        print(String(format: "PROBE [%@] T6_warm_reopen in %.1f ms | docs=%d", stage, warmMs, idx.allDocuments().count))
        snapshot(stage: stage, label: "T6_after_warm_reopen", logDir: logDir)

        // T7: Cycle #2 full cold rebuild in same process (detect cumulative growth)
        try? fm.removeItem(at: legacyCache)
        try? fm.removeItem(at: wsCacheDir)
        let tCold2 = ContinuousClock.now
        let gen3 = idx.beginWorkspace()
        let grp3 = DispatchGroup()
        grp3.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            idx.indexWorkspaceDirectory(wsURL.path, generation: gen3, legacyCache: legacyCache)
            grp3.leave()
        }
        grp3.wait()
        let durCold2 = tCold2.duration(to: .now).components
        let cold2Ms = Double(durCold2.seconds) * 1000.0 + Double(durCold2.attoseconds) / 1e15
        print(String(format: "PROBE [%@] T7_cycle2_cold in %.1f ms | docs=%d", stage, cold2Ms, idx.allDocuments().count))
        snapshot(stage: stage, label: "T7_post_cycle2_cold", logDir: logDir)
    }
}
