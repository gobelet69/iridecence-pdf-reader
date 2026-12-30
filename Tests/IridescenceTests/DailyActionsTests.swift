import AppKit
import PDFKit
import XCTest
@testable import IridescenceCore

@MainActor
final class DailyActionsTests: XCTestCase {
    private func fixtures() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func makePDF(_ url: URL) {
        VisualQAHarness.ensureRichTestPDF(at: url.path, title: "Reader fixture", forceSynthetic: true)
    }

    func testReusedOverflowTabTargetsCurrentFileWithoutReloading() throws {
        let root = try fixtures()
        let manager = TabManager()
        for i in 0..<4 {
            let file = root.appendingPathComponent("File-\(i).pdf")
            makePDF(file)
            _ = manager.addTab(path: file.path, title: "Same title", document: nil, mode: .standaloneDocument)
        }
        let bar = TabBarView(frame: NSRect(x: 0, y: 0, width: 300, height: 34))
        bar.rebuild(from: manager)
        let pill = try XCTUnwrap(bar.pillViewsForTesting.last)
        func fileFromMenu() throws -> ReaderFile {
            let item = try XCTUnwrap(bar.contextMenu(forPill: pill)?.item(withTitle: "Copy File Name"))
            return try XCTUnwrap((item.representedObject as? [ReaderFile])?.first)
        }
        XCTAssertEqual(try fileFromMenu().name, "File-3.pdf")
        manager.activeIndex = 2
        bar.rebuild(from: manager)
        XCTAssertTrue(bar.pillViewsForTesting.last === pill)
        XCTAssertEqual(try fileFromMenu().name, "File-2.pdf")
        XCTAssertFalse(manager.tabs[2].hasLoadedDocument)
        _ = manager.removeTab(at: 2)
        XCTAssertNil(bar.contextMenu(forPill: pill))
    }

    func testNativeFilesAndDuplicatesAreAtomic() throws {
        let folder = try fixtures()
        let first = folder.appendingPathComponent("Été 2.v1.PDF")
        let second = folder.appendingPathComponent("Nested/Été 2.v1.PDF")
        makePDF(first)
        makePDF(second)
        let bytes = try Data(contentsOf: first)
        let files = [ReaderFile(first.path), ReaderFile(second.path)]
        XCTAssertEqual(files.map(\.name), ["Été 2.v1.PDF", "Été 2.v1.PDF"])
        XCTAssertEqual(files[0].stem, "Été 2.v1")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(FileActions.shared.transfer(files, to: board, notify: false))
        let items = try XCTUnwrap(board.pasteboardItems)
        XCTAssertEqual(items.count, 2)
        XCTAssertTrue(items.allSatisfy { $0.types.contains(.fileURL) })
        let urls = try XCTUnwrap(board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])
        XCTAssertEqual(urls.map(\.path), [first.path, second.path])
        XCTAssertEqual(try Data(contentsOf: first), bytes)
        let count = board.changeCount
        try FileManager.default.removeItem(at: second)
        XCTAssertFalse(FileActions.shared.transfer(files, to: board, notify: false))
        XCTAssertEqual(board.changeCount, count)
        try bytes.write(to: first, options: .atomic)
        XCTAssertFalse(FileActions.shared.transfer([files[0]], to: board, notify: false))
    }

    func testRejectsFolderLeafLinksMalformedAndPlaceholder() throws {
        let root = try fixtures()
        let file = root.appendingPathComponent("Real.pdf")
        makePDF(file)
        let link = root.appendingPathComponent("Link.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let placeholder = root.appendingPathComponent(".Cours 1.pdf.icloud")
        let bad = root.appendingPathComponent("Bad.pdf")
        try Data().write(to: placeholder)
        try Data("invalid".utf8).write(to: bad)
        XCTAssertEqual(ReaderFile(placeholder.path).name, "Cours 1.pdf")
        for url in [link, placeholder, bad, root] {
            XCTAssertFalse(ReaderFile(url.path).available(using: SystemICloudProviderBackend()))
        }
        let manager = ICloudDownloadManager()
        manager.backend = IridescenceTests.MockICloudBackend()
        manager.requestDownload(for: placeholder)
        manager.requestDownload(for: placeholder, autoOpenWhenReady: false)
        XCTAssertNil(manager.pendingAutoOpenKey)
        manager.cancelDownloadMonitoring(for: placeholder)
        XCTAssertNil(manager.sessions[ICloudCoordinator.canonicalLogicalKey(for: placeholder)])
    }

    func testWorkspaceClickSelection() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let root = try fixtures().appendingPathComponent("Exemples")
        for filename in ["1 Énoncé.pdf", "2 Correctif.pdf", "3 Annexes.pdf", "4 Exercices.pdf"] {
            makePDF(root.appendingPathComponent(filename))
        }
        let sidebar = WorkspaceOutlineController()
        let view = sidebar.outlineView
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = sidebar.containerView
        defer { window.close() }
        sidebar.loadWorkspace(rootURL: root)
        sidebar.containerView.layoutSubtreeIfNeeded()
        var opens: [String] = []
        sidebar.onSelectPDF = { [weak sidebar] url in
            opens.append(url.lastPathComponent)
            sidebar?.markActiveDocument(atPath: url.path)
            sidebar?.revealFile(atPath: url.path)
        }
        func click(_ row: Int, _ modifiers: NSEvent.ModifierFlags = []) throws {
            let frame = view.rect(ofRow: row)
            let point = view.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            // WindowServer does not route mouse events to hidden windows.
            let target = try XCTUnwrap(window.contentView?.hitTest(point))
            XCTAssertTrue(target === view)
            target.mouseDown(with: try event(.leftMouseDown))
            target.mouseUp(with: try event(.leftMouseUp))
        }
        func icon(_ row: Int) throws -> NSImage {
            let cell = try XCTUnwrap(view.view(atColumn: 0, row: row, makeIfNecessary: true))
            return try XCTUnwrap(cell.subviews.compactMap { $0 as? NSImageView }.first?.image)
        }
        let header = try XCTUnwrap(sidebar.headerLabel.superview as? NSButton)
        let unselected = try icon(0)
        try click(0)
        XCTAssertEqual(opens, ["1 Énoncé.pdf"])
        XCTAssertTrue(try icon(0) === unselected)
        XCTAssertFalse(sidebar.workspaceList.choosingFiles)
        func render(_ theme: String, state: String) throws -> NSBitmapImageRep {
            window.appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua)
            VisualQAHarness.pumpRunLoop(0.08)
            let panel = sidebar.containerView
            let pixels = try XCTUnwrap(panel.bitmapImageRepForCachingDisplay(in: panel.bounds))
            panel.cacheDisplay(in: panel.bounds, to: pixels)
            if let directory = ProcessInfo.processInfo.environment["READER_SELECTION_QA"] {
                try XCTUnwrap(pixels.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(state)-\(theme).png"))
            }
            return pixels
        }
        // Sample the empty area to the right of each filename, away from borders.
        func fill(_ row: Int, in pixels: NSBitmapImageRep) throws -> NSColor {
            let panel = sidebar.containerView
            let frame = view.rect(ofRow: row)
            let point = panel.convert(NSPoint(x: frame.maxX - 28, y: frame.midY), from: view)
            let y = panel.isFlipped ? point.y : panel.bounds.height - point.y
            return try XCTUnwrap(pixels.colorAt(x: Int(point.x * CGFloat(pixels.pixelsWide) / panel.bounds.width),
                                                 y: Int(y * CGFloat(pixels.pixelsHigh) / panel.bounds.height))?
                .usingColorSpace(.sRGB))
        }
        var readingFill: [String: NSColor] = [:]
        for theme in ["light", "dark"] {
            readingFill[theme] = try fill(0, in: render(theme, state: "reading"))
            XCTAssertTrue(try icon(0) === unselected)
        }
        let pdfIcon = try icon(2)
        try click(2, .command)
        XCTAssertEqual(view.selectedRowIndexes, [2])
        XCTAssertTrue(try icon(2) === pdfIcon)
        for theme in ["light", "dark"] {
            let pixels = try render(theme, state: "single")
            XCTAssertEqual(try fill(0, in: pixels), try fill(1, in: pixels))
            XCTAssertEqual(try fill(2, in: pixels), readingFill[theme])
        }
        try click(0, .command)
        XCTAssertEqual(view.selectedRowIndexes, [0, 2])
        sidebar.revealFile(atPath: root.appendingPathComponent("1 Énoncé.pdf").path)
        XCTAssertEqual(view.selectedRowIndexes, [0, 2])
        try click(2, .command)
        XCTAssertEqual(view.selectedRowIndexes, [0])
        XCTAssertEqual(opens.count, 1)
        try click(0)
        let before = opens.count
        try click(3, .shift)
        XCTAssertEqual(view.selectedRowIndexes, [0, 1, 2, 3])
        try click(1, .command)
        XCTAssertEqual(view.selectedRowIndexes, [0, 2, 3])
        sidebar.reloadCurrentWorkspace()
        XCTAssertEqual(view.selectedRowIndexes, [0, 2, 3])
        XCTAssertEqual(opens.count, before)
        XCTAssertEqual(header.accessibilityValue() as? String, "Exemples, 3 selected")
        for theme in ["light", "dark"] {
            let pixels = try render(theme, state: "selection")
            let reading = try XCTUnwrap(readingFill[theme])
            let plain = try fill(1, in: pixels)
            let document = try XCTUnwrap(icon(1).tiffRepresentation)
            for row in [0, 2, 3] {
                XCTAssertEqual(try icon(row).tiffRepresentation, document)
                let marked = try fill(row, in: pixels)
                XCTAssertEqual(marked, reading, "Row \(row) should use the reading highlight in \(theme) mode")
                XCTAssertGreaterThan(max(abs(plain.redComponent - marked.redComponent),
                                         abs(plain.greenComponent - marked.greenComponent),
                                         abs(plain.blueComponent - marked.blueComponent)), 0.04)
            }
        }
        try click(2, .shift)
        XCTAssertEqual(view.selectedRowIndexes, [0, 1, 2])
        try click(1)
        XCTAssertEqual(header.accessibilityValue() as? String, "Exemples")
        XCTAssertEqual(view.selectedRowIndexes, [1])
        XCTAssertEqual(opens.last, "2 Correctif.pdf")
        let currentIcon = try icon(1)
        try click(1, .command)
        XCTAssertTrue(try icon(1) === currentIcon)
        XCTAssertTrue(sidebar.workspaceList.choosingFiles)
        try click(1, .command)
        XCTAssertTrue(view.selectedRowIndexes.isEmpty)
        sidebar.revealFile(atPath: root.appendingPathComponent("3 Annexes.pdf").path)
        XCTAssertFalse(sidebar.workspaceList.choosingFiles)
    }

    func testSidebarMultipleSelectionAndDragBoard() throws {
        let root = try fixtures()
        for filename in ["1.pdf", "2.pdf", "10.pdf"] { makePDF(root.appendingPathComponent(filename)) }
        let sidebar = WorkspaceOutlineController()
        var opens = 0
        sidebar.onSelectPDF = { _ in opens += 1 }
        sidebar.loadWorkspace(rootURL: root)
        let view = sidebar.outlineView
        XCTAssertTrue(view.allowsMultipleSelection)
        view.selectRowIndexes([0, 2], byExtendingSelection: false)
        sidebar.reloadCurrentWorkspace()
        XCTAssertEqual(view.selectedRowIndexes, [0, 2])
        let menu = NSMenu()
        sidebar.menuNeedsUpdate(menu)
        XCTAssertNotNil(menu.item(withTitle: "Copy File Names"))
        XCTAssertNil(menu.item(withTitle: "Open PDF"))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 250, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = sidebar.containerView
        defer { window.close() }
        sidebar.containerView.layoutSubtreeIfNeeded()
        func event(_ type: NSEvent.EventType, _ row: Int, dx: CGFloat = 0) throws -> NSEvent {
            let frame = view.rect(ofRow: row)
            let point = view.convert(NSPoint(x: frame.midX + dx, y: frame.midY), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let batch = try XCTUnwrap(view.menu(for: event(.rightMouseDown, 2)))
        XCTAssertNotNil(batch.item(withTitle: "Copy Files"))
        let single = try XCTUnwrap(view.menu(for: event(.rightMouseDown, 1)))
        XCTAssertNotNil(single.item(withTitle: "Copy File"))
        XCTAssertNil(single.item(withTitle: "Copy Files"))
        XCTAssertEqual(view.selectedRowIndexes, [0, 2])
        var drags = 0
        sidebar.workspaceList.startDrag = { _, items, _, _ in
            drags += 1
            XCTAssertTrue(items.allSatisfy { !$0.draggingFrame.isEmpty })
            board.clearContents()
            XCTAssertTrue(board.writeObjects(items.compactMap { $0.item as? NSURL }))
        }
        for (row, expected) in [(2, ["1.pdf", "10.pdf"]), (1, ["2.pdf"])] {
            let down = try event(.leftMouseDown, row)
            let target = try XCTUnwrap(window.contentView?.hitTest(down.locationInWindow))
            XCTAssertTrue(target === view)
            target.mouseDown(with: down)
            target.mouseDragged(with: try event(.leftMouseDragged, row, dx: 2))
            XCTAssertEqual(drags, row == 2 ? 0 : 1)
            target.mouseDragged(with: try event(.leftMouseDragged, row, dx: 30))
            target.mouseUp(with: try event(.leftMouseUp, row, dx: 30))
            let urls = try XCTUnwrap(board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])
            XCTAssertEqual(urls.map(\.lastPathComponent), expected)
            XCTAssertEqual(view.selectedRowIndexes, [0, 2])
        }
        XCTAssertEqual(drags, 2)
        XCTAssertEqual(opens, 0)
    }

    func testNavigationUsesNaturalOrderAndFolderBoundaries() async throws {
        let root = try fixtures()
        for name in ["1.pdf", "10.pdf", "2.pdf", "Nested/3.pdf"] { makePDF(root.appendingPathComponent(name)) }
        for (name, offset, expected) in [("1.pdf", -1, nil), ("1.pdf", 1, "2.pdf"), ("10.pdf", -1, "2.pdf"),
                                         ("10.pdf", 1, nil), ("Nested/3.pdf", -1, nil)] as [(String, Int, String?)] {
            let neighbor = await WorkspaceNode.neighbor(of: root.appendingPathComponent(name).path, offset: offset, showHidden: false)
            XCTAssertEqual(neighbor?.lastPathComponent, expected)
        }
    }

    func testRenameAndFullPrivateMarkdown() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = BookmarksManager(defaults: defaults)
        let file = try fixtures().appendingPathComponent("Notes.pdf")
        makePDF(file)
        let original = BookmarkEntry(pdfPath: file.path, pageIndex: 2, label: "Before")
        manager.saveAllBookmarks([original])
        for bad in [" ", "a\nb", "a\tb", String(repeating: "x", count: 257)] {
            XCTAssertFalse(manager.rename(original, to: bad))
        }
        XCTAssertTrue(manager.rename(original, to: " Après "))
        XCTAssertFalse(manager.rename(original, to: "Late"))
        let destination = file.deletingLastPathComponent().appendingPathComponent("Copy.pdf")
        manager.migrateBookmarks(from: file.path, to: destination.path)
        let saved = BookmarksManager(defaults: defaults).getBookmarks(forDocument: destination.path)
        XCTAssertEqual(saved.first?.label, "Après")
        XCTAssertEqual(saved.first?.pageIndex, 2)
        let document = try XCTUnwrap(PDFDocument(url: file))
        let note = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 40, height: 40), forType: .text, withProperties: nil)
        let body = String(repeating: "Line\n\n", count: 40) + "End"
        note.contents = body
        document.page(at: 0)?.addAnnotation(note)
        let md = manager.exportNotesAndAnnotationsMarkdown(pdfPath: file.path, title: file.lastPathComponent,
            annotations: AnnotationsManager.getDocumentAnnotations(in: document, fullText: true), includePath: false)
        XCTAssertTrue(md.contains(body))
        XCTAssertTrue(md.contains("Page 3") && md.contains("Après"))
        XCTAssertFalse(md.contains(file.deletingLastPathComponent().path))
    }

    func testTabSnapshotRejectsChangedDiskFileAndUnsavedEdits() throws {
        let root = try fixtures()
        let file = root.appendingPathComponent("Weekly.pdf")
        makePDF(file)
        let doc = try XCTUnwrap(PDFDocument(url: file))
        let tab = TabSession(path: file.path, title: "Not the name", document: doc)
        let provider = SystemICloudProviderBackend()
        XCTAssertTrue(ReaderFile(tab: tab).available(using: provider))
        tab.isEdited = true
        XCTAssertFalse(ReaderFile(tab: tab).available(using: provider))
        tab.isEdited = false
        let data = try Data(contentsOf: file)
        try data.write(to: file, options: .atomic)
        XCTAssertEqual(ReaderFile(tab: tab).name, "Weekly.pdf")
        XCTAssertFalse(ReaderFile(tab: tab).available(using: provider))
    }

    func testNavigationIncludesUnmaterializedSibling() async throws {
        let root = try fixtures()
        let file = root.appendingPathComponent("A.pdf")
        makePDF(file)
        let placeholder = root.appendingPathComponent(".B.pdf.icloud")
        try Data().write(to: placeholder)
        let target = await WorkspaceNode.neighbor(of: file.path, offset: 1, showHidden: false)
        XCTAssertEqual(target?.path, placeholder.path)
        XCTAssertFalse(ReaderFile(placeholder.path).available(using: SystemICloudProviderBackend()))
    }

    func testIndexExcludesCloudPlaceholderUntilMaterialized() throws {
        let root = try fixtures()
        let folder = root.appendingPathComponent("Cloud")
        let placeholder = folder.appendingPathComponent(".Lesson.pdf.icloud")
        let file = folder.appendingPathComponent("Lesson.pdf")
        // A parseable placeholder makes an accidental PDFKit open observable.
        makePDF(placeholder)
        let index = WorkspaceIndex()
        let cache = root.appendingPathComponent("index.bin")
        index.indexWorkspaceDirectory(folder.path, generation: index.beginWorkspace(), legacyCache: cache)
        XCTAssertTrue(index.allDocuments().isEmpty)
        try FileManager.default.moveItem(at: placeholder, to: file)
        index.indexWorkspaceDirectory(folder.path, generation: index.beginWorkspace(), legacyCache: cache)
        XCTAssertEqual(index.allDocuments().count, 1)
    }

    func testMultiPageReferenceKeepsExactText() throws {
        let file = try fixtures().appendingPathComponent("Les notes.pdf")
        makePDF(file)
        let doc = try XCTUnwrap(PDFDocument(url: file))
        let selection = try XCTUnwrap(doc.selectionForEntireDocument)
        let text = try XCTUnwrap(selection.string)
        let result = try XCTUnwrap(PDFCopy.reference(selection, in: doc, path: file.path))
        XCTAssertEqual(result, text + "\n\n— Les notes.pdf, pp. 1–3")
    }

    func testRotatedCropAndScannedRegion() throws {
        let file = try fixtures().appendingPathComponent("Image.pdf")
        let image = NSImage(size: NSSize(width: 300, height: 200), flipped: false) { rect in
            NSColor.blue.setFill()
            rect.fill()
            NSColor.red.setFill()
            NSRect(x: 60, y: 60, width: 80, height: 40).fill()
            return true
        }
        let original = PDFDocument()
        original.insert(try XCTUnwrap(PDFPage(image: image)), at: 0)
        XCTAssertTrue(original.write(to: file))
        let doc = try XCTUnwrap(PDFDocument(url: file))
        let page = try XCTUnwrap(doc.page(at: 0))
        page.setBounds(CGRect(x: 20, y: 20, width: 220, height: 150), for: .cropBox)
        XCTAssertNil(PDFCopy.png(page: page, region: .zero))
        XCTAssertNil(PDFCopy.png(page: page, region: CGRect(x: 0, y: 0, width: 15, height: 15)))
        for angle in [0, 90, 180, 270] {
            page.rotation = angle
            let data = try XCTUnwrap(PDFCopy.png(page: page, region: NSRect(x: 60, y: 60, width: 80, height: 40)))
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
            XCTAssertEqual(bitmap.pixelsWide, angle % 180 == 0 ? 240 : 120)
            XCTAssertEqual(bitmap.pixelsHigh, angle % 180 == 0 ? 120 : 240)
            for x in [6, bitmap.pixelsWide - 6] {
                let color = try XCTUnwrap(bitmap.colorAt(x: x, y: 10)?.usingColorSpace(.deviceRGB))
                XCTAssertGreaterThan(color.redComponent, 0.9)
                XCTAssertLessThan(color.blueComponent, 0.1)
            }
        }
    }

    func testMenuKeyEquivalentsAreDistinct() throws {
        let app = NSApplication.shared
        let previous = app.mainMenu
        defer { app.mainMenu = previous }
        let reader = AppDelegate()
        reader.buildMainMenu()
        let menus = try XCTUnwrap(app.mainMenu).items.compactMap(\.submenu)
        var keys = Set<String>()
        for item in menus.flatMap(\.items) where !item.keyEquivalent.isEmpty {
            XCTAssertTrue(keys.insert("\(item.keyEquivalentModifierMask.rawValue)-\(item.keyEquivalent.lowercased())").inserted, item.title)
        }
        for digit in 1...9 {
            XCTAssertFalse(keys.contains("\(NSEvent.ModifierFlags.command.rawValue)-\(digit)"), "Reserved tab key")
        }
        for title in ["Next PDF in Folder", "Previous PDF in Folder"] {
            let item = try XCTUnwrap(menus.compactMap { $0.item(withTitle: title) }.first)
            XCTAssertEqual(item.keyEquivalentModifierMask, [.option, .command])
            XCTAssertFalse(reader.validateMenuItem(item))
        }
    }
}
