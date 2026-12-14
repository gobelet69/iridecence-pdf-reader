import AppKit
import Darwin
import Foundation
import PDFKit
import Vision
#if canImport(IridescenceCore)
import IridescenceCore
#endif

struct MemSample {
    let physFootprintBytes: UInt64
    let residentBytes: UInt64
    let maxRssBytes: UInt64
    let cpuSeconds: Double

    static func current() -> MemSample {
        var vm = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let phys = (kr == KERN_SUCCESS) ? vm.phys_footprint : 0
        let res = (kr == KERN_SUCCESS) ? vm.resident_size : 0
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        return MemSample(physFootprintBytes: phys, residentBytes: res, maxRssBytes: UInt64(usage.ru_maxrss), cpuSeconds: cpu)
    }
}

struct BenchStats: Codable {
    let name: String
    let scope: String // "microbenchmark" | "offscreen_integration" | "gui_appkit"
    let unit: String
    let samples: [Double]
    let min: Double
    let median: Double
    let mean: Double
    let p95: Double
    let max: Double
    let stddev: Double
    let cvPercent: Double
    let physFootprintBytes: UInt64
    let residentBytes: UInt64
    let maxRssBytes: UInt64
    let cpuDeltaSec: Double
}

@inline(__always)
func require(_ cond: @autoclosure () -> Bool, _ message: @autoclosure () -> String) {
    if !cond() {
        fputs("ERROR [ExtremeBench]: \(message())\n", stderr)
        exit(3)
    }
}

func computeStats(name: String, scope: String, unit: String = "ms", samples: [Double], mem: MemSample, cpuDelta: Double) -> BenchStats {
    let sorted = samples.sorted()
    let n = Double(sorted.count)
    let mean = sorted.reduce(0, +) / max(1, n)
    let median: Double
    if sorted.isEmpty {
        median = 0
    } else if sorted.count % 2 == 1 {
        median = sorted[sorted.count / 2]
    } else {
        median = 0.5 * (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2])
    }
    let p95Idx = Swift.min(sorted.count - 1, Swift.max(0, Int(ceil(0.95 * n)) - 1))
    let p95 = sorted.isEmpty ? 0 : sorted[p95Idx]
    let variance = sorted.count > 1 ? sorted.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / Double(sorted.count - 1) : 0
    let stddev = sqrt(variance)
    let cv = mean > 0 ? (stddev / mean) * 100.0 : 0.0
    return BenchStats(
        name: name,
        scope: scope,
        unit: unit,
        samples: sorted,
        min: sorted.first ?? 0,
        median: median,
        mean: mean,
        p95: p95,
        max: sorted.last ?? 0,
        stddev: stddev,
        cvPercent: cv,
        physFootprintBytes: mem.physFootprintBytes,
        residentBytes: mem.residentBytes,
        maxRssBytes: mem.maxRssBytes,
        cpuDeltaSec: cpuDelta
    )
}

func measureMs(name: String, scope: String, warmup: Int = 1, reps: Int = 5, _ block: () throws -> Void) rethrows -> BenchStats {
    for _ in 0..<warmup {
        try autoreleasepool { try block() }
    }
    let cpuBefore = MemSample.current().cpuSeconds
    var times: [Double] = []
    times.reserveCapacity(reps)
    for _ in 0..<reps {
        let t0 = ContinuousClock.now
        try autoreleasepool { try block() }
        let d = t0.duration(to: .now).components
        let ms = Double(d.seconds) * 1000.0 + Double(d.attoseconds) / 1e15
        times.append(ms)
    }
    let memAfter = MemSample.current()
    return computeStats(name: name, scope: scope, samples: times, mem: memAfter, cpuDelta: memAfter.cpuSeconds - cpuBefore)
}

func buildSyntheticUnicodeDocs(count: Int = 1000) -> [IndexedDocument] {
    let samplePages = [
        "Évaluation des systèmes d'exploitation macOS et algorithmes différentiels. Café, naïve, façade, œuvre.",
        "Cryptanalyse linéaire et différentielle sur réseaux de substitution-permutation. Protocole TLS 1.3.",
        "Apple Silicon M2 unified memory bandwidth, ARM64 NEON SIMD vectorization, and memory-mapped caches.",
        "Übergröße Straße München Zürich Genève — Ligatures: ﬁnancial ﬂow and Unicode normalization NFD e\u{0301}cole."
    ]
    var docs: [IndexedDocument] = []
    docs.reserveCapacity(count)
    for i in 0..<count {
        let pages = (0..<4).map { p in
            "\(samplePages[(i + p) % samplePages.count]) DocID_\(i)_Page_\(p) " + ((i == count - 1 && p == 3) ? "UNIQUE_SENTINEL_OMEGA" : "")
        }
        docs.append(IndexedDocument(
            path: "/tmp/synthetic/folder_\(i % 25)/doc_\(String(format: "%05d", i)).pdf",
            mtime: UInt64(1_700_000_000 + i),
            fileSize: UInt64(32_000 + i * 17),
            pageTexts: pages
        ))
    }
    return docs
}

@MainActor
func runSuite(fixturesRoot: URL, outJSON: URL, outCSV: URL, stageName: String) throws {
    var results: [BenchStats] = []
    let fm = FileManager.default
    let cacheDir = fixturesRoot.appendingPathComponent("bench_cache_\(UUID().uuidString)")
    try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: cacheDir) }

    // 1. Filesystem traversal benchmarks across workspace scales + edge cases
    for wsSize in [10, 100, 1000, 5000, 10000] {
        let ws = fixturesRoot.appendingPathComponent("workspace_\(wsSize)")
        guard fm.fileExists(atPath: ws.path) else { continue }
        let reps = wsSize >= 5000 ? 3 : 5
        var collectedCount = 0
        let stat = measureMs(name: "fs_scan_workspace_\(wsSize)", scope: "offscreen_integration", warmup: 1, reps: reps) {
            let paths = WorkspaceNode.collectAllPDFPaths(in: ws.path, showHiddenFiles: false)
            collectedCount = paths.count
        }
        require(collectedCount == wsSize, "Expected \(wsSize) PDFs, got \(collectedCount)")
        results.append(stat)
    }

    // Edge cases: deep tree cap (depth <= 25), symlink cycle safety, iCloud placeholders
    let deepRoot = fixturesRoot.appendingPathComponent("workspace_edge")
    let deepPaths = WorkspaceNode.collectAllPDFPaths(in: deepRoot.path)
    require(deepPaths.count >= 3 && deepPaths.count <= 4, "Depth cap check failed: \(deepPaths)")
    let cyclePaths = WorkspaceNode.collectAllPDFPaths(in: fixturesRoot.appendingPathComponent("workspace_cycles").path)
    require(cyclePaths.count == 2, "Cycle detection failed: \(cyclePaths)")
    let icloudAll = WorkspaceNode.collectAllPDFPaths(in: fixturesRoot.appendingPathComponent("workspace_icloud").path, onlyLocallyAvailable: false)
    let icloudLocal = WorkspaceNode.collectAllPDFPaths(in: fixturesRoot.appendingPathComponent("workspace_icloud").path, onlyLocallyAvailable: true)
    require(icloudAll.count == 3 && icloudLocal.count == 2, "iCloud placeholder handling failed: all=\(icloudAll.count) local=\(icloudLocal.count) allPaths=\(icloudAll) localPaths=\(icloudLocal)")

    // 2. Serialization / Deserialization (1000 docs x 4 pages + 80MB cap)
    let synthDocs1000 = buildSyntheticUnicodeDocs(count: 1000)
    var serialized1000 = Data()
    results.append(measureMs(name: "index_serialize_1000docs", scope: "microbenchmark", warmup: 1, reps: 5) {
        serialized1000 = WorkspaceIndex.serialize(synthDocs1000)
    })
    results.append(measureMs(name: "index_deserialize_1000docs", scope: "microbenchmark", warmup: 1, reps: 5) {
        let decoded = WorkspaceIndex.deserialize(serialized1000)
        require(decoded?.count == 1000, "deserialize_1000docs count mismatch")
    })

    let big80 = IndexedDocument(path: "/tmp/fixture.pdf", mtime: 1, fileSize: 1, pageTexts: [String(repeating: "é", count: 40_000_000)])
    results.append(measureMs(name: "index_serialize_80mb_cap", scope: "microbenchmark", warmup: 1, reps: 3) {
        let d = WorkspaceIndex.serialize([big80])
        require(!d.isEmpty, "serialize_80mb_cap empty")
    })

    // 3. WorkspaceIndex Cold Build & Warm Load (100 & 1000 docs)
    for wsSize in [100, 1000] {
        let ws = fixturesRoot.appendingPathComponent("workspace_\(wsSize)")
        let legacyCache = cacheDir.appendingPathComponent("legacy_\(wsSize).bin")
        let idx = WorkspaceIndex()
        // Cold build (delete per-ws cache each time)
        let wsCacheDir = WorkspaceIndex.workspaceCacheDirectory(beside: legacyCache)
        let coldStat = measureMs(name: "index_cold_build_\(wsSize)", scope: "offscreen_integration", warmup: 0, reps: 3) {
            try? fm.removeItem(at: wsCacheDir)
            let gen = idx.beginWorkspace()
            idx.indexWorkspaceDirectory(ws.path, generation: gen, legacyCache: legacyCache)
            require(idx.allDocuments().count == wsSize, "cold_build_\(wsSize) got \(idx.allDocuments().count)")
        }
        results.append(coldStat)

        // Warm reload from disk cache
        let warmStat = measureMs(name: "index_warm_reload_\(wsSize)", scope: "offscreen_integration", warmup: 1, reps: 5) {
            let gen = idx.beginWorkspace()
            idx.indexWorkspaceDirectory(ws.path, generation: gen, legacyCache: legacyCache)
            require(idx.allDocuments().count == wsSize, "warm_reload_\(wsSize) got \(idx.allDocuments().count)")
        }
        results.append(warmStat)
    }

    // 4. Full-Text Search Benchmarks (1000 docs & 5000 docs in-memory)
    for docCount in [1000, 5000] {
        let docs = buildSyntheticUnicodeDocs(count: docCount)
        let idx = WorkspaceIndex()
        _ = idx.beginWorkspace()
        for d in docs { idx.upsert(d) }

        results.append(measureMs(name: "search_ascii_hit_\(docCount)docs", scope: "microbenchmark", warmup: 2, reps: 10) {
            let hits = idx.search("cryptanalyse", maxResults: 50, within: "/tmp/synthetic")
            require(hits.count == 50, "search_ascii_hit got \(hits.count)")
        })
        results.append(measureMs(name: "search_unicode_diacritic_\(docCount)docs", scope: "microbenchmark", warmup: 2, reps: 10) {
            let hits = idx.search("evaluation", maxResults: 50, within: "/tmp/synthetic")
            require(hits.count == 50, "search_unicode_diacritic got \(hits.count)")
        })
        results.append(measureMs(name: "search_ecole_nfd_\(docCount)docs", scope: "microbenchmark", warmup: 2, reps: 10) {
            let hits = idx.search("école", maxResults: 50, within: "/tmp/synthetic")
            require(hits.count == 50, "search_ecole_nfd got \(hits.count)")
        })
        results.append(measureMs(name: "search_miss_fullscan_\(docCount)docs", scope: "microbenchmark", warmup: 2, reps: 10) {
            let hits = idx.search("ZZZZ_NON_EXISTENT_NEEDLE_42", maxResults: 50, within: "/tmp/synthetic")
            require(hits.isEmpty, "search_miss_fullscan not empty: \(hits.count)")
        })
        results.append(measureMs(name: "search_tail_hit_\(docCount)docs", scope: "microbenchmark", warmup: 2, reps: 10) {
            let hits = idx.search("UNIQUE_SENTINEL_OMEGA", maxResults: 50, within: "/tmp/synthetic")
            require(hits.count == 1, "search_tail_hit got \(hits.count)")
        })
    }

    // 5. Command Palette Fuzzy Search (1000 and 10000 paths)
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.finishLaunching()

    for pathCount in [1000, 10000] {
        let paths = (0..<pathCount).map { "/tmp/ws/folder_\($0 % 50)/paper_\(String(format: "%05d", $0))_protocol_analysis.pdf" }
        let palette = CommandPaletteController()
        palette.workspaceFilesProvider = { paths }
        palette.recentFilesProvider = { [] }
        results.append(measureMs(name: "palette_updateSearch_\(pathCount)paths", scope: "gui_appkit", warmup: 1, reps: 7) {
            palette.updateSearch("paper_009")
            require(!palette.items.isEmpty, "palette_updateSearch empty")
        })
    }

    // 6. PDF Open, First-Page Render, Page Jump, Zoom, & Thumbnail Fill across PDF matrix
    let pdfsDir = fixturesRoot.appendingPathComponent("pdfs")
    for pdfName in ["text_100p.pdf", "text_500p.pdf", "text_1000p.pdf", "text_2500p.pdf", "vector_50p.pdf", "images_20p.pdf", "mixed_geometry_4p.pdf"] {
        let url = pdfsDir.appendingPathComponent(pdfName)
        guard fm.fileExists(atPath: url.path) else { continue }
        results.append(measureMs(name: "pdf_open_\(pdfName)", scope: "offscreen_integration", warmup: 1, reps: 5) {
            let doc = PDFDocument(url: url)!
            require(doc.pageCount > 0, "pdf_open \(pdfName) 0 pages")
        })
        let doc = PDFDocument(url: url)!
        results.append(measureMs(name: "pdf_first_page_thumb_\(pdfName)", scope: "offscreen_integration", warmup: 1, reps: 5) {
            let page = doc.page(at: 0)!
            _ = page.thumbnail(of: NSSize(width: 212, height: 272), for: .cropBox)
        })
    }

    // Verify edge PDFs (protected, corrupt) do not crash
    if let protDoc = PDFDocument(url: pdfsDir.appendingPathComponent("protected_stub.pdf")) {
        require(protDoc.isEncrypted || protDoc.isLocked, "protected_stub not encrypted")
    }
    _ = PDFDocument(url: pdfsDir.appendingPathComponent("corrupt_header.pdf"))
    _ = PDFDocument(url: pdfsDir.appendingPathComponent("corrupt_truncated.pdf"))

    // 7. Thumbnail Controller Fill (500p PDF, 120 rows)
    let pdf500URL = pdfsDir.appendingPathComponent("text_500p.pdf")
    let pdf500 = PDFDocument(url: pdf500URL)!
    let pdfView = PDFView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    pdfView.document = pdf500
    let thumbCtrl = PDFPageThumbnailController(pdfView: pdfView)
    thumbCtrl.reload(for: pdf500, documentPath: pdf500URL.path)
    results.append(measureMs(name: "ui_thumbnail_120rows_main_thread", scope: "gui_appkit", warmup: 0, reps: 3) {
        let freshCtrl = PDFPageThumbnailController(pdfView: pdfView)
        freshCtrl.reload(for: pdf500, documentPath: pdf500URL.path)
        for row in 0..<120 {
            _ = freshCtrl.tableView(freshCtrl.tableView, viewFor: nil, row: row)
        }
    })

    // 8. Apple Vision OCR on synthetic rasterized text PDF
    let ocrImg = NSImage(size: NSSize(width: 720, height: 480), flipped: false) { rect in
        NSColor.white.setFill()
        rect.fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 34), .foregroundColor: NSColor.black]
        for (i, line) in ["Iridescence Extreme OCR", "Differential cryptanalysis test", "Apple Silicon Vision neural"].enumerated() {
            (line as NSString).draw(at: NSPoint(x: 36, y: 360 - i * 80), withAttributes: attrs)
        }
        return true
    }
    let ocrDoc = PDFDocument()
    ocrDoc.insert(PDFPage(image: ocrImg)!, at: 0)
    let ocrPage = ocrDoc.page(at: 0)!
    var ocrTextSample = ""
    results.append(measureMs(name: "ocr_accurate_page", scope: "offscreen_integration", warmup: 1, reps: 3) {
        let res = try! OCRService.recognizeText(on: ocrPage, pageIndex: 0, recognitionLevel: .accurate)
        ocrTextSample = res.text
        require(!res.text.isEmpty, "ocr_accurate_page empty")
    })

    // 9. Multi-Tab Memory Footprint (10 open tabs of 500p/100p PDFs)
    let settings = SettingsManager.shared
    settings.rememberRecents = false
    settings.deepWorkspaceSearch = false
    settings.restoreWorkspaceDocument = false
    settings.restoreWorkspaceTabs = false
    settings.documentTabsEnabled = true
    let delegate = AppDelegate()
    delegate.buildMainWindowAndViews()
    let memBeforeTabs = MemSample.current()
    let tabOpenStat = measureMs(name: "app_open_8_tabs_and_switch", scope: "gui_appkit", warmup: 0, reps: 1) {
        for i in 0..<8 {
            let dst = cacheDir.appendingPathComponent("tab_\(i).pdf")
            try? fm.copyItem(at: pdfsDir.appendingPathComponent("text_100p.pdf"), to: dst)
            delegate.openFile(at: dst)
        }
        for i in 0..<8 {
            delegate.switchToTab(at: i)
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }
    results.append(tabOpenStat)
    let memAfterTabs = MemSample.current()
    delegate.closeAllTabs()
    delegate.window.close()

    // Write JSON & CSV
    let payload: [String: Any] = [
        "stage": stageName,
        "ocr_sample_chars": ocrTextSample.count,
        "multi_tab_phys_before_bytes": memBeforeTabs.physFootprintBytes,
        "multi_tab_phys_after_bytes": memAfterTabs.physFootprintBytes,
        "metrics_count": results.count
    ]
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let metricsData = try encoder.encode(results)
    let metricsJSONObj = try JSONSerialization.jsonObject(with: metricsData)
    var rootObj = payload
    rootObj["metrics"] = metricsJSONObj
    let finalJSON = try JSONSerialization.data(withJSONObject: rootObj, options: [.prettyPrinted, .sortedKeys])
    try finalJSON.write(to: outJSON, options: .atomic)

    var csv = "stage,name,scope,unit,min,median,mean,p95,max,stddev,cv_percent,phys_footprint_mb,resident_mb,max_rss_mb,cpu_delta_s\n"
    for r in results {
        let physMB = Double(r.physFootprintBytes) / (1024.0 * 1024.0)
        let resMB = Double(r.residentBytes) / (1024.0 * 1024.0)
        let maxMB = Double(r.maxRssBytes) / (1024.0 * 1024.0)
        csv += String(format: "%@,%@,%@,%@,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.2f,%.2f,%.2f,%.2f,%.4f\n",
                      stageName, r.name, r.scope, r.unit, r.min, r.median, r.mean, r.p95, r.max, r.stddev, r.cvPercent, physMB, resMB, maxMB, r.cpuDeltaSec)
    }
    try Data(csv.utf8).write(to: outCSV, options: .atomic)
    print("ExtremeBench [\(stageName)] complete -> \(outJSON.path) & \(outCSV.path)")
}

let args = CommandLine.arguments
guard args.count >= 5 else {
    fputs("Usage: ExtremeBench <fixtures_dir> <out_json> <out_csv> <stage_name>\n", stderr)
    exit(2)
}
let fixturesURL = URL(fileURLWithPath: args[1])
let outJSON = URL(fileURLWithPath: args[2])
let outCSV = URL(fileURLWithPath: args[3])
let stageName = args[4]
try await MainActor.run {
    try runSuite(fixturesRoot: fixturesURL, outJSON: outJSON, outCSV: outCSV, stageName: stageName)
}
