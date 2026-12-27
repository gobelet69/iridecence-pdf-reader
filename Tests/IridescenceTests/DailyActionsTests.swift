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
        XCTAssertNil(manager.session(for: placeholder))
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
        XCTAssertTrue(sidebar.outlineView(view, writeItems: view.selectedRowIndexes.compactMap { view.item(atRow: $0) }, to: board))
        XCTAssertEqual(board.pasteboardItems?.count, 2)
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
