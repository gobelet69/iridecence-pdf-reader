import AppKit
import PDFKit
import XCTest
@testable import IridescenceCore

@MainActor
final class PDFOriginalSaveTests: XCTestCase {
    func testAnnotationAndDeletionAutomaticallyReplaceOriginal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-autosave-\(UUID())")
        let path = directory.appendingPathComponent("Original.pdf").path
        defer { try? FileManager.default.removeItem(at: directory) }
        VisualQAHarness.ensureRichTestPDF(at: path, title: "PDF Autosave")
        let original = try Data(contentsOf: URL(fileURLWithPath: path))
        _ = NSApplication.shared
        let app = AppDelegate()
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        app.openFile(at: URL(fileURLWithPath: path))
        defer { app.window.close() }
        let doc = try XCTUnwrap(app.pdfView.document)
        let page = try XCTUnwrap(doc.page(at: 0))
        let selection = try XCTUnwrap(page.selection(for: NSRect(x: 52, y: 545, width: 470, height: 160)))
        app.pdfView.setCurrentSelection(selection, animate: false)
        app.highlightSelection(nil)
        XCTAssertEqual(app.window.title, "Original")
        let saved = await waitForAnnotationCount(1, at: path, app: app)
        XCTAssertTrue(saved)
        XCTAssertFalse(app.isDocumentEdited)
        XCTAssertNotEqual(try Data(contentsOf: URL(fileURLWithPath: path)), original)

        app.switchSidebarToIndex(4)
        let inspector = app.bookmarksInspectorController!
        let outline = inspector.outlineView
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let menu = try XCTUnwrap(outline.menu)
        inspector.menuNeedsUpdate(menu)
        let removeItem = try XCTUnwrap(menu.item(withTitle: "Remove Annotation"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(removeItem.action), to: removeItem.target, from: removeItem))
        let removed = await waitForAnnotationCount(0, at: path, app: app)
        XCTAssertTrue(removed)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["Original.pdf"])
    }

    func testAutomaticSaveLeavesAnExternalReplacementIntact() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-autosave-conflict-\(UUID())")
        let target = directory.appendingPathComponent("Original.pdf")
        let edited = directory.appendingPathComponent("Unsaved.pdf")
        let replacement = directory.appendingPathComponent("External.pdf")
        defer { try? FileManager.default.removeItem(at: directory) }
        VisualQAHarness.ensureRichTestPDF(at: target.path, title: "Original version")
        VisualQAHarness.ensureRichTestPDF(at: edited.path, title: "Pending annotations")
        VisualQAHarness.ensureRichTestPDF(at: replacement.path, title: "External version")
        let revision = try XCTUnwrap(PDFFileRevision.read(at: target))
        _ = try FileManager.default.replaceItemAt(target, withItemAt: replacement)
        let externalData = try Data(contentsOf: target)
        let editedData = try Data(contentsOf: edited)

        XCTAssertThrowsError(try AnnotationsManager.saveOriginalPDF(editedData, at: target.path, matching: revision))
        XCTAssertEqual(try Data(contentsOf: target), externalData)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .contains(where: { $0.hasPrefix(".iridescence-") }))
    }

    func testInvalidSnapshotKeepsOriginalAndRemovesTemporaryFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-invalid-snapshot-\(UUID())")
        let target = directory.appendingPathComponent("Original.pdf")
        defer { try? FileManager.default.removeItem(at: directory) }
        VisualQAHarness.ensureRichTestPDF(at: target.path, forceSynthetic: true)
        let original = try Data(contentsOf: target)
        let revision = try XCTUnwrap(PDFFileRevision.read(at: target))

        let invalid = Data(repeating: 0x41, count: 128)
        XCTAssertThrowsError(try AnnotationsManager.saveOriginalPDF(invalid, at: target.path, matching: revision))
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["Original.pdf"])
    }

    func testReadOnlySaveDirectoryKeepsOriginal() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("pdf-read-only-\(UUID())")
        let target = directory.appendingPathComponent("Original.pdf")
        defer {
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? manager.removeItem(at: directory)
        }
        VisualQAHarness.ensureRichTestPDF(at: target.path, forceSynthetic: true)
        let original = try Data(contentsOf: target)
        let revision = try XCTUnwrap(PDFFileRevision.read(at: target))
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        try XCTSkipIf(manager.isWritableFile(atPath: directory.path), "Test process bypasses directory permissions")

        XCTAssertThrowsError(try AnnotationsManager.saveOriginalPDF(original, at: target.path, matching: revision))
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: directory.path), ["Original.pdf"])
    }

    func testSaveAsCannotReachProtectedDirectoryThroughAnAlias() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-protected-alias-\(UUID())")
        let protectedFolder = root.appendingPathComponent("Documents/MASTER")
        let alias = root.appendingPathComponent("Workspace")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: protectedFolder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: protectedFolder)

        XCTAssertThrowsError(try AnnotationsManager.saveDocumentSafely(PDFDocument(), to: alias.appendingPathComponent("Copy.pdf").path)) {
            XCTAssertEqual($0 as? AnnotationSaveError, .masterDirectoryProtected)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: protectedFolder.path), [])
    }

    private func waitForAnnotationCount(_ count: Int, at path: String, app: AppDelegate) async -> Bool {
        for _ in 0..<80 {
            if !app.isDocumentEdited, let doc = PDFDocument(url: URL(fileURLWithPath: path)),
               AnnotationsManager.getDocumentAnnotations(in: doc).count == count {
                return true
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
}
