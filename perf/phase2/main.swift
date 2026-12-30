import AppKit
import PDFKit

final class Weak<T: AnyObject> {
    weak var value: T?
    init(_ value: T?) { self.value = value }
}

func elapsed<T>(_ label: String, _ operation: () throws -> T) rethrows -> T {
    let start = ContinuousClock.now
    let value = try operation()
    measure(label, start.duration(to: .now))
    return value
}

func runIndex(_ fixtures: URL, cache: URL) throws {
    let index = WorkspaceIndex()
    let root = fixtures.appendingPathComponent("index-a")
    let other = fixtures.appendingPathComponent("index-b")
    let updated = root.appendingPathComponent("doc-0000.pdf")
    let original = try Data(contentsOf: updated)
    defer { try? original.write(to: updated, options: .atomic) }
    func rebuild(_ url: URL) {
        index.indexWorkspaceDirectory(url.path, generation: index.beginWorkspace(), legacyCache: cache)
    }
    elapsed("cold_build") { rebuild(root) }
    precondition(index.allDocuments().count == 2902)
    precondition(index.document(forPath: root.appendingPathComponent("large-scan.pdf").path)?.pageTexts.allSatisfy(\.isEmpty) == true)
    elapsed("warm_cache") { rebuild(root) }
    elapsed("search_hits_x8") {
        for _ in 0..<8 { precondition(index.search("ReaderFixture", within: root.path).count == 50) }
    }
    elapsed("search_misses_x8") {
        for _ in 0..<8 { precondition(index.search("NoSuchTerm", within: root.path).isEmpty) }
    }
    try Data(contentsOf: other.appendingPathComponent("only.pdf")).write(to: updated, options: .atomic)
    elapsed("one_update") { rebuild(root) }
    precondition(index.document(forPath: updated.path)?.pageTexts.first?.contains("OtherWorkspace") == true)
    elapsed("switch_workspace") { rebuild(other) }
    precondition(index.allDocuments().count == 1)
    elapsed("switch_back") { rebuild(root) }
    precondition(index.allDocuments().count == 2902)
}

func runSerialization() {
    let text = String(repeating: "é", count: 40_000_000)
    let document = IndexedDocument(path: "/tmp/fixture.pdf", mtime: 1, fileSize: 1, pageTexts: [text])
    let data = elapsed("serialize_80mb") { WorkspaceIndex.serialize([document]) }
    precondition(WorkspaceIndex.deserialize(data)?.first?.pageTexts.first?.utf8.count == WorkspaceIndex.maxPageTextLength)
}

@MainActor
func launchHome() -> AppDelegate {
    let start = ContinuousClock.now
    let application = NSApplication.shared
    application.setActivationPolicy(.prohibited)
    application.finishLaunching()
    let appKitReady = ContinuousClock.now
    let settings = SettingsManager.shared
    settings.rememberRecents = false
    settings.deepWorkspaceSearch = false
    settings.restoreWorkspaceDocument = false
    settings.restoreWorkspaceTabs = false
    settings.restoreReadingPos = false
    settings.documentTabsEnabled = true
    let app = AppDelegate()
    app.buildMainWindowAndViews()
    let window = app.window!
    window.setContentSize(NSSize(width: 1080, height: 600))
    window.contentView?.layoutSubtreeIfNeeded()
    let ready = ContinuousClock.now
    measure("home_ready", start.duration(to: ready))
    // Diagnostics only. Keep the end-to-end startup budget, including AppKit.
    measure("appkit_start", start.duration(to: appKitReady))
    measure("reader_setup", appKitReady.duration(to: ready))
    return app
}

@MainActor
func runUI(_ fixtures: URL, caseName: String, iterations: Int) throws
    -> (Weak<AppDelegate>, Weak<PDFPageThumbnailController>, Weak<WorkspaceOutlineController>) {
    let app = launchHome()
    let window = app.window!
    let workspaces = ["cycles-b", "cycles-a"].map { fixtures.appendingPathComponent($0) }
    let controller = app.pdfPageThumbnailController!
    let nameParts = caseName.split(separator: "-")
    let pageCount = Int(nameParts.last!)!
    let source = fixtures.appendingPathComponent(caseName + ".pdf")
    if iterations == 1 {
        let pdf = elapsed("open_pdf") { PDFDocument(url: source)! }
        precondition(pdf.pageCount == pageCount)
        controller.reload(for: pdf, documentPath: source.path)
        var images: [ObjectIdentifier: Weak<NSImage>] = [:]
        elapsed("thumbnail_fill") {
            for row in 0..<min(pageCount, 120) {
                autoreleasepool {
                    let card = controller.tableView(controller.tableView, viewFor: nil, row: row)!
                    if let image = card.subviews.compactMap({ ($0 as? NSImageView)?.image }).first {
                        images[ObjectIdentifier(image)] = Weak(image)
                    }
                }
            }
        }
        let liveImages = images.values.compactMap(\.value)
        let bytes = liveImages.reduce(0) { total, image in
            guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return total }
            return total + bitmap.bytesPerRow * bitmap.height
        }
        print("bitmap_bytes", bytes, "live_images", liveImages.count,
              "representation", liveImages.first?.representations.first.map { String(describing: type(of: $0)) } ?? "none")
        elapsed("thumbnail_revisit") {
            for row in 0..<min(pageCount, 120) {
                autoreleasepool {
                    _ = controller.tableView(controller.tableView, viewFor: nil, row: row)
                }
            }
        }
    }
    pump(window)
    measure("idle")
    pump(window, 0.6)
    measure("idle_end")
    var heldPDFs = 0
    var heldTabs = 0
    var heldRoots = 0
    var probes: [(Weak<PDFDocument>, Weak<TabSession>, Weak<WorkspaceNode>)] = []
    for i in 1...iterations {
        let refs = autoreleasepool {
            let previousRoot = Weak(app.workspaceController.rootNode)
            if iterations > 1 { app.openFolder(at: workspaces[i % workspaces.count]) }
            else { app.openFolder(at: fixtures) }
            let url = iterations > 1 ? workspaces[i % workspaces.count].appendingPathComponent(source.lastPathComponent) : source
            elapsed("reader_open") { app.openFile(at: url, fromWorkspaceSidebar: true) }
            if i == 1 { app.toggleRightSidebar(nil) }
            precondition(app.pdfView.document?.pageCount == pageCount)
            measure("loaded")
            let pdf = Weak(app.pdfView.document)
            let tab = Weak(app.tabManager.activeTab)
            if iterations == 1 {
                elapsed("page_jumps") {
                    for j in 0..<8 {
                        if let page = app.pdfView.document?.page(at: j * (pageCount / 8)) { app.pdfView.go(to: page) }
                        app.pdfView.layoutSubtreeIfNeeded()
                    }
                }
                elapsed("scroll") {
                    for step in 0..<12 {
                        app.pdfView.documentView?.scroll(NSPoint(x: 0, y: CGFloat(step * 180)))
                    }
                }
                elapsed("zoom") {
                    for factor in [0.8, 1.2, 1.0, 1.5, 1.0] {
                        app.pdfView.scaleFactor = factor
                        app.pdfView.layoutSubtreeIfNeeded()
                    }
                }
            } else {
                pump(window, 0.06)
            }
            app.closeAllTabs()
            precondition(app.tabManager.tabCount == 0 && app.pdfView.document == nil)
            return (pdf, tab, previousRoot)
        }
        probes.append(refs)
        pump(window, 0.15)
        heldPDFs += refs.0.value == nil ? 0 : 1
        heldTabs += refs.1.value == nil ? 0 : 1
        heldRoots += refs.2.value == nil ? 0 : 1
        if i == 1 || i % 5 == 0 { measure("closed_\(i)") }
    }
    pump(window, iterations > 1 ? 2 : 0.2)
    measure("settled")
    print("weak_non_nil", heldPDFs, heldTabs, heldRoots, "cycles", iterations)
    print("weak_settled", probes.filter { $0.0.value != nil }.count,
          probes.filter { $0.1.value != nil }.count, probes.filter { $0.2.value != nil }.count)
    if let marker = ProcessInfo.processInfo.environment["READER_PROBE_READY_FILE"] {
        let addresses = probes.compactMap { refs -> String? in
            guard let document = refs.0.value else { return nil }
            let pointer = Unmanaged.passUnretained(document).toOpaque()
            return "0x" + String(UInt(bitPattern: pointer), radix: 16)
        }
        try Data(addresses.joined(separator: "\n").utf8).write(to: URL(fileURLWithPath: marker), options: .atomic)
        pump(window, 20)
    }
    window.close()
    return (Weak(app), Weak(controller), Weak(app.workspaceController))
}

@MainActor
func runGeometry(_ fixtures: URL, output: URL) throws {
    let application = NSApplication.shared
    application.setActivationPolicy(.prohibited)
    application.finishLaunching()
    let settings = SettingsManager.shared
    settings.rememberRecents = false
    settings.deepWorkspaceSearch = false
    settings.restoreWorkspaceDocument = false
    settings.restoreWorkspaceTabs = false
    settings.documentTabsEnabled = true
    let app = AppDelegate()
    app.buildMainWindowAndViews()
    let window = app.window!
    let workspace = fixtures.appendingPathComponent("tabs")
    app.openFolder(at: workspace)
    let docs = try FileManager.default.contentsOfDirectory(at: workspace, includingPropertiesForKeys: nil)
    for url in docs.sorted(by: { $0.path < $1.path }) { app.openFile(at: url, fromWorkspaceSidebar: true) }
    app.toggleRightSidebar(nil)
    app.switchSidebarToIndex(0)
    for width: CGFloat in [740, 900, 1080, 1280] {
        window.setContentSize(NSSize(width: width, height: 640))
        try capture(window, name: "workspace-\(Int(width))", output: output)
    }
    app.closeAllTabs()
}

@MainActor
func runUIWithTeardown(_ fixtures: URL, caseName: String, iterations: Int) throws {
    let refs = try autoreleasepool {
        try runUI(fixtures, caseName: caseName, iterations: iterations)
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    print("controllers_after_window_close", refs.0.value != nil, refs.1.value != nil, refs.2.value != nil)
}

let args = CommandLine.arguments
let fixtures = URL(fileURLWithPath: args[1])
if args[2] == "index" {
    try runIndex(fixtures, cache: URL(fileURLWithPath: args[3]))
} else if args[2] == "helper" {
#if READER_COPY_QA && canImport(IridescenceNativeCore)
    let index = WorkspaceIndex()
    let folder = fixtures.appendingPathComponent("tabs")
    index.indexWorkspaceDirectory(folder.path, generation: index.beginWorkspace(), engineModeOverride: 1)
    precondition(index.snapshot.engine == .helper && index.snapshot.phase == .ready)
    precondition(index.allDocuments().count == 7)
    precondition(!index.search("ReaderFixture", within: folder.path).isEmpty)
    print("helper_ok")
#else
    preconditionFailure("Missing native indexer support")
#endif
} else if args[2] == "home" {
    let app = launchHome()
    app.window.close()
} else if args[2] == "serialize" {
    runSerialization()
} else if args[2] == "geometry" {
    try runGeometry(fixtures, output: URL(fileURLWithPath: args[3]))
} else if args[2] == "ocr" {
    let image = NSImage(size: NSSize(width: 720, height: 480), flipped: false) { rect in
        NSColor.white.setFill()
        rect.fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 38), .foregroundColor: NSColor.black
        ]
        for (i, line) in ["Synthetic Reader fixture", "Raster text for recognition", "Workspace benchmark"].enumerated() {
            (line as NSString).draw(at: NSPoint(x: 40, y: 380 - i * 75), withAttributes: attributes)
        }
        return true
    }
    let document = PDFDocument()
    document.insert(PDFPage(image: image)!, at: 0)
    let ocrFixture = fixtures.appendingPathComponent("ocr.pdf")
    precondition(document.write(to: ocrFixture))
    try await Task.detached {
        let document = PDFDocument(url: ocrFixture)!
        let page = document.page(at: 0)!
        precondition(page.string?.isEmpty != false)
        let result = try withExtendedLifetime(document) {
            try elapsed("raster_ocr") { try OCRService.recognizeText(on: page, pageIndex: 0) }
        }
        precondition(!result.text.isEmpty)
        print("recognized_characters", result.text.count)
    }.value
} else if args[2] == "regions" {
#if READER_COPY_QA
    let source = fixtures.appendingPathComponent("scan-100.pdf")
    let document = PDFDocument(url: source)!
    for i in 0..<20 {
        autoreleasepool {
            let page = document.page(at: i)!
            page.rotation = (i % 4) * 90
            let data = elapsed("region") {
                PDFCopy.png(page: page, region: CGRect(x: 35, y: 40, width: 530, height: 700))
            }
            precondition((data?.count ?? 0) > 1024)
        }
    }
    measure("region_closed")
#else
    preconditionFailure("Region probe requires READER_COPY_QA")
#endif
} else {
    try runUIWithTeardown(fixtures, caseName: args[2], iterations: Int(args[3])!)
}
