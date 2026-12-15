import AppKit
import Darwin
import Foundation
import PDFKit
import Vision
#if canImport(IridescenceNativeCore)
import IridescenceNativeCore
#endif

struct ProcResources {
    let physMB: Double
    let peakMB: Double
    let residentMB: Double
    let threads: Int
    let fds: Int
    let machPorts: Int
    let cpuSeconds: Double

    static func capture() -> ProcResources {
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

        var threadList: thread_act_array_t?
        var tCount: mach_msg_type_number_t = 0
        var nThreads = 0
        if task_threads(mach_task_self_, &threadList, &tCount) == KERN_SUCCESS {
            nThreads = Int(tCount)
            if let tl = threadList {
                vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: tl)), vm_size_t(Int(tCount) * MemoryLayout<thread_act_t>.size))
            }
        }

        var names: mach_port_name_array_t?
        var nCount: mach_msg_type_number_t = 0
        var types: mach_port_type_array_t?
        var tyCount: mach_msg_type_number_t = 0
        var nPorts = 0
        if mach_port_names(mach_task_self_, &names, &nCount, &types, &tyCount) == KERN_SUCCESS {
            nPorts = Int(nCount)
            if let nm = names {
                vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: nm)), vm_size_t(Int(nCount) * MemoryLayout<mach_port_name_t>.size))
            }
            if let ty = types {
                vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: ty)), vm_size_t(Int(tyCount) * MemoryLayout<mach_port_type_t>.size))
            }
        }

        let openFDs = (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1

        var ru = rusage()
        getrusage(RUSAGE_SELF, &ru)
        let cpu = Double(ru.ru_utime.tv_sec + ru.ru_stime.tv_sec)
            + Double(ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1e6

        return ProcResources(physMB: phys, peakMB: peak, residentMB: res, threads: nThreads, fds: openFDs, machPorts: nPorts, cpuSeconds: cpu)
    }
}

@main
enum StressEnduranceRunner {
    @MainActor
    static func pump(_ dt: TimeInterval) {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(dt))
    }

    static func runOffMainAndPump(_ work: @escaping @Sendable () -> Void) {
        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            work()
            sem.signal()
        }
        while sem.wait(timeout: .now()) != .success {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    @MainActor
    static func main() throws {
        let fm = FileManager.default
        let fixtures = URL(fileURLWithPath: "/tmp/iridescence-extreme-fixtures")
        let pdf100URL = fixtures.appendingPathComponent("pdfs/text_100p.pdf")
        let pdf500URL = fixtures.appendingPathComponent("pdfs/text_500p.pdf")
        let ws100URL = fixtures.appendingPathComponent("workspace_100")
        let workDir = fm.temporaryDirectory.appendingPathComponent("ir_stress_\(UUID().uuidString)")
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

        // Prepare 10 isolated copy PDFs for tab/open/close/zoom endurance
        var tabFiles: [URL] = []
        for i in 0..<10 {
            let dst = workDir.appendingPathComponent("tab_\(i).pdf")
            try fm.copyItem(at: pdf100URL, to: dst)
            tabFiles.append(dst)
        }

        // Pre-render one synthetic image PDF for OCR epoch steps
        let ocrImg = NSImage(size: NSSize(width: 720, height: 320), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 32), .foregroundColor: NSColor.black]
            ("Endurance Vision Check 2026" as NSString).draw(at: NSPoint(x: 32, y: 140), withAttributes: attrs)
            return true
        }
        let ocrDoc = PDFDocument()
        ocrDoc.insert(PDFPage(image: ocrImg)!, at: 0)
        nonisolated(unsafe) let ocrPage = ocrDoc.page(at: 0)!

        let wsCache = cacheDir.appendingPathComponent("legacy.bin")
        let wsIdx = WorkspaceIndex()
        let delegate = AppDelegate()
        delegate.buildMainWindowAndViews()
        let palette = CommandPaletteController()
        let paths100 = WorkspaceNode.collectAllPDFPaths(in: ws100URL.path)
        palette.workspaceFilesProvider = { paths100 }
        palette.recentFilesProvider = { [] }

        print("STRESS_HARNESS: Starting 5-epoch endurance cycle (100 PDF open/close, 150 tab switches, 250 page jumps, 100 zoom cycles, 1000 searches, 100 palette, 25 async OCR, 25 ws switches)")
        var epochStats: [ProcResources] = []
        let queries = ["Differential", "cryptanalysis", "evaluation", "nonexistent_tail_42", "école"]

        for epoch in 0...5 {
            if epoch > 0 {
                // 20 PDF opens & closes across tabs + 30 tab switches + 50 page jumps + 20 zoom cycles
                for _ in 0..<2 {
                    for f in tabFiles {
                        delegate.openFile(at: f)
                    }
                    for s in 0..<15 {
                        delegate.switchToTab(at: s % 10)
                        pump(0.015)
                    }
                    for j in 0..<25 {
                        if let doc = delegate.tabManager.activeTab?.document, doc.pageCount > 0,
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

                // 5 workspace switches + index cycles + 200 searches
                for w in 0..<5 {
                    let gen = wsIdx.beginWorkspace()
                    if w == 0 {
                        try? fm.removeItem(at: cacheDir.appendingPathComponent("workspace_indexes"))
                    }
                    wsIdx.indexWorkspaceDirectory(ws100URL.path, generation: gen, legacyCache: wsCache)
                    for qIdx in 0..<40 {
                        _ = wsIdx.search(queries[qIdx % queries.count], maxResults: 30, within: ws100URL.path)
                    }
                }

                // 20 Command Palette open/search cycles
                for p in 0..<20 {
                    palette.updateSearch(p % 2 == 0 ? "paper_00" : "Command")
                }

                // 5 async Vision OCR passes (off-Main-Thread matching AppDelegate)
                for _ in 0..<5 {
                    runOffMainAndPump {
                        autoreleasepool {
                            _ = try? OCRService.recognizeText(on: ocrPage, pageIndex: 0, recognitionLevel: .accurate)
                        }
                    }
                }
                OCRService.releaseScratchBuffer()
                pump(0.4)
            } else {
                // Epoch 0: warm initial baseline so one-time CoreGraphics/Vision/PDFKit init isn't mistaken for leak
                autoreleasepool {
                    if let d = PDFDocument(url: pdf500URL) {
                        _ = d.page(at: 0)?.thumbnail(of: NSSize(width: 212, height: 272), for: .cropBox)
                    }
                }
                runOffMainAndPump {
                    autoreleasepool {
                        _ = try? OCRService.recognizeText(on: ocrPage, pageIndex: 0, recognitionLevel: .accurate)
                    }
                }
                OCRService.releaseScratchBuffer()
                let g = wsIdx.beginWorkspace()
                wsIdx.indexWorkspaceDirectory(ws100URL.path, generation: g, legacyCache: wsCache)
                pump(0.3)
            }

            let res = ProcResources.capture()
            epochStats.append(res)
            print(String(format: "EPOCH %d | phys=%.2f MB  peak=%.2f MB  res=%.2f MB  threads=%d  fds=%d  ports=%d  cpu=%.2fs",
                         epoch, res.physMB, res.peakMB, res.residentMB, res.threads, res.fds, res.machPorts, res.cpuSeconds))
            fflush(stdout)
        }

        // Measure 3 seconds pure idle CPU delta
        let cpuIdle0 = ProcResources.capture().cpuSeconds
        pump(3.0)
        let cpuIdle1 = ProcResources.capture().cpuSeconds
        let idleCpuPct = ((cpuIdle1 - cpuIdle0) / 3.0) * 100.0

        delegate.window.close()

        let base = epochStats[1] // post-epoch1 steady state vs epoch5 final
        let last = epochStats[5]
        let physDelta = last.physMB - base.physMB
        let fdDelta = last.fds - epochStats[0].fds
        let portDelta = last.machPorts - epochStats[0].machPorts
        print(String(format: "ENDURANCE_SUMMARY | phys_e1_to_e5=%+.2f MB (e1=%.2f -> e5=%.2f) | fd_delta=%+d | port_delta=%+d | idle_cpu=%.3f%%",
                     physDelta, base.physMB, last.physMB, fdDelta, portDelta, idleCpuPct))

        // Worker scaling sweep (optional when "--sweep-workers" passed)
        if CommandLine.arguments.contains("--sweep-workers") {
            let heavyWS = URL(fileURLWithPath: "/tmp/iridescence-phase2-heavy-ws")
            print("\n=== WORKER SCALING & SUSTAINED THERMAL THROUGHPUT (300 PDFs / 8,300 Pages) ===")
            for workers in [1, 2, 4, 8] {
                setenv("IRIDESCENCE_INDEX_WORKERS", "\(workers)", 1)
                var durations: [Double] = []
                for round in 1...3 {
                    try? fm.removeItem(at: cacheDir.appendingPathComponent("workspace_indexes"))
                    let idxW = WorkspaceIndex()
                    let gw = idxW.beginWorkspace()
                    let t0 = ContinuousClock.now
                    idxW.indexWorkspaceDirectory(heavyWS.path, generation: gw, legacyCache: wsCache)
                    let dur = t0.duration(to: .now).components
                    let ms = Double(dur.seconds) * 1000.0 + Double(dur.attoseconds) / 1e15
                    durations.append(ms)
                    _ = round
                }
                let med = durations.sorted()[1]
                print(String(format: "WORKERS=%d | r1=%.1f ms  r2=%.1f ms  r3=%.1f ms | median=%.1f ms | thermal_drift=%+.1f%%",
                             workers, durations[0], durations[1], durations[2], med, ((durations[2] - durations[0]) / durations[0]) * 100.0))
                fflush(stdout)
            }
        }
    }
}
