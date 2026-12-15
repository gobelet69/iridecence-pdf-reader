import AppKit
import Darwin
import Foundation
import PDFKit
import Vision
#if canImport(IridescenceNativeCore)
import IridescenceNativeCore
#endif

struct EnduranceSample {
    let elapsedS: Double
    let ops: Int
    let physMB: Double
    let peakMB: Double
    let resMB: Double
    let compMB: Double
    let threads: Int
    let fds: Int
    let ports: Int
    let cpuS: Double
    let intervalCpuPct: Double
    let thermalState: Int
}

func captureSample(elapsedS: Double, ops: Int, prevCpuS: Double, intervalS: Double) -> EnduranceSample {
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

    var tList: thread_act_array_t?
    var thCnt: mach_msg_type_number_t = 0
    var threads = 0
    if task_threads(mach_task_self_, &tList, &thCnt) == KERN_SUCCESS {
        threads = Int(thCnt)
        if let tl = tList {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: tl)), vm_size_t(Int(thCnt) * MemoryLayout<thread_act_t>.size))
        }
    }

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

    let fds = (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1

    var ru = rusage()
    getrusage(RUSAGE_SELF, &ru)
    let cpu = Double(ru.ru_utime.tv_sec + ru.ru_stime.tv_sec) + Double(ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1e6
    let cpuPct = intervalS > 0 ? max(0, ((cpu - prevCpuS) / intervalS) * 100.0) : 0
    let therm = ProcessInfo.processInfo.thermalState.rawValue

    return EnduranceSample(
        elapsedS: elapsedS, ops: ops, physMB: phys, peakMB: peak, resMB: res, compMB: comp,
        threads: threads, fds: fds, ports: ports, cpuS: cpu, intervalCpuPct: cpuPct, thermalState: therm
    )
}

@MainActor
func pump(_ dt: TimeInterval) {
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(dt))
}

@main
enum Phase3EnduranceHarness {
    @MainActor
    static func main() throws {
        var scenario = "idle_soak"
        var durationS: Double = 300.0
        var outPath = "/tmp/p3_endurance.csv"
        var sampleIntervalS: Double = 15.0

        var i = 1
        while i < CommandLine.arguments.count {
            let arg = CommandLine.arguments[i]
            if arg == "--scenario", i + 1 < CommandLine.arguments.count {
                scenario = CommandLine.arguments[i + 1]; i += 2
            } else if arg == "--duration", i + 1 < CommandLine.arguments.count {
                durationS = Double(CommandLine.arguments[i + 1]) ?? 300.0; i += 2
            } else if arg == "--out", i + 1 < CommandLine.arguments.count {
                outPath = CommandLine.arguments[i + 1]; i += 2
            } else if arg == "--interval", i + 1 < CommandLine.arguments.count {
                sampleIntervalS = Double(CommandLine.arguments[i + 1]) ?? 15.0; i += 2
            } else {
                i += 1
            }
        }

        guard ["reading", "student", "student_realistic", "stress", "idle_soak"].contains(scenario) else {
            fputs("Invalid --scenario \(scenario)\n", stderr)
            exit(2)
        }

        let fm = FileManager.default
        let fixtures = URL(fileURLWithPath: "/tmp/iridescence-extreme-fixtures")
        let pdf100URL = fixtures.appendingPathComponent("pdfs/text_100p.pdf")
        let pdf500URL = fixtures.appendingPathComponent("pdfs/text_500p.pdf")
        let ws100URL = fixtures.appendingPathComponent("workspace_100")

        let workDir = fm.temporaryDirectory.appendingPathComponent("p3_end_\(UUID().uuidString)")
        let cacheDir = workDir.appendingPathComponent("cache")
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        var tabFiles: [URL] = []
        for k in 0..<6 {
            let dst = workDir.appendingPathComponent("doc_\(k).pdf")
            try fm.copyItem(at: pdf100URL, to: dst)
            tabFiles.append(dst)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()

        let settings = SettingsManager.shared
        settings.rememberRecents = false
        settings.deepWorkspaceSearch = true
        settings.restoreWorkspaceDocument = false
        settings.restoreWorkspaceTabs = false
        settings.documentTabsEnabled = true

        let delegate = AppDelegate()
        delegate.buildMainWindowAndViews()
        let wsIdx = WorkspaceIndex()
        let wsCache = cacheDir.appendingPathComponent("legacy.bin")
        let g0 = wsIdx.beginWorkspace()
        wsIdx.indexWorkspaceDirectory(ws100URL.path, generation: g0, legacyCache: wsCache)

        if scenario == "idle_soak" || scenario == "reading" {
            delegate.openFile(at: pdf500URL)
            pump(0.5)
        } else if scenario == "student" || scenario == "student_realistic" {
            for f in tabFiles { delegate.openFile(at: f) }
            pump(0.5)
        }

        let ocrImg = NSImage(size: NSSize(width: 640, height: 280), flipped: false) { r in
            NSColor.white.setFill(); r.fill()
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black]
            ("Endurance Adaptive Check 2026" as NSString).draw(at: NSPoint(x: 24, y: 120), withAttributes: attrs)
            return true
        }
        let ocrDoc = PDFDocument()
        ocrDoc.insert(PDFPage(image: ocrImg)!, at: 0)
        nonisolated(unsafe) let ocrPage = ocrDoc.page(at: 0)!

        let csvHeader = "elapsed_s,ops,phys_mb,peak_mb,res_mb,compressed_mb,threads,fds,ports,cpu_s,interval_cpu_pct,thermal_state\n"
        try csvHeader.write(to: URL(fileURLWithPath: outPath), atomically: true, encoding: .utf8)
        let csvHandle = try FileHandle(forWritingTo: URL(fileURLWithPath: outPath))
        csvHandle.seekToEndOfFile()
        defer { try? csvHandle.close() }

        let ocrQueue = DispatchQueue(label: "com.111iridescence.endurance.ocr", qos: .userInitiated)

        var samples: [EnduranceSample] = []
        let startNs = DispatchTime.now().uptimeNanoseconds
        var lastSampleNs = startNs
        var prevCpuS = captureSample(elapsedS: 0, ops: 0, prevCpuS: 0, intervalS: 0).cpuS
        var ops = 0
        var cycle = 0
        var abortedSafety = false

        let s0 = captureSample(elapsedS: 0, ops: 0, prevCpuS: prevCpuS, intervalS: 0)
        samples.append(s0)
        let row0 = String(format: "%.2f,%d,%.2f,%.2f,%.2f,%.2f,%d,%d,%d,%.3f,%.3f,%d\n",
                          s0.elapsedS, s0.ops, s0.physMB, s0.peakMB, s0.resMB, s0.compMB, s0.threads, s0.fds, s0.ports, s0.cpuS, 0.0, s0.thermalState)
        csvHandle.write(Data(row0.utf8))

        let safetyPhysLimitMB = 2048.0
        var nextPageTurnS = 5.0
        var nextTabSwitchS = 15.0
        var nextSearchS = 30.0
        var nextOCRS = 90.0
        var pageTurnCount = 0
        var tabSwitchCount = 0
        var searchCount = 0

        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            let elapsedS = Double(now - startNs) / 1e9
            if elapsedS >= durationS { break }

            switch scenario {
            case "idle_soak":
                pump(min(1.0, max(0.05, durationS - elapsedS)))

            case "reading":
                if let doc = delegate.pdfView.document, doc.pageCount > 0 {
                    let pIdx = (cycle * 7) % doc.pageCount
                    if let pg = doc.page(at: pIdx) {
                        delegate.pdfView.navigateCleanly(to: pg)
                    }
                    if cycle % 5 == 0 {
                        delegate.pdfView.autoScales = false
                        delegate.pdfView.scaleFactor = 1.0 + CGFloat((cycle / 5) % 4) * 0.25
                    }
                    if cycle % 10 == 0 {
                        _ = doc.findString("PDF", withOptions: [.caseInsensitive])
                    }
                    ops += 1
                }
                pump(0.25)

            case "student":
                if cycle % 3 == 0 {
                    let tabIdx = (cycle / 3) % tabFiles.count
                    delegate.switchToTab(at: tabIdx)
                }
                if let doc = delegate.pdfView.document, let pg = doc.page(at: (cycle * 3) % max(1, doc.pageCount)) {
                    delegate.pdfView.navigateCleanly(to: pg)
                }
                if cycle % 6 == 0 {
                    _ = wsIdx.search(cycle % 12 == 0 ? "Differential" : "evaluation", maxResults: 20, within: ws100URL.path)
                }
                if cycle % 20 == 0 {
                    let sem = DispatchSemaphore(value: 0)
                    ocrQueue.async {
                        _ = try? OCRService.recognizeText(on: ocrPage, pageIndex: 0, recognitionLevel: .accurate)
                        sem.signal()
                    }
                    let waitDeadline = Date().addingTimeInterval(5.0)
                    while sem.wait(timeout: .now()) != .success && Date() < waitDeadline {
                        if (Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1e9) >= durationS { break }
                        pump(0.01)
                    }
                    OCRService.releaseScratchBuffer()
                }
                ops += 1
                pump(0.50)

            case "student_realistic":
                // Real wall-clock paced student workflow: page turn every 5s, tab switch every 15s, search every 30s, OCR every 90s
                if elapsedS >= nextTabSwitchS {
                    tabSwitchCount += 1
                    nextTabSwitchS += 15.0
                    delegate.switchToTab(at: tabSwitchCount % tabFiles.count)
                    ops += 1
                }
                if elapsedS >= nextPageTurnS {
                    pageTurnCount += 1
                    nextPageTurnS += 5.0
                    if let doc = delegate.pdfView.document, let pg = doc.page(at: (pageTurnCount * 3) % max(1, doc.pageCount)) {
                        delegate.pdfView.navigateCleanly(to: pg)
                    }
                    ops += 1
                }
                if elapsedS >= nextSearchS {
                    searchCount += 1
                    nextSearchS += 30.0
                    _ = wsIdx.search(searchCount % 2 == 0 ? "Differential" : "evaluation", maxResults: 20, within: ws100URL.path)
                    ops += 1
                }
                if elapsedS >= nextOCRS {
                    nextOCRS += 90.0
                    let sem = DispatchSemaphore(value: 0)
                    ocrQueue.async {
                        _ = try? OCRService.recognizeText(on: ocrPage, pageIndex: 0, recognitionLevel: .accurate)
                        sem.signal()
                    }
                    let waitDeadline = Date().addingTimeInterval(5.0)
                    while sem.wait(timeout: .now()) != .success && Date() < waitDeadline {
                        if (Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1e9) >= durationS { break }
                        pump(0.01)
                    }
                    OCRService.releaseScratchBuffer()
                    ops += 1
                }
                pump(0.05)
                usleep(50_000)

            case "stress":
                for f in tabFiles { delegate.openFile(at: f) }
                for s in 0..<6 {
                    delegate.switchToTab(at: s)
                    pump(0.01)
                }
                for j in 0..<10 {
                    if let doc = delegate.pdfView.document, let pg = doc.page(at: (j * 5) % max(1, doc.pageCount)) {
                        delegate.pdfView.navigateCleanly(to: pg)
                    }
                    if j % 2 == 0 {
                        delegate.pdfView.autoScales = false
                        delegate.pdfView.scaleFactor = 1.0 + CGFloat((j / 2) % 4) * 0.25
                    }
                    pump(0.01)
                }
                delegate.closeAllTabs()
                delegate.pdfView.document = nil
                let g = wsIdx.beginWorkspace()
                wsIdx.indexWorkspaceDirectory(ws100URL.path, generation: g, legacyCache: wsCache)
                _ = wsIdx.search("cryptanalysis", maxResults: 20, within: ws100URL.path)
                ops += 1
                pump(0.05)

            default:
                break
            }
            cycle += 1

            let curNs = DispatchTime.now().uptimeNanoseconds
            let sinceLast = Double(curNs - lastSampleNs) / 1e9
            if sinceLast >= sampleIntervalS || (Double(curNs - startNs) / 1e9) >= durationS {
                let s = captureSample(
                    elapsedS: Double(curNs - startNs) / 1e9,
                    ops: ops,
                    prevCpuS: prevCpuS,
                    intervalS: sinceLast
                )
                prevCpuS = s.cpuS
                lastSampleNs = curNs
                samples.append(s)
                let row = String(format: "%.2f,%d,%.2f,%.2f,%.2f,%.2f,%d,%d,%d,%.3f,%.3f,%d\n",
                                 s.elapsedS, s.ops, s.physMB, s.peakMB, s.resMB, s.compMB, s.threads, s.fds, s.ports, s.cpuS, s.intervalCpuPct, s.thermalState)
                csvHandle.write(Data(row.utf8))
                if s.physMB > safetyPhysLimitMB {
                    abortedSafety = true
                    fputs("ABORTED_SAFETY_GUARD: physMB=\(s.physMB) > \(safetyPhysLimitMB)\n", stderr)
                    break
                }
            }
        }

        let warmIdx = samples.count > 1 ? 1 : 0
        let first = samples[warmIdx]
        let last = samples.last!
        let dtMin = max(0.001, (last.elapsedS - first.elapsedS) / 60.0)
        let driftMB = last.physMB - first.physMB
        let slopeMBPerMin = driftMB / dtMin
        let meanCpuPct = samples.dropFirst().isEmpty ? 0.0 : samples.dropFirst().map(\.intervalCpuPct).reduce(0, +) / Double(samples.count - 1)
        let classification = (abs(slopeMBPerMin) < 10.0 && driftMB < 50.0) ? "PLATEAU" : "LINEAR_GROWTH"
        print(String(format: "ENDURANCE_HARNESS scenario=%@ dur=%.1fs ops=%d start_phys=%.2fMB end_phys=%.2fMB peak=%.2fMB drift=%+.2fMB slope=%+.2fMB/min ports=%d->%d mean_cpu=%.3f%% class=%@ aborted=%@",
                     scenario as NSString, last.elapsedS, ops, first.physMB, last.physMB, last.peakMB, driftMB, slopeMBPerMin,
                     first.ports, last.ports, meanCpuPct, classification as NSString, abortedSafety ? "true" : "false"))

        delegate.closeAllTabs()
        delegate.window.close()
    }
}
