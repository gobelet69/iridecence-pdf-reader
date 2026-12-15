import AppKit
import Darwin
import Foundation
import PDFKit

func nowMs() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
func elapsedMs(_ t0: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0 }

func physMemMB() -> (phys: Double, peak: Double) {
    var vm = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &vm) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard kr == KERN_SUCCESS else { return (0, 0) }
    #if os(macOS)
    let peak = max(vm.phys_footprint, UInt64(max(0, vm.ledger_phys_footprint_peak)))
    #else
    let peak = vm.phys_footprint
    #endif
    return (Double(vm.phys_footprint) / 1048576.0, Double(peak) / 1048576.0)
}

@main
enum ProfilesAE {
    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count >= 3 else {
            fputs("Usage: ProfilesAE <stage> <out_json>\n", stderr)
            exit(2)
        }
        let stage = CommandLine.arguments[1]
        let outURL = URL(fileURLWithPath: CommandLine.arguments[2])

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()

        let fm = FileManager.default
        let fixtures = URL(fileURLWithPath: "/tmp/iridescence-extreme-fixtures")
        let heavyWS = URL(fileURLWithPath: "/tmp/iridescence-phase2-heavy-ws")
        let work = fm.temporaryDirectory.appendingPathComponent("ir_profiles_\(UUID().uuidString)")
        let cacheDir = work.appendingPathComponent("cache")
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let settings = SettingsManager.shared
        settings.rememberRecents = false
        settings.deepWorkspaceSearch = true
        settings.restoreWorkspaceDocument = false
        settings.restoreWorkspaceTabs = false
        settings.documentTabsEnabled = true

        // Profile A: Simple Reading (500p open + first thumb + 10 jumps + 5 zooms)
        let pdf500 = fixtures.appendingPathComponent("pdfs/text_500p.pdf")
        let pdf100 = fixtures.appendingPathComponent("pdfs/text_100p.pdf")
        var profASamples: [Double] = []
        for _ in 0..<3 {
            let t0 = nowMs()
            let view = PDFView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
            let doc = PDFDocument(url: pdf500)!
            view.document = doc
            _ = doc.page(at: 0)?.thumbnail(of: NSSize(width: 212, height: 272), for: .cropBox)
            for p in stride(from: 10, to: 100, by: 10) {
                if let pg = doc.page(at: p) { view.go(to: pg) }
            }
            for z in [1.0, 1.25, 1.5, 2.0, 1.0] {
                view.scaleFactor = z
            }
            profASamples.append(elapsedMs(t0))
        }

        // Profile B: Student (6 tabs + 12 switches + annotation + save isolated copy + workspace search)
        let stuWS = work.appendingPathComponent("student_ws")
        try fm.createDirectory(at: stuWS, withIntermediateDirectories: true)
        var stuPDFs: [URL] = []
        for i in 0..<6 {
            let dst = stuWS.appendingPathComponent("course_\(i).pdf")
            try fm.copyItem(at: pdf100, to: dst)
            stuPDFs.append(dst)
        }
        let stuCache = cacheDir.appendingPathComponent("stu_legacy.bin")
        let stuIdx = WorkspaceIndex()
        let tB0 = nowMs()
        let gStu = stuIdx.beginWorkspace()
        stuIdx.indexWorkspaceDirectory(stuWS.path, generation: gStu, legacyCache: stuCache)
        let delegate = AppDelegate()
        delegate.buildMainWindowAndViews()
        for f in stuPDFs { delegate.openFile(at: f) }
        for s in 0..<12 {
            delegate.switchToTab(at: s % 6)
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002))
        }
        _ = stuIdx.search("Differential", maxResults: 30, within: stuWS.path)
        let saveOut = work.appendingPathComponent("stu_annot.pdf")
        if let activeDoc = delegate.tabManager.activeTab?.document {
            try AnnotationsManager.saveDocumentSafely(activeDoc, to: saveOut.path)
        }
        delegate.closeAllTabs()
        delegate.window.close()
        let profileBMs = elapsedMs(tB0)

        // Profile C: Heavy Workspace (300 PDFs / 8,300p): Cold build -> Warm reload -> Miss + Hit Search
        let heavyCache = cacheDir.appendingPathComponent("heavy_legacy.bin")
        let heavyIdx = WorkspaceIndex()
        let tCold0 = nowMs()
        let gH1 = heavyIdx.beginWorkspace()
        heavyIdx.indexWorkspaceDirectory(heavyWS.path, generation: gH1, legacyCache: heavyCache)
        let profileCColdMs = elapsedMs(tCold0)
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.2))
        let memAfterColdHeavy = physMemMB()

        let tWarm0 = nowMs()
        let gH2 = heavyIdx.beginWorkspace()
        heavyIdx.indexWorkspaceDirectory(heavyWS.path, generation: gH2, legacyCache: heavyCache)
        let profileCWarmMs = elapsedMs(tWarm0)

        let tSearch0 = nowMs()
        _ = heavyIdx.search("NONEXISTENT_PROFILE_C_999", maxResults: 50, within: heavyWS.path)
        _ = heavyIdx.search("cryptanalyse", maxResults: 50, within: heavyWS.path)
        _ = heavyIdx.search("evaluation", maxResults: 50, within: heavyWS.path)
        let profileCSearch3Ms = elapsedMs(tSearch0)

        // Profile D: Sustained Reuse (10 ws switches + 100 searches + 20 palette searches + Home recovery)
        let palette = CommandPaletteController()
        let paths = WorkspaceNode.collectAllPDFPaths(in: heavyWS.path)
        palette.workspaceFilesProvider = { paths }
        palette.recentFilesProvider = { [] }
        let tD0 = nowMs()
        for r in 0..<10 {
            let gD = heavyIdx.beginWorkspace()
            heavyIdx.indexWorkspaceDirectory(heavyWS.path, generation: gD, legacyCache: heavyCache)
            for s in 0..<10 {
                _ = heavyIdx.search(s % 2 == 0 ? "evaluation" : "miss_\(r)_\(s)", maxResults: 20, within: heavyWS.path)
            }
            palette.updateSearch("Lecture_00")
            palette.updateSearch("Diagrams_02")
        }
        _ = heavyIdx.beginWorkspace() // close/Home
        let profileDMs = elapsedMs(tD0)
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.25))
        let memAfterCloseHome = physMemMB()

        // Profile E: Pathological (2500p PDF + corrupt cache recovery + iCloud edge)
        let tE0 = nowMs()
        let pdf2500 = fixtures.appendingPathComponent("pdfs/text_2500p.pdf")
        if let bigDoc = PDFDocument(url: pdf2500) {
            _ = bigDoc.pageCount
        }
        // Corrupt existing cache & recover on stuWS
        let wsIdxDir = WorkspaceIndex.workspaceCacheDirectory(beside: stuCache)
        if let bins = try? fm.contentsOfDirectory(atPath: wsIdxDir.path) {
            for b in bins where b.hasSuffix(".bin") {
                try? Data("CORRUPT".utf8).write(to: wsIdxDir.appendingPathComponent(b))
            }
        }
        let gRec = stuIdx.beginWorkspace()
        stuIdx.indexWorkspaceDirectory(stuWS.path, generation: gRec, legacyCache: stuCache)
        _ = WorkspaceNode.collectAllPDFPaths(in: fixtures.appendingPathComponent("workspace_cycles").path)
        let profileEMs = elapsedMs(tE0)

        let payload: [String: Any] = [
            "stage": stage,
            "profile_A_simple_read_median_ms": profASamples.sorted()[1],
            "profile_B_student_workflow_ms": profileBMs,
            "profile_C_heavy_cold_index_ms": profileCColdMs,
            "profile_C_heavy_warm_reload_ms": profileCWarmMs,
            "profile_C_heavy_3_searches_ms": profileCSearch3Ms,
            "profile_C_post_cold_phys_mb": memAfterColdHeavy.phys,
            "profile_C_peak_phys_mb": memAfterColdHeavy.peak,
            "profile_D_sustained_reuse_ms": profileDMs,
            "profile_D_home_recovery_phys_mb": memAfterCloseHome.phys,
            "profile_E_pathological_ms": profileEMs
        ]
        let jData = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        try jData.write(to: outURL, options: .atomic)
        print("PROFILES_AE [\(stage)] A=\(String(format: "%.2f", profASamples.sorted()[1]))ms B=\(String(format: "%.2f", profileBMs))ms C_cold=\(String(format: "%.2f", profileCColdMs))ms C_warm=\(String(format: "%.2f", profileCWarmMs))ms C_search3=\(String(format: "%.2f", profileCSearch3Ms))ms C_phys=\(String(format: "%.2f", memAfterColdHeavy.phys))MB C_peak=\(String(format: "%.2f", memAfterColdHeavy.peak))MB D=\(String(format: "%.2f", profileDMs))ms HomePhys=\(String(format: "%.2f", memAfterCloseHome.phys))MB E=\(String(format: "%.2f", profileEMs))ms")
    }
}
