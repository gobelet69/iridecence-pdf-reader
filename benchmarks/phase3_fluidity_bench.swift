import AppKit
import Darwin
import Foundation
import PDFKit
#if canImport(IridescenceNativeCore)
import IridescenceNativeCore
#endif

func nowNs() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
func ms(_ ns: UInt64) -> Double { Double(ns) / 1_000_000.0 }

func stats(_ samples: [Double]) -> [String: Any] {
    guard !samples.isEmpty else { return ["count": 0] }
    let s = samples.sorted()
    let p50 = s[s.count / 2]
    let p95 = s[min(s.count - 1, Int((Double(s.count - 1) * 0.95).rounded()))]
    let p99 = s[min(s.count - 1, Int((Double(s.count - 1) * 0.99).rounded()))]
    let hitch60 = samples.filter { $0 > 16.67 }.count
    let hitch120 = samples.filter { $0 > 8.33 }.count
    return [
        "count": samples.count,
        "p50_ms": (p50 * 100).rounded() / 100,
        "p95_ms": (p95 * 100).rounded() / 100,
        "p99_ms": (p99 * 100).rounded() / 100,
        "max_ms": ((s.last ?? 0) * 100).rounded() / 100,
        "hitches_gt_16_67ms": hitch60,
        "hitches_gt_8_33ms": hitch120,
    ]
}

@MainActor
func pump(_ dt: TimeInterval = 0.002) {
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(dt))
}

@main
enum Phase3FluidityBench {
    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count >= 3 else {
            fputs("Usage: phase3_fluidity_bench <stage> <out_json>\n", stderr)
            exit(2)
        }
        let stage = CommandLine.arguments[1]
        let outURL = URL(fileURLWithPath: CommandLine.arguments[2])

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()

        let settings = SettingsManager.shared
        settings.rememberRecents = false
        settings.deepWorkspaceSearch = true
        settings.restoreWorkspaceDocument = false
        settings.restoreWorkspaceTabs = false
        settings.documentTabsEnabled = true

        let fm = FileManager.default
        let fixtures = URL(fileURLWithPath: "/tmp/iridescence-extreme-fixtures")
        let pdf100 = fixtures.appendingPathComponent("pdfs/text_100p.pdf")
        let pdf500 = fixtures.appendingPathComponent("pdfs/text_500p.pdf")
        let pdf2500 = fixtures.appendingPathComponent("pdfs/text_2500p.pdf")
        let ws1000 = fixtures.appendingPathComponent("workspace_1000")

        let work = fm.temporaryDirectory.appendingPathComponent("p3_fluid_\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        var tabURLs: [URL] = []
        for i in 0..<6 {
            let dst = work.appendingPathComponent("tab_\(i).pdf")
            try fm.copyItem(at: pdf100, to: dst)
            tabURLs.append(dst)
        }

        let delegate = AppDelegate()
        delegate.buildMainWindowAndViews()
        pump(0.05)

        // 1. Document Open (5x 100p, 5x 500p, 5x 2500p)
        var open100: [Double] = [], open500: [Double] = [], open2500: [Double] = []
        for _ in 0..<5 {
            for (u, bucket) in [(pdf100, 0), (pdf500, 1), (pdf2500, 2)] {
                let t0 = nowNs()
                delegate.openFile(at: u)
                CATransaction.flush()
                let dt = ms(nowNs() - t0)
                if bucket == 0 { open100.append(dt) }
                else if bucket == 1 { open500.append(dt) }
                else { open2500.append(dt) }
                delegate.closeAllTabs()
                pump(0.005)
            }
        }

        // 2. Tab Switches (60 switches across 6 tabs)
        for u in tabURLs { delegate.openFile(at: u) }
        pump(0.02)
        var tabSwitchLat: [Double] = []
        for s in 0..<60 {
            let t0 = nowNs()
            delegate.switchToTab(at: s % 6)
            CATransaction.flush()
            tabSwitchLat.append(ms(nowNs() - t0))
        }

        // 3. Page Navigation (50 jumps)
        delegate.openFile(at: pdf500)
        pump(0.01)
        var navLat: [Double] = []
        if let doc = delegate.pdfView.document {
            for j in 0..<50 {
                if let pg = doc.page(at: (j * 9) % doc.pageCount) {
                    let t0 = nowNs()
                    delegate.pdfView.navigateCleanly(to: pg)
                    CATransaction.flush()
                    navLat.append(ms(nowNs() - t0))
                }
            }
        }

        // 4. Zoom Cycles (30 steps)
        delegate.pdfView.autoScales = false
        var zoomLat: [Double] = []
        let scales: [CGFloat] = [1.0, 1.15, 1.35, 1.6, 2.0, 1.5, 1.1]
        for z in 0..<30 {
            let t0 = nowNs()
            delegate.pdfView.scaleFactor = scales[z % scales.count]
            CATransaction.flush()
            zoomLat.append(ms(nowNs() - t0))
        }

        // 5. Window Resize (20 resizes)
        var resizeLat: [Double] = []
        for r in 0..<20 {
            let size = (r % 2 == 0) ? NSSize(width: 960, height: 680) : NSSize(width: 1400, height: 880)
            let t0 = nowNs()
            delegate.window.setContentSize(size)
            delegate.window.layoutIfNeeded()
            CATransaction.flush()
            resizeLat.append(ms(nowNs() - t0))
        }
        delegate.closeAllTabs()

        // 6. Command Palette Search (100 updates across 10,000 paths)
        let paths10k = WorkspaceNode.collectAllPDFPaths(in: fixtures.appendingPathComponent("workspace_10000").path)
        let palette = CommandPaletteController()
        palette.workspaceFilesProvider = { paths10k }
        palette.recentFilesProvider = { [] }
        palette.updateSearch("")
        var paletteLat: [Double] = []
        let pQueries = ["doc_0", "paper_12", "lecture_05", "xyz_miss", "0042", "notes"]
        for i in 0..<100 {
            let t0 = nowNs()
            palette.updateSearch(pQueries[i % pQueries.count])
            paletteLat.append(ms(nowNs() - t0))
        }

        // 7. Workspace Search (50 queries on workspace_1000)
        let idx = WorkspaceIndex()
        let gen = idx.beginWorkspace()
        idx.indexWorkspaceDirectory(ws1000.path, generation: gen, legacyCache: work.appendingPathComponent("ws1k.bin"))
        var wsSearchLat: [Double] = []
        let wQueries = ["Differential", "cryptanalysis", "evaluation", "NONEXISTENT_999", "école"]
        for i in 0..<50 {
            let t0 = nowNs()
            _ = idx.search(wQueries[i % wQueries.count], maxResults: 50, within: ws1000.path)
            wsSearchLat.append(ms(nowNs() - t0))
        }

        delegate.window.close()

        let out: [String: Any] = [
            "stage": stage,
            "open_100p": stats(open100),
            "open_500p": stats(open500),
            "open_2500p": stats(open2500),
            "tab_switch_60": stats(tabSwitchLat),
            "page_navigate_50": stats(navLat),
            "zoom_30": stats(zoomLat),
            "window_resize_20": stats(resizeLat),
            "command_palette_10k_100": stats(paletteLat),
            "workspace_search_1k_50": stats(wsSearchLat),
        ]
        let jd = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
        try jd.write(to: outURL, options: .atomic)
        print("FLUIDITY_DONE [\(stage)] -> \(outURL.lastPathComponent)")
    }
}
