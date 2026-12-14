import AppKit
import Foundation
import PDFKit
import Vision
import XCTest
@testable import IridescenceCore

@MainActor
final class IridescenceTests: XCTestCase {

    func testWorkspaceSessionPreferencesAndRoundTrip() {
        let suite = "reader-session-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsManager(defaults: defaults)
        settings.saveWorkspaceSession(root: "/tmp/work", paths: ["/tmp/work/a.pdf", "/tmp/work/b.pdf"], active: "/tmp/work/b.pdf")
        XCTAssertEqual(settings.workspaceSession(root: "/tmp/work").paths, ["/tmp/work/a.pdf", "/tmp/work/b.pdf"])
        XCTAssertEqual(settings.workspaceSession(root: "/tmp/work").active, "/tmp/work/b.pdf")
        XCTAssertTrue(settings.restoreWorkspaceDocument)
        XCTAssertTrue(settings.restoreWorkspaceTabs)
        settings.restoreWorkspaceDocument = false
        settings.restoreWorkspaceTabs = false
        XCTAssertFalse(settings.restoreWorkspaceDocument)
        XCTAssertFalse(settings.restoreWorkspaceTabs)
    }

    func testIndexSearchIsScopedBeforeResultLimit() {
        let index = WorkspaceIndex()
        index.upsert(IndexedDocument(path: "/tmp/a/other.pdf", mtime: 0, fileSize: 0, pageTexts: ["needle"]))
        index.upsert(IndexedDocument(path: "/tmp/b/nested/target.pdf", mtime: 0, fileSize: 0, pageTexts: ["needle"]))
        XCTAssertEqual(index.search("needle", maxResults: 1, within: "/tmp/b").map(\.pdfPath), ["/tmp/b/nested/target.pdf"])
        XCTAssertTrue(index.search("needle", within: "/tmp/bogus").isEmpty)
    }

    func testWorkspaceIndexMigratesOnlyItsActiveWorkspaceAndRejectsLateWriters() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = directory.appendingPathComponent("Notes")
        let second = directory.appendingPathComponent("Notes Archive")
        for folder in [first, second] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: directory) }

        func fixture(in folder: URL, words: String) throws -> IndexedDocument {
            let path = folder.appendingPathComponent("Document.pdf").path
            VisualQAHarness.ensureRichTestPDF(at: path, forceSynthetic: true)
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            let date = try XCTUnwrap(attributes[.modificationDate] as? Date)
            let size = try XCTUnwrap(attributes[.size] as? UInt64)
            return IndexedDocument(path: path, mtime: UInt64(date.timeIntervalSince1970),
                                   fileSize: size, pageTexts: [words])
        }

        let firstPDF = try fixture(in: first, words: "First workspace needle")
        let secondPDF = try fixture(in: second, words: "Second workspace needle")
        let obsolete = IndexedDocument(path: first.appendingPathComponent("Missing.pdf").path,
                                       mtime: 0, fileSize: 0, pageTexts: ["Deleted needle"])
        let legacy = directory.appendingPathComponent("workspace_index.bin")
        let combined = WorkspaceIndex.serialize([firstPDF, secondPDF, obsolete])
        try combined.write(to: legacy)

        let index = WorkspaceIndex()
        let firstLoad = index.beginWorkspace()
        index.indexWorkspaceDirectory(first.path, generation: firstLoad, legacyCache: legacy)
        XCTAssertEqual(index.allDocuments(), [firstPDF])
        XCTAssertEqual(index.search("needle").map(\.pdfPath), [firstPDF.path])

        let secondLoad = index.beginWorkspace()
        XCTAssertTrue(index.allDocuments().isEmpty)
        index.indexWorkspaceDirectory(second.path, generation: secondLoad, legacyCache: legacy)
        index.indexWorkspaceDirectory(first.path, generation: firstLoad, legacyCache: legacy)
        XCTAssertEqual(index.allDocuments(), [secondPDF])
        XCTAssertTrue(index.search("needle", within: first.path).isEmpty)
        XCTAssertEqual(try Data(contentsOf: legacy), combined)

        // The per-workspace file is enough to reopen a migrated workspace.
        try FileManager.default.removeItem(at: legacy)
        let reopen = index.beginWorkspace()
        index.indexWorkspaceDirectory(first.path, generation: reopen, legacyCache: legacy)
        XCTAssertEqual(index.allDocuments(), [firstPDF])
        index.clear()
        index.indexWorkspaceDirectory(first.path, generation: reopen, legacyCache: legacy)
        XCTAssertTrue(index.allDocuments().isEmpty)
    }

    func testWorkspaceSearchRemainsAvailableWhenCacheCannotBeWritten() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = directory.appendingPathComponent("workspace")
        let path = workspace.appendingPathComponent("Notes.pdf").path
        let nonDirectory = directory.appendingPathComponent("blocked-cache")
        let legacy = nonDirectory.appendingPathComponent("legacy.bin")
        defer { try? FileManager.default.removeItem(at: directory) }
        VisualQAHarness.ensureRichTestPDF(at: path, title: "CacheBoundaryFixture", forceSynthetic: true)
        let marker = Data("Keep this file".utf8)
        try marker.write(to: nonDirectory, options: .atomic)

        let index = WorkspaceIndex()
        index.indexWorkspaceDirectory(workspace.path, generation: index.beginWorkspace(), legacyCache: legacy)
        XCTAssertEqual(index.allDocuments().map(\.path), [path])
        XCTAssertTrue(index.search("CacheBoundaryFixture", within: workspace.path).allSatisfy { $0.pdfPath == path })
        XCTAssertFalse(index.search("CacheBoundaryFixture", within: workspace.path).isEmpty)
        XCTAssertEqual(try Data(contentsOf: nonDirectory), marker)
    }

    func testWorkspaceIndexRebuildsAnUnreadableCachePayload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = directory.appendingPathComponent("workspace")
        let path = workspace.appendingPathComponent("Notes.pdf").path
        let legacy = directory.appendingPathComponent("legacy.bin")
        defer { try? FileManager.default.removeItem(at: directory) }
        VisualQAHarness.ensureRichTestPDF(at: path, title: "CacheReconstructionFixture", forceSynthetic: true)

        let index = WorkspaceIndex()
        index.indexWorkspaceDirectory(workspace.path, generation: index.beginWorkspace(), legacyCache: legacy)
        let directoryOfCaches = WorkspaceIndex.workspaceCacheDirectory(beside: legacy)
        let files = try FileManager.default.contentsOfDirectory(at: directoryOfCaches, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let cache = try XCTUnwrap(files.first)
        try Data("invalid cache payload".utf8).write(to: cache, options: .atomic)

        let reloaded = WorkspaceIndex()
        reloaded.indexWorkspaceDirectory(workspace.path, generation: reloaded.beginWorkspace(), legacyCache: legacy)
        XCTAssertEqual(reloaded.allDocuments(), index.allDocuments())
        XCTAssertEqual(WorkspaceIndex.deserialize(try Data(contentsOf: cache)), reloaded.allDocuments())
    }

    func testWorkspaceIndexAcceptsPreEpochModificationDates() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = directory.appendingPathComponent("workspace")
        let path = workspace.appendingPathComponent("Archive.pdf").path
        let legacy = directory.appendingPathComponent("legacy.bin")
        defer { try? FileManager.default.removeItem(at: directory) }
        VisualQAHarness.ensureRichTestPDF(at: path, title: "Archive", forceSynthetic: true)
        let index = WorkspaceIndex()
        for timestamp in [-1_000.0, -900.0] {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: timestamp)], ofItemAtPath: path
            )
            let recorded = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)
            XCTAssertLessThan(recorded.timeIntervalSince1970, 0)
            index.indexWorkspaceDirectory(workspace.path, generation: index.beginWorkspace(), legacyCache: legacy)
            let indexed = try XCTUnwrap(index.document(forPath: path))
            XCTAssertEqual(indexed.mtime, UInt64(bitPattern: Int64(timestamp)))
            XCTAssertFalse(indexed.pageTexts.isEmpty)
        }
    }

    func testWorkspaceSearchIncludesLinkedFolderAndHighlightsResult() throws {
        _ = NSApplication.shared
        let parent = URL(fileURLWithPath: "/tmp/pdf-search-\(UUID().uuidString)")
        let workspace = parent.appendingPathComponent("workspace")
        let external = parent.appendingPathComponent("external")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        try FileManager.default.createSymbolicLink(at: workspace.appendingPathComponent("linked"), withDestinationURL: external)
        let pdf = external.appendingPathComponent("test.pdf")
        VisualQAHarness.ensureRichTestPDF(at: pdf.path)
        let linkedPDF = workspace.appendingPathComponent("linked/test.pdf").path
        let collected = WorkspaceNode.collectAllPDFPaths(in: workspace.path)
        XCTAssertTrue(collected.contains(linkedPDF), "Collected: \(collected), expected: \(linkedPDF)")
        let index = WorkspaceIndex()
        index.upsert(IndexedDocument(path: linkedPDF, mtime: 0, fileSize: 0, pageTexts: ["cryptanalysis"]))
        XCTAssertEqual(index.search("cryptanalysis", within: workspace.path).count, 1)
        XCTAssertEqual(index.search("cryptanalysis", within: external.path).map(\.pdfPath), [linkedPDF])
        let doc = try XCTUnwrap(PDFDocument(url: pdf))
        let view = PDFView()
        view.document = doc
        let controller = PDFSearchController(pdfView: view)
        XCTAssertTrue(controller.highlightMatch("cryptanalysis", onPage: 0))
        XCTAssertEqual(view.currentSelection?.string?.lowercased(), "cryptanalysis")
    }

    func testReopeningWorkspaceRestoresTabsAndCanStartEmpty() throws {
        _ = NSApplication.shared
        let settings = SettingsManager.shared
        let oldDocument = settings.restoreWorkspaceDocument
        let oldTabs = settings.restoreWorkspaceTabs
        let oldIndexing = settings.deepWorkspaceSearch
        let oldRecents = settings.rememberRecents
        defer { settings.restoreWorkspaceDocument = oldDocument; settings.restoreWorkspaceTabs = oldTabs; settings.deepWorkspaceSearch = oldIndexing; settings.rememberRecents = oldRecents }
        settings.deepWorkspaceSearch = false
        settings.rememberRecents = false
        let root = URL(fileURLWithPath: "/tmp/pdf-session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        defer {
            var sessions = UserDefaults.standard.dictionary(forKey: SettingsKeys.workspaceSessions) ?? [:]
            sessions.removeValue(forKey: root.path)
            UserDefaults.standard.set(sessions, forKey: SettingsKeys.workspaceSessions)
        }
        let first = root.appendingPathComponent("a.pdf")
        let second = root.appendingPathComponent("b.pdf")
        VisualQAHarness.ensureRichTestPDF(at: first.path)
        VisualQAHarness.ensureRichTestPDF(at: second.path)
        settings.saveWorkspaceSession(root: root.path, paths: [first.path, second.path], active: second.path)
        settings.restoreWorkspaceDocument = true
        settings.restoreWorkspaceTabs = true
        let app = AppDelegate()
        app.buildMainWindowAndViews()
        defer { app.window.close() }
        XCTAssertTrue(app.inspectorSplitItem.isCollapsed)
        app.openFolder(at: root)
        XCTAssertEqual(app.tabManager.activeTab?.path, second.path)
        XCTAssertEqual(app.tabManager.tabs.map(\.path), [first.path, second.path])
        if let directory = ProcessInfo.processInfo.environment["IRIDESCENCE_SESSION_QA_DIR"] {
            app.toggleRightSidebar(nil)
            app.switchSidebarToIndex(2)
            app.window.makeKeyAndOrderFront(nil)
            VisualQAHarness.pumpRunLoop(0.2)
            XCTAssertTrue(VisualQAHarness.captureWindowToPNG(app.window, outPath: "\(directory)/workspace-search.png"))
        }
        settings.restoreWorkspaceDocument = false
        app.openFolder(at: root)
        XCTAssertNil(app.pdfView.document)
        XCTAssertFalse(app.explorerSplitItem.isCollapsed)
        settings.restoreWorkspaceDocument = true
        settings.restoreWorkspaceTabs = false
        let fresh = AppDelegate()
        fresh.buildMainWindowAndViews()
        defer { fresh.window.close() }
        fresh.openFolder(at: root)
        XCTAssertEqual(fresh.tabManager.tabs.map(\.path), [second.path])
    }

    func testPaletteTypingDoesNotScanWorkspaceOnMainThread() throws {
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: "/tmp/pdf-palette-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<1000 {
            _ = FileManager.default.createFile(atPath: root.appendingPathComponent("document-\(i).pdf").path, contents: Data())
        }
        let start = CFAbsoluteTimeGetCurrent()
        let paths = WorkspaceNode.collectAllPDFPaths(in: root.path)
        let scanTime = CFAbsoluteTimeGetCurrent() - start
        let palette = CommandPaletteController()
        palette.workspaceFilesProvider = { paths }
        palette.recentFilesProvider = { [] }
        palette.searchField.stringValue = "document-99"
        let keyStart = CFAbsoluteTimeGetCurrent()
        palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        let keyTime = CFAbsoluteTimeGetCurrent() - keyStart
        print("PALETTE_QA files=\(paths.count) synchronous_scan=\(scanTime) key_handler=\(keyTime)")
        XCTAssertEqual(paths.count, 1000)
        XCTAssertLessThan(keyTime, scanTime)
        let deadline = Date().addingTimeInterval(5)
        while palette.items.isEmpty && Date() < deadline { VisualQAHarness.pumpRunLoop(0.05) }
        XCTAssertTrue(palette.items.contains { $0.title == "document-99" })
    }

    func testWorkspaceRowsUseAvailableWidthAfterResizingAndIndentation() throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: "/tmp/reader-sidebar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let nested = folder.appendingPathComponent("M0/Q1/302/Exams/Quelques sujets corrigés")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let pdf = nested.appendingPathComponent("examen-2026-mathematiques-discretes-version-corrigee.pdf")
        VisualQAHarness.ensureRichTestPDF(at: pdf.path, forceSynthetic: true)
        let controller = WorkspaceOutlineController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 230, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = controller.containerView
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        controller.loadWorkspace(rootURL: folder)
        controller.outlineView.expandItem(nil, expandChildren: true)
        var previousWidth: CGFloat?
        var previousLabelWidth: CGFloat?
        for width: CGFloat in [230, 360, 230, 360] {
            window.setContentSize(NSSize(width: width, height: 600))
            controller.containerView.layoutSubtreeIfNeeded()
            VisualQAHarness.pumpRunLoop(0.05)
            let outline = controller.outlineView
            XCTAssertEqual(outline.bounds.width, controller.scrollView.contentSize.width, accuracy: 2)
            let row = outline.numberOfRows - 1
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true))
            cell.layoutSubtreeIfNeeded()
            let label = try XCTUnwrap(cell.subviews.compactMap { $0 as? NSTextField }.first)
            let labelRect = outline.convert(label.bounds, from: label)
            XCTAssertGreaterThan(labelRect.width, 20)
            XCTAssertEqual(labelRect.maxX, outline.bounds.maxX - 8, accuracy: 16,
                           "An indented filename must extend to the sidebar's trailing edge")
            XCTAssertEqual(label.toolTip, pdf.lastPathComponent)
            if let previousWidth, let previousLabelWidth {
                XCTAssertEqual(labelRect.width - previousLabelWidth, width - previousWidth, accuracy: 1)
            }
            previousWidth = width
            previousLabelWidth = labelRect.width
        }
        if let directory = ProcessInfo.processInfo.environment["IRIDESCENCE_SIDEBAR_QA_DIR"] {
            for dark in [false, true] {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                VisualQAHarness.pumpRunLoop(0.1)
                let theme = dark ? "dark" : "light"
                XCTAssertTrue(VisualQAHarness.captureWindowToPNG(window, outPath: "\(directory)/sidebar-\(theme).png"))
            }
        }
    }

    func testWindowGeometryFitsDisplaysSmallerThanPreferredMinimum() {
        for visible in [NSRect(x: -640, y: 30, width: 640, height: 450),
                        NSRect(x: 1440, y: -300, width: 720, height: 500)] {
            for kind: WindowKind in [.home, .reader, .palette, .utility] {
                let frame = WindowGeometry.sanitizeRect(NSRect(x: 5000, y: 1000, width: 1600, height: 1000), for: kind, in: visible)
                XCTAssertTrue(visible.contains(frame), "\(kind): \(frame) exceeds \(visible)")
            }
        }
    }

    func testSidebarDividerDragMovesBothSides() throws {
        _ = NSApplication.shared
        let app = AppDelegate()
        app.buildMainWindowAndViews()
        defer { app.window.close() }
        let path = "/tmp/pdf-divider-\(UUID().uuidString).pdf"
        defer { try? FileManager.default.removeItem(atPath: path) }
        VisualQAHarness.ensureRichTestPDF(at: path)
        app.openFile(at: URL(fileURLWithPath: path))
        if app.explorerSplitItem.isCollapsed { app.toggleLeftSidebar(nil) }
        if app.inspectorSplitItem.isCollapsed { app.toggleRightSidebar(nil) }
        app.window.makeKeyAndOrderFront(nil)
        VisualQAHarness.pumpRunLoop(1.0)
        let windowFrame = app.window.frame
        let split = app.splitViewController.splitView
        split.layoutSubtreeIfNeeded()
        func boundary(_ index: Int) -> CGFloat {
            let pane = app.splitViewController.splitViewItems[index].viewController.view
            return pane.convert(pane.bounds, to: split).maxX
        }
        let edgePoint = split.convert(NSPoint(x: 20, y: split.bounds.midY), to: split.superview)
        XCTAssertFalse(split.hitTest(edgePoint) === split, "The workspace's outer edge must stay clickable")
        func dragDivider(_ index: Int, by delta: CGFloat) throws {
            let before = boundary(index)
            let start = split.convert(NSPoint(x: before + 12, y: split.bounds.midY), to: nil)
            let end = NSPoint(x: start.x + delta, y: start.y)
            let number = app.window.windowNumber
            func event(_ type: NSEvent.EventType, _ location: NSPoint) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: number, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            let down = try event(.leftMouseDown, start)
            let drag = try event(.leftMouseDragged, end)
            let up = try event(.leftMouseUp, end)
            NSApp.postEvent(drag, atStart: false)
            NSApp.postEvent(up, atStart: false)
            split.mouseDown(with: down)
            split.layoutSubtreeIfNeeded()
            let after = boundary(index)
            XCTAssertGreaterThan(abs(after - before), 10, "Divider \(index) should follow the drag")
        }
        try dragDivider(0, by: 35)
        try dragDivider(0, by: -35)
        try dragDivider(1, by: -35)
        try dragDivider(1, by: 35)
        app.toggleLeftSidebar(nil)
        app.toggleRightSidebar(nil)
        VisualQAHarness.pumpRunLoop(0.1)
        XCTAssertTrue(app.explorerSplitItem.isCollapsed)
        XCTAssertTrue(app.inspectorSplitItem.isCollapsed)
        XCTAssertEqual(app.window.frame, windowFrame)
        XCTAssertFalse(split.hitTest(edgePoint) === split, "Collapsed sidebars must not create invisible resize targets")
        app.toggleLeftSidebar(nil)
        app.toggleRightSidebar(nil)
        XCTAssertFalse(app.explorerSplitItem.isCollapsed)
        XCTAssertFalse(app.inspectorSplitItem.isCollapsed)
    }

    func testReaderTransitionsAndSidebarsPreserveWindowFrameAndFitPDF() throws {
        _ = NSApplication.shared
        let app = AppDelegate()
        SettingsManager.shared.registerDefaults()
        app.buildMainWindowAndViews()
        defer { app.window.close() }
        let path = "/tmp/reader-window-regression-\(UUID().uuidString).pdf"
        defer { try? FileManager.default.removeItem(atPath: path) }
        VisualQAHarness.ensureRichTestPDF(at: path, forceSynthetic: true)
        let frame = WindowGeometry.sanitizeRect(NSRect(x: 100, y: 100, width: 800, height: 600), for: .home, in: WindowGeometry.activeVisibleFrame())
        app.window.setFrame(frame, display: true)
        app.openFile(at: URL(fileURLWithPath: path))
        VisualQAHarness.pumpRunLoop(0.1)
        XCTAssertEqual(app.window.frame, frame, "Opening a document must retain the chosen frame")
        if !app.inspectorSplitItem.isCollapsed { app.toggleRightSidebar(nil) }
        if !app.explorerSplitItem.isCollapsed { app.toggleLeftSidebar(nil) }
        VisualQAHarness.pumpRunLoop(0.3)
        let before = app.window.frame
        app.pdfView.autoScales = false
        app.pdfView.scaleFactor = 3
        app.toggleLeftSidebar(nil)
        app.toggleRightSidebar(nil)
        VisualQAHarness.pumpRunLoop(0.4)
        let split = app.splitViewController.splitView
        let divider = NSRect(x: 230, y: 0, width: 1, height: 300)
        let hit = app.splitViewController.splitView(split, effectiveRect: divider, forDrawnRect: divider, ofDividerAt: 0)
        XCTAssertGreaterThanOrEqual(hit.width, 13, "Divider should offer a wider drag target")
        split.layoutSubtreeIfNeeded()
        let leftPane = app.explorerSplitItem.viewController.view
        let boundary = leftPane.convert(leftPane.bounds, to: split).maxX
        for offset: CGFloat in [-4, 4] {
            let point = split.convert(NSPoint(x: boundary + offset, y: split.bounds.midY), to: split.superview)
            XCTAssertTrue(split.hitTest(point) === split, "Both sides of the divider must receive the mouse")
        }
        let inspectorWidth = app.inspectorSplitItem.viewController.view.frame.width
        app.switchSidebarToIndex(4)
        app.window.contentView?.layoutSubtreeIfNeeded()
        VisualQAHarness.pumpRunLoop(0.1)
        XCTAssertEqual(app.inspectorSplitItem.viewController.view.frame.width, inspectorWidth, accuracy: 1, "Changing inspector section must not change its width")
        XCTAssertEqual(app.window.frame, before)
        XCTAssertFalse(app.explorerSplitItem.isCollapsed)
        XCTAssertFalse(app.inspectorSplitItem.isCollapsed)
        XCTAssertTrue(app.pdfView.autoScales)
        XCTAssertLessThan(app.pdfView.scaleFactor, 3)
        // Several long titles must not become an implicit minimum window width.
        for number in 0..<5 {
            let extra = URL(fileURLWithPath: "/tmp/reader-long-title-\(UUID().uuidString)-\(number)-protocol-verification.pdf")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: extra)
            app.openFile(at: extra)
            try FileManager.default.removeItem(at: extra)
        }
        app.window.setFrame(before, display: true)
        if app.explorerSplitItem.isCollapsed { app.toggleLeftSidebar(nil) }
        app.toggleLeftSidebar(nil)
        app.toggleLeftSidebar(nil)
        VisualQAHarness.pumpRunLoop(0.3)
        XCTAssertEqual(app.window.frame, before, "Long tabs must overflow inside the window")
        func checkTabControls(in view: NSView) {
            for child in view.subviews where !child.isHidden {
                if child is NSButton {
                    let rect = app.tabBarView.convert(child.bounds, from: child)
                    XCTAssertTrue(app.tabBarView.bounds.insetBy(dx: -1, dy: -1).contains(rect), "Tab control clipped: \(rect)")
                }
                checkTabControls(in: child)
            }
        }
        checkTabControls(in: app.tabBarView)
        app.toggleFocusMode(nil)
        app.toggleFocusMode(nil)
        app.findInDocument(nil)
        VisualQAHarness.pumpRunLoop(0.2)
        XCTAssertEqual(app.window.frame, before)
        let smallFrame = NSRect(x: before.minX, y: before.minY, width: 616, height: 480)
        app.window.minSize = smallFrame.size
        app.window.setFrame(smallFrame, display: true)
        if !app.explorerSplitItem.isCollapsed { app.toggleLeftSidebar(nil) }
        if app.inspectorSplitItem.isCollapsed { app.toggleRightSidebar(nil) }
        app.toggleLeftSidebar(nil)
        VisualQAHarness.pumpRunLoop(0.2)
        XCTAssertEqual(app.window.frame, smallFrame)
        XCTAssertFalse(app.explorerSplitItem.isCollapsed)
        XCTAssertTrue(app.inspectorSplitItem.isCollapsed)
    }

    func testDocumentOpenRequestParsesSafePageFragment() throws {
        let url = try XCTUnwrap(URL(string: "file:///tmp/source.pdf#page=3"))
        let request = try XCTUnwrap(ReaderOpenRequest(url: url))
        XCTAssertEqual(request.fileURL.path, "/tmp/source.pdf")
        XCTAssertEqual(request.pageIndex, 2)
        XCTAssertNil(ReaderOpenRequest(url: try XCTUnwrap(URL(string: "https://example.com/source.pdf#page=3"))))
        XCTAssertNil(ReaderOpenRequest(url: try XCTUnwrap(URL(string: "file:///tmp/source.pdf#page=0"))))
        XCTAssertNil(ReaderOpenRequest(url: try XCTUnwrap(URL(string: "file:///tmp/source.pdf#page=1&execute=x"))))
    }

    func testExternalOpenRequestRequiresConfirmationAndRejectsMalformedLinks() throws {
        let good = try XCTUnwrap(URL(string: "iridescence-reader://open?path=%2Ftmp%2Fsource.pdf&page=3"))
        let request = try XCTUnwrap(ReaderOpenRequest(url: good))
        XCTAssertTrue(request.requiresConfirmation)
        XCTAssertEqual(request.fileURL.path, "/tmp/source.pdf")
        XCTAssertEqual(request.pageIndex, 2)
        XCTAssertNil(ReaderOpenRequest(url: try XCTUnwrap(URL(string: "iridescence-reader://open?path=%2Ftmp%2Fsource.pdf&page=3&page=4"))))
        XCTAssertNil(ReaderOpenRequest(url: try XCTUnwrap(URL(string: "iridescence-reader://open?path=relative.pdf&page=3"))))
        XCTAssertNil(ReaderOpenRequest(url: try XCTUnwrap(URL(string: "iridescence-reader://open:8080?path=%2Ftmp%2Fsource.pdf&page=3"))))
        XCTAssertNil(ReaderOpenRequest(url: try XCTUnwrap(URL(string: "file://remote.example/tmp/source.pdf#page=3"))))
    }

    // MARK: - 1. File Identity & Symlink Canonicalization Tests

    func testCanonicalPathStripsPrivatePrefixAndNormalizes() {
        XCTAssertEqual(UIConstants.canonicalPath("/private/tmp/sample.pdf"), "/tmp/sample.pdf")
        XCTAssertEqual(UIConstants.canonicalPath("/tmp/sample.pdf"), "/tmp/sample.pdf")
        XCTAssertEqual(UIConstants.canonicalPath("/private/var/folders/test.pdf"), "/var/folders/test.pdf")
        XCTAssertEqual(UIConstants.canonicalPath("   "), "")
    }

    // MARK: - 2. Bounded Logger Tests

    func testAppLoggerEnforcesMaxBufferSizeAndPauseState() {
        let logger = AppLogger()
        for i in 0..<(AppLogger.maxBufferSize + 150) {
            logger.log(.pdf, "Entry \(i)")
        }
        XCTAssertEqual(logger.count(), AppLogger.maxBufferSize)
        XCTAssertEqual(logger.entries().first?.message, "Entry 150")
        XCTAssertEqual(logger.entries().last?.message, "Entry \(AppLogger.maxBufferSize + 149)")

        logger.isPaused = true
        logger.log(.error, "Should not be recorded while paused")
        XCTAssertEqual(logger.entries().last?.message, "Entry \(AppLogger.maxBufferSize + 149)")

        logger.isPaused = false
        logger.clear()
        XCTAssertEqual(logger.count(), 0)
    }

    // MARK: - 3. Window Geometry Clamping & NaN Sanitization Tests

    func testWindowGeometrySanitizesNaNAndClampsToVisibleScreen() {
        let visible = NSRect(x: 0, y: 25, width: 1280, height: 775)

        let nanRect = NSRect(x: CGFloat.nan, y: CGFloat.infinity, width: -50, height: CGFloat.nan)
        let sanitizedNaN = WindowGeometry.sanitizeRect(nanRect, for: .home, in: visible)
        XCTAssertEqual(sanitizedNaN.width, WindowKind.home.defaultSize.width)
        XCTAssertEqual(sanitizedNaN.height, WindowKind.home.defaultSize.height)
        XCTAssertTrue(visible.contains(sanitizedNaN))

        let hugeRect = NSRect(x: 5000, y: -2000, width: 3000, height: 2000)
        let sanitizedHuge = WindowGeometry.sanitizeRect(hugeRect, for: .reader, in: visible)
        XCTAssertLessThanOrEqual(sanitizedHuge.width, visible.width - 24.0)
        XCTAssertLessThanOrEqual(sanitizedHuge.height, visible.height - 24.0)
        XCTAssertGreaterThanOrEqual(sanitizedHuge.origin.x, visible.origin.x)
        XCTAssertGreaterThanOrEqual(sanitizedHuge.origin.y, visible.origin.y)
    }

    // MARK: - 4. Settings Persistence & Restore Defaults Tests

    func testSettingsManagerPersistenceAndRestoreDefaults() {
        let suiteName = "com.iridecence.tests.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mgr = SettingsManager(defaults: defaults)
        XCTAssertTrue(mgr.restoreSession)
        XCTAssertEqual(mgr.defaultDisplayMode, 1)
        XCTAssertEqual(mgr.defaultZoomMode, 0)
        XCTAssertFalse(mgr.showHiddenFiles)

        mgr.restoreSession = false
        mgr.defaultDisplayMode = 2
        mgr.defaultHighlightColorIndex = 3
        mgr.showHiddenFiles = true
        mgr.appearanceMode = 2

        XCTAssertFalse(mgr.restoreSession)
        XCTAssertEqual(mgr.defaultDisplayMode, 2)
        XCTAssertEqual(mgr.defaultHighlightColorIndex, 3)
        XCTAssertTrue(mgr.showHiddenFiles)
        XCTAssertEqual(mgr.appearanceMode, 2)

        mgr.restoreAllDefaults()
        XCTAssertTrue(mgr.restoreSession)
        XCTAssertEqual(mgr.defaultDisplayMode, 1)
        XCTAssertEqual(mgr.defaultHighlightColorIndex, 0)
        XCTAssertFalse(mgr.showHiddenFiles)
        XCTAssertEqual(mgr.appearanceMode, 0)
    }

    // MARK: - 5. Bookmarks Serialization, Symlink Matching, Migration & Markdown Export Tests

    func testBookmarksLifecycleAndMigrationAndMarkdownExport() {
        let suiteName = "com.iridecence.tests.bookmarks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mgr = BookmarksManager(defaults: defaults)
        let added = mgr.toggleBookmark(pdfPath: "/private/tmp/docA.pdf", pageIndex: 4, defaultLabel: "Chapter 2")
        XCTAssertTrue(added)
        XCTAssertTrue(mgr.isBookmarked(pdfPath: "/tmp/docA.pdf", pageIndex: 4))

        let list = mgr.getBookmarks(forDocument: "/tmp/docA.pdf")
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list.first?.label, "Chapter 2")
        XCTAssertEqual(list.first?.pageIndex, 4)

        mgr.migrateBookmarks(from: "/tmp/docA.pdf", to: "/tmp/docB.pdf")
        let migrated = mgr.getBookmarks(forDocument: "/private/tmp/docB.pdf")
        XCTAssertEqual(migrated.count, 1)
        XCTAssertEqual(migrated.first?.label, "Chapter 2")

        let annots = [
            AnnotationSummary(pageIndex: 1, subtype: "Highlight", textPreview: "Key cryptographic lemma", bounds: NSRect(x: 10, y: 10, width: 100, height: 20))
        ]
        let md = mgr.exportNotesAndAnnotationsMarkdown(pdfPath: "/tmp/docB.pdf", title: "Doc B", annotations: annots)
        XCTAssertTrue(md.contains("# Notes & Annotations: Doc B"))
        XCTAssertTrue(md.contains("Page 5** — Chapter 2"))
        XCTAssertTrue(md.contains("[Highlight] Page 2**: \"Key cryptographic lemma\""))

        let toggledOff = mgr.toggleBookmark(pdfPath: "/tmp/docA.pdf", pageIndex: 4, defaultLabel: "Chapter 2")
        XCTAssertFalse(toggledOff)
        XCTAssertFalse(mgr.isBookmarked(pdfPath: "/tmp/docA.pdf", pageIndex: 4))
    }

    // MARK: - 6. Workspace IRIDX1 Binary Index & Defensive DoS Bounds Tests

    func testWorkspaceIndexSerializationCapsUTF8Bytes() throws {
        let path = "/" + String(repeating: "x", count: WorkspaceIndex.maxPathLength)
        let text = String(repeating: "é", count: WorkspaceIndex.maxPageTextLength / 2 + 2)
        let original = IndexedDocument(path: path, mtime: 123, fileSize: 456, pageTexts: [text, "next"])
        let decoded = try XCTUnwrap(WorkspaceIndex.deserialize(WorkspaceIndex.serialize([original]))?.first)
        XCTAssertEqual(decoded.path, String(path.prefix(WorkspaceIndex.maxPathLength)))
        XCTAssertEqual(decoded.pageTexts, [String(text.prefix(WorkspaceIndex.maxPageTextLength / 2)), "next"])
        XCTAssertEqual(decoded.mtime, original.mtime)
        XCTAssertEqual(decoded.fileSize, original.fileSize)
    }

    func testWorkspaceIndexBinaryRoundtripAndSearch() {
        let docs = [
            IndexedDocument(
                path: "/tmp/ws/paper1.pdf",
                mtime: 1_700_000_000,
                fileSize: 42_000,
                pageTexts: ["Introduction to differential cryptanalysis", "Linear approximations in block ciphers"]
            ),
            IndexedDocument(
                path: "/tmp/ws/paper2.pdf",
                mtime: 1_700_000_100,
                fileSize: 84_000,
                pageTexts: ["Zero-knowledge proofs and protocol verification"]
            )
        ]

        let data = WorkspaceIndex.serialize(docs)
        let decoded = WorkspaceIndex.deserialize(data)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.count, 2)
        XCTAssertEqual(decoded?.first?.pageTexts.count, 2)

        let idx = WorkspaceIndex()
        for d in docs { idx.upsert(d) }
        let matches = idx.search("cryptanalysis")
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches.first?.fileName, "paper1.pdf")
        XCTAssertEqual(matches.first?.pageIndex, 0)
    }

    func testWorkspaceIndexRejectsCorruptedAndOutOfBoundsPayloads() {
        let badHeader = Data("BADHDR0000".utf8)
        XCTAssertNil(WorkspaceIndex.deserialize(badHeader))

        var excessiveItems = Data("IRIDX1".utf8)
        var countLE = UInt32(60_000).littleEndian
        withUnsafeBytes(of: &countLE) { excessiveItems.append(contentsOf: $0) }
        XCTAssertNil(WorkspaceIndex.deserialize(excessiveItems))

        var excessivePath = Data("IRIDX1".utf8)
        var oneLE = UInt32(1).littleEndian
        var pathLenLE = UInt32(9_999).littleEndian
        withUnsafeBytes(of: &oneLE) { excessivePath.append(contentsOf: $0) }
        withUnsafeBytes(of: &pathLenLE) { excessivePath.append(contentsOf: $0) }
        XCTAssertNil(WorkspaceIndex.deserialize(excessivePath))
    }

    // MARK: - 7. TabManager, Reopen Closed Tab & AZERTY/QWERTY Keycode Tests

    func testTabManagerLifecycleAndKeyCodes() {
        let mgr = TabManager()
        let doc1 = PDFDocument()
        let doc2 = PDFDocument()

        let i0 = mgr.addTab(path: "/tmp/tab1.pdf", title: "tab1", document: doc1, mode: .standaloneDocument)
        let i1 = mgr.addTab(path: "/tmp/tab2.pdf", title: "tab2", document: doc2, mode: .workspace, workspaceRoot: "/tmp")
        XCTAssertEqual(i0, 0)
        XCTAssertEqual(i1, 1)
        XCTAssertEqual(mgr.tabCount, 2)
        XCTAssertEqual(mgr.activeIndex, 1)

        let dupIdx = mgr.addTab(path: "/private/tmp/tab1.pdf", title: "tab1", document: doc1, mode: .standaloneDocument)
        XCTAssertEqual(dupIdx, 0)
        XCTAssertEqual(mgr.tabCount, 2)
        XCTAssertEqual(mgr.activeIndex, 0)

        XCTAssertEqual(mgr.nextIndex(), 1)
        XCTAssertEqual(mgr.prevIndex(), 1)

        let removed = mgr.removeTab(at: 1, recordClosed: true)
        XCTAssertEqual(removed?.title, "tab2")
        XCTAssertEqual(mgr.tabCount, 1)

        let reopened = mgr.popLastClosedTab()
        XCTAssertEqual(reopened?.path, "/tmp/tab2.pdf")
        XCTAssertEqual(reopened?.mode, .workspace)

        let expectedKeyCodes: [(UInt16, Int)] = [
            (18, 1), (19, 2), (20, 3), (21, 4), (23, 5), (22, 6), (26, 7), (28, 8), (25, 9)
        ]
        for (code, num) in expectedKeyCodes {
            XCTAssertEqual(TabManager.tabNumberForKeyCode(code), num)
        }
        XCTAssertNil(TabManager.tabNumberForKeyCode(99))
    }

    // MARK: - 8. Annotations, Multi-Line QuadPoints & MASTER Read-Only Protection Tests

    func testMasterDirectoryProtectionAndSafeSaveAndAnnotations() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertTrue(AnnotationsManager.isMasterProtectedPath("\(home)/Documents/MASTER/test.pdf"))
        XCTAssertTrue(AnnotationsManager.isMasterProtectedPath("\(home)/Documents/MASTER"))
        XCTAssertTrue(AnnotationsManager.isMasterProtectedPath("\(home)/documents/master/test.pdf"))
        XCTAssertTrue(AnnotationsManager.isMasterProtectedPath("\(home)/Documents/Master/nested/test.pdf"))
        XCTAssertTrue(AnnotationsManager.isMasterProtectedPath("\(home)/Documents/Sub/../MASTER/test.pdf"))
        XCTAssertFalse(AnnotationsManager.isMasterProtectedPath("/tmp/iridescence-unit-test.pdf"))
        XCTAssertFalse(AnnotationsManager.isMasterProtectedPath("\(home)/Documents/Masterpiece/safe.pdf"))

        let dummyDoc = PDFDocument()
        XCTAssertThrowsError(try AnnotationsManager.saveDocumentSafely(dummyDoc, to: "\(home)/Documents/MASTER/forbidden.pdf")) { error in
            XCTAssertEqual(error as? AnnotationSaveError, .masterDirectoryProtected)
        }

        let tmpPath = "/tmp/iridescence-unit-tests-\(UUID().uuidString)/annot_test.pdf"
        defer { try? FileManager.default.removeItem(atPath: (tmpPath as NSString).deletingLastPathComponent) }

        VisualQAHarness.ensureRichTestPDF(at: tmpPath, title: "Annotation Unit Test", forceSynthetic: true)
        let pdfView = PDFView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        guard let doc = PDFDocument(url: URL(fileURLWithPath: tmpPath)) else {
            XCTFail("Expected test PDF to load")
            return
        }
        pdfView.document = doc

        if let page0 = doc.page(at: 0),
           let sel = page0.selection(for: NSRect(x: 50, y: 420, width: 490, height: 220)) {
            pdfView.setCurrentSelection(sel, animate: false)
            let added = AnnotationsManager.addAnnotationToSelection(in: pdfView, type: .highlight)
            XCTAssertTrue(added)
        }

        let beforeSave = AnnotationsManager.getDocumentAnnotations(in: doc)
        XCTAssertGreaterThanOrEqual(beforeSave.count, 1)

        try AnnotationsManager.saveDocumentSafely(doc, to: tmpPath)

        guard let reloaded = PDFDocument(url: URL(fileURLWithPath: tmpPath)) else {
            XCTFail("Expected saved PDF to reload")
            return
        }
        let afterSave = AnnotationsManager.getDocumentAnnotations(in: reloaded)
        XCTAssertEqual(afterSave.count, beforeSave.count)
    }

    // MARK: - 9. Workspace Traversal, Hidden Files & Folder Switching Tests

    func testWorkspaceDirectoryScanningAndPDFCollection() throws {
        let baseDir = "/tmp/iridescence-ws-test-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: baseDir) }

        try FileManager.default.createDirectory(atPath: "\(baseDir)/SubFolder", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: "\(baseDir)/.hiddenDir", withIntermediateDirectories: true)
        VisualQAHarness.ensureRichTestPDF(at: "\(baseDir)/root_doc.pdf", forceSynthetic: true)
        VisualQAHarness.ensureRichTestPDF(at: "\(baseDir)/SubFolder/nested_doc.pdf", forceSynthetic: true)
        VisualQAHarness.ensureRichTestPDF(at: "\(baseDir)/.hidden_doc.pdf", forceSynthetic: true)
        try "ignore me".write(toFile: "\(baseDir)/notes.txt", atomically: true, encoding: .utf8)

        let visibleChildren = WorkspaceNode.scanImmediateChildren(at: baseDir, showHiddenFiles: false)
        XCTAssertEqual(visibleChildren.count, 2)
        XCTAssertTrue(visibleChildren[0].isDirectory)
        XCTAssertEqual(visibleChildren[0].name, "SubFolder")
        XCTAssertEqual(visibleChildren[1].name, "root_doc.pdf")

        let allWithHidden = WorkspaceNode.scanImmediateChildren(at: baseDir, showHiddenFiles: true)
        XCTAssertEqual(allWithHidden.count, 4)

        let collectedPDFs = WorkspaceNode.collectAllPDFPaths(in: baseDir, showHiddenFiles: false)
        XCTAssertEqual(collectedPDFs.count, 2)
    }

    // MARK: - 10. Command Palette Scoring, Prefix Routing & Cursor Placement Tests

    func testCommandPaletteScoringPrefixRoutingAndCursorPlacement() {
        let exact = CommandPaletteController.scoreQueryMatch(candidate: "Cryptanalysis", query: "cryptanalysis") ?? 0
        let prefix = CommandPaletteController.scoreQueryMatch(candidate: "Cryptanalysis_Overview", query: "crypt") ?? 0
        let substr = CommandPaletteController.scoreQueryMatch(candidate: "Advanced_Cryptanalysis", query: "crypt") ?? 0
        let fuzzy = CommandPaletteController.scoreQueryMatch(candidate: "Cryptanalysis", query: "cpns") ?? 0

        XCTAssertGreaterThan(exact, prefix)
        XCTAssertGreaterThan(prefix, substr)
        XCTAssertGreaterThan(substr, fuzzy)
        XCTAssertNil(CommandPaletteController.scoreQueryMatch(candidate: "Protocol", query: "xyz"))

        let palette = CommandPaletteController()
        palette.updateSearch(">zoom")
        XCTAssertFalse(palette.items.isEmpty)
        XCTAssertTrue(palette.items.contains { $0.title.contains("Zoom") })

        palette.updateSearch("p:15")
        XCTAssertEqual(palette.items.first?.action, .goToPage(15))

        palette.updateSearch("/cipher")
        XCTAssertEqual(palette.items.first?.action, .searchInPDF("cipher"))
    }

    // MARK: - 11. HoverCoordinator Single-Row Invariant Tests

    func testHoverCoordinatorEnforcesSingleHoveredRowAndClears() {
        let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let hover = HoverCoordinator()
        XCTAssertEqual(hover.currentRow, -1)

        hover.update(row: 2, in: table)
        XCTAssertEqual(hover.currentRow, 2)

        hover.update(row: 4, in: table)
        XCTAssertEqual(hover.currentRow, 4)

        hover.clear(in: table)
        XCTAssertEqual(hover.currentRow, -1)
    }

    // MARK: - 12. Apple Vision OCR Tests

    func testVisionOCRExtractsTextAndSupportsCancellation() throws {
        let tmpPDF = "/tmp/iridescence-ocr-test-\(UUID().uuidString).pdf"
        defer { try? FileManager.default.removeItem(atPath: tmpPDF) }
        VisualQAHarness.ensureRichTestPDF(at: tmpPDF, title: "Vision OCR Verification", forceSynthetic: true)

        guard let doc = PDFDocument(url: URL(fileURLWithPath: tmpPDF)),
              let page0 = doc.page(at: 0) else {
            XCTFail("Failed to load OCR test PDF")
            return
        }

        let res = try OCRService.recognizeText(on: page0, pageIndex: 0, recognitionLevel: .fast)
        XCTAssertEqual(res.pageIndex, 0)
        XCTAssertGreaterThan(res.wordCount, 3)

        let cancelledToken = OCRCancellationToken()
        cancelledToken.cancel()
        XCTAssertThrowsError(try OCRService.recognizeText(on: page0, pageIndex: 0, token: cancelledToken))
    }

    // MARK: - 13. UI Controllers Integration Tests (Outline, Search, Home, Inspector, AppDelegate)

    func testPDFOutlineAndSearchControllersWithDocument() throws {
        let tmpPDF = "/tmp/iridescence-controllers-test-\(UUID().uuidString).pdf"
        defer { try? FileManager.default.removeItem(atPath: tmpPDF) }
        VisualQAHarness.ensureRichTestPDF(at: tmpPDF, title: "Controller Integration", forceSynthetic: true)

        let pdfView = PDFView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        let doc = PDFDocument(url: URL(fileURLWithPath: tmpPDF))!
        if doc.outlineRoot == nil {
            VisualQAHarness.attachSyntheticOutline(to: doc)
        }
        pdfView.document = doc

        let outlineCtrl = PDFOutlineController(pdfView: pdfView)
        outlineCtrl.loadOutline(from: doc)
        XCTAssertFalse(outlineCtrl.isEmpty)
        XCTAssertEqual(outlineCtrl.rootItems.count, 3)
        XCTAssertEqual(outlineCtrl.flattenedEntries().count, 3)
        outlineCtrl.syncActivePage(1)

        let searchCtrl = PDFSearchController(pdfView: pdfView)
        searchCtrl.performSearch("cryptographic")
        XCTAssertFalse(searchCtrl.results.isEmpty)
        let column = try XCTUnwrap(searchCtrl.outlineView.tableColumns.first)
        var inset: CGFloat?
        for width: CGFloat in [210, 400, 250] {
            searchCtrl.containerView.setFrameSize(NSSize(width: width, height: 600))
            searchCtrl.containerView.layoutSubtreeIfNeeded()
            let margin = searchCtrl.scrollView.contentView.bounds.width - column.width
            XCTAssertGreaterThanOrEqual(margin, 0)
            XCTAssertLessThanOrEqual(margin, 40)
            if let inset { XCTAssertEqual(margin, inset, accuracy: 2) }
            inset = margin
        }
        searchCtrl.cancelAndReset()
        XCTAssertTrue(searchCtrl.results.isEmpty)
    }

    func testAppDelegateWindowSplitViewAndTabTransitions() throws {
        let tmpDir = "/tmp/iridescence-appdelegate-test-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: tmpDir) }
        let pdf1 = "\(tmpDir)/first.pdf"
        let pdf2 = "\(tmpDir)/second.pdf"
        VisualQAHarness.ensureRichTestPDF(at: pdf1, title: "First Document", forceSynthetic: true)
        VisualQAHarness.ensureRichTestPDF(at: pdf2, title: "Second Document", forceSynthetic: true)

        let app = AppDelegate()
        app.buildMainWindowAndViews()
        XCTAssertEqual(app.contentMode, .home)

        app.openFile(at: URL(fileURLWithPath: pdf1))
        XCTAssertEqual(app.contentMode, .standaloneDocument)
        XCTAssertEqual(app.tabManager.tabCount, 1)

        app.openFile(at: URL(fileURLWithPath: pdf2))
        XCTAssertEqual(app.tabManager.tabCount, 2)
        XCTAssertEqual(app.tabManager.activeIndex, 1)

        app.switchToTab(at: 0)
        XCTAssertEqual(app.tabManager.activeIndex, 0)

        for seg in 0...4 {
            app.switchSidebarToIndex(seg)
            XCTAssertEqual(app.inspectorModeIndex, seg)
        }

        app.closeTab(at: 0)
        XCTAssertEqual(app.tabManager.tabCount, 1)
        app.closeTab(at: 0)
        XCTAssertEqual(app.tabManager.tabCount, 0)
        XCTAssertEqual(app.contentMode, .home)
    }

    // MARK: - 14. iCloud Synchronization & 7-State Download Coordinator Tests

    func testICloudStatusMappingAndPlaceholderConversion() {
        let logicalURL = URL(fileURLWithPath: "/tmp/sample_paper.pdf")
        let placeholderURL = ICloudCoordinator.placeholderURL(for: logicalURL)
        XCTAssertEqual(placeholderURL.lastPathComponent, ".sample_paper.pdf.icloud")
        XCTAssertEqual(ICloudCoordinator.logicalURL(for: placeholderURL).path, logicalURL.path)
        XCTAssertEqual(ICloudCoordinator.canonicalLogicalKey(for: placeholderURL), ICloudCoordinator.canonicalLogicalKey(for: logicalURL))

        XCTAssertTrue(ICloudStatus.cloudOnly.isBadgeVisible)
        XCTAssertFalse(ICloudStatus.downloadedVerified.isBadgeVisible)
        XCTAssertFalse(ICloudStatus.local.isBadgeVisible)
        XCTAssertTrue(ICloudStatus.downloading.isBadgeVisible)
        XCTAssertTrue(ICloudStatus.failed.isBadgeVisible)
        XCTAssertTrue(ICloudStatus.downloadRequested.isInFlight)
        XCTAssertTrue(ICloudStatus.downloading.isInFlight)
        XCTAssertFalse(ICloudStatus.downloadedVerified.isInFlight)
        XCTAssertFalse(ICloudStatus.local.isInFlight)
    }

    func testWorkspaceShowsICloudBadgeOnlyWhenNeeded() throws {
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: "/tmp/pdf-cloud-badges-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = FileManager.default.createFile(atPath: root.appendingPathComponent(".cloud.pdf.icloud").path, contents: Data())
        let scanned = WorkspaceNode.scanImmediateChildren(at: root.path)
        let cloud = try XCTUnwrap(scanned.first)
        XCTAssertEqual(cloud.iCloudStatus, .cloudOnly)
        let controller = WorkspaceOutlineController()
        let cloudCell = try XCTUnwrap(controller.outlineView(controller.outlineView, viewFor: nil, item: cloud))
        XCTAssertTrue(cloudCell.subviews.contains { $0.toolTip?.contains("iCloud") == true })
        let downloaded = WorkspaceNode(name: "ready.pdf", path: root.appendingPathComponent("ready.pdf").path, isDirectory: false, iCloudStatus: .downloadedVerified)
        let downloadedCell = try XCTUnwrap(controller.outlineView(controller.outlineView, viewFor: nil, item: downloaded))
        XCTAssertFalse(downloadedCell.subviews.contains { $0.toolTip?.contains("iCloud") == true })
        XCTAssertEqual(downloadedCell.subviews.compactMap { $0 as? NSImageView }.count, 1)
    }

    final class MockICloudBackend: ICloudProviderBackend, @unchecked Sendable {
        var statusToReturn: ICloudStatus = .cloudOnly
        var downloadInvokedURLs: [URL] = []
        var shouldThrowOnDownload = false

        func inspectStatus(for url: URL) -> (status: ICloudStatus, progress: Double?, errorMessage: String?) {
            (statusToReturn, statusToReturn == .downloading ? 0.45 : nil, nil)
        }

        func startUbiquitousDownload(for url: URL) throws {
            if shouldThrowOnDownload {
                throw NSError(domain: "iCloudMock", code: -1, userInfo: [NSLocalizedDescriptionKey: "Network timeout"])
            }
            downloadInvokedURLs.append(url)
        }
    }

    func testICloudDownloadManagerDeduplicationAndAutoOpenFlow() {
        let tmpDir = "/tmp/iridescence-icloud-test-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: tmpDir) }
        try? FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
        let placeholderURL = URL(fileURLWithPath: "\(tmpDir)/.paper.pdf.icloud")
        let logicalURL = URL(fileURLWithPath: "\(tmpDir)/paper.pdf")
        FileManager.default.createFile(atPath: placeholderURL.path, contents: Data([0x00, 0x01]))

        let mock = MockICloudBackend()
        let mgr = ICloudDownloadManager.shared
        let originalBackend = mgr.backend
        mgr.backend = mock
        defer { mgr.backend = originalBackend }

        var stateChanges: [ICloudStatus] = []
        mgr.onStateChanged = { session in
            stateChanges.append(session.status)
        }

        var openedURL: URL?
        mgr.onAutoOpenReady = { url in
            openedURL = url
        }

        // 1. Initial request -> downloadRequested -> downloading
        let s1 = mgr.requestDownload(for: placeholderURL, autoOpenWhenReady: true)
        XCTAssertTrue(s1.status.isInFlight)
        XCTAssertEqual(mock.downloadInvokedURLs.count, 1)

        // 2. Concurrent request deduplication
        let s2 = mgr.requestDownload(for: logicalURL, autoOpenWhenReady: true)
        XCTAssertEqual(s2.canonicalKey, s1.canonicalKey)
        XCTAssertEqual(mock.downloadInvokedURLs.count, 1, "Concurrent request must be deduplicated")

        // 3. Simulate materialization of valid PDF
        VisualQAHarness.ensureRichTestPDF(at: logicalURL.path, title: "Materialized PDF", forceSynthetic: true)
        mgr.notifyFileSystemChanged(for: logicalURL)

        XCTAssertNotNil(openedURL)
        XCTAssertEqual(openedURL?.path, logicalURL.path)
        XCTAssertEqual(mgr.effectiveStatus(for: logicalURL), .downloadedVerified)
    }

    func testICloudStaleTargetProtection() {
        let tmpDir = "/tmp/iridescence-icloud-stale-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: tmpDir) }
        try? FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
        let placeholderURL = URL(fileURLWithPath: "\(tmpDir)/.stale.pdf.icloud")
        let logicalURL = URL(fileURLWithPath: "\(tmpDir)/stale.pdf")
        FileManager.default.createFile(atPath: placeholderURL.path, contents: Data([0x00]))

        let mock = MockICloudBackend()
        let mgr = ICloudDownloadManager.shared
        let originalBackend = mgr.backend
        mgr.backend = mock
        defer { mgr.backend = originalBackend }

        _ = mgr.requestDownload(for: placeholderURL, autoOpenWhenReady: true)

        // User navigates away to a different document
        mgr.userDidNavigateToDocument(at: URL(fileURLWithPath: "/tmp/other_document.pdf"))
        XCTAssertFalse(mgr.isTargetStillActive(for: placeholderURL))

        var autoOpened = false
        mgr.onAutoOpenReady = { _ in
            autoOpened = true
        }

        VisualQAHarness.ensureRichTestPDF(at: logicalURL.path, title: "Stale File", forceSynthetic: true)
        mgr.notifyFileSystemChanged(for: logicalURL)

        XCTAssertFalse(autoOpened, "Stale target should NOT auto-open when user navigated away")
    }

    // MARK: - 15. PDFPageThumbnailController Tests

    func testPDFPageThumbnailControllerActivePageHighlightAndCache() {
        let tmpPDF = "/tmp/iridescence-thumb-test-\(UUID().uuidString).pdf"
        defer { try? FileManager.default.removeItem(atPath: tmpPDF) }
        VisualQAHarness.ensureRichTestPDF(at: tmpPDF, title: "Thumbnails Verification", forceSynthetic: true)

        let pdfView = PDFView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        let doc = PDFDocument(url: URL(fileURLWithPath: tmpPDF))!
        pdfView.document = doc

        let controller = PDFPageThumbnailController(pdfView: pdfView)
        controller.reload(for: doc, documentPath: tmpPDF)

        XCTAssertEqual(controller.numberOfRows(in: controller.tableView), doc.pageCount)

        controller.updateActivePageIndex(1)
        controller.updateActivePageIndex(2)

        let cell = controller.tableView(controller.tableView, viewFor: nil, row: 2)
        XCTAssertNotNil(cell)
    }

    func testMetadataRemainsReadableAndUpdatesWithoutDecorativeColor() {
        let badge = MetadataBadge(text: "12 pages")
        XCTAssertEqual(badge.label.textColor, .secondaryLabelColor)
        badge.style = .error
        XCTAssertEqual(badge.label.textColor, .systemRed)
        badge.stringValue = ""
        XCTAssertTrue(badge.isHidden)
        badge.stringValue = "Ready"
        XCTAssertFalse(badge.isHidden)
        XCTAssertEqual(badge.stringValue, "Ready")
    }
}
