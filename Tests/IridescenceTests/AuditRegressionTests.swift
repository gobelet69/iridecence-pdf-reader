import AppKit
import Foundation
import PDFKit
import XCTest
@testable import IridescenceCore
#if canImport(IridescenceNativeCore)
import IridescenceNativeCore
#endif

@MainActor
final class AuditRegressionTests: XCTestCase {

    func testDeepDirectoryScanSurvives20LevelsOnBackgroundTask() async throws {
        let rootDir = FileManager.default.temporaryDirectory.appendingPathComponent("DeepScan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        var cursor = rootDir
        for depth in 1...20 {
            cursor = cursor.appendingPathComponent("lvl\(depth)")
        }
        try FileManager.default.createDirectory(at: cursor, withIntermediateDirectories: true)

        let deepPDF = cursor.appendingPathComponent("DeepDoc.pdf")
        VisualQAHarness.ensureRichTestPDF(at: deepPDF.path, title: "Depth Twenty", forceSynthetic: true)

        let entries = await Task.detached(priority: .utility) {
            WorkspaceNode.collectAllPDFEntries(in: rootDir.path)
        }.value

        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.path, deepPDF.path)
    }

    #if canImport(IridescenceNativeCore)
    func testNativeAddDocRejectsNullPagePointerWithNonZeroLength() throws {
        let idx = try XCTUnwrap(ir_index_create())
        defer { ir_index_destroy(idx) }

        let pathBytes = Array("/tmp/invalid.pdf".utf8)
        let lens: [UInt32] = [16]
        let ptrs: [UnsafePointer<UInt8>?] = [nil]

        let rc: Int32 = pathBytes.withUnsafeBufferPointer { pBuf in
            let cPath = UnsafePointer<CChar>(OpaquePointer(pBuf.baseAddress))
            return ptrs.withUnsafeBufferPointer { ptrArr in
                lens.withUnsafeBufferPointer { lenArr in
                    ir_index_add_doc(idx, cPath, UInt32(pBuf.count), 100, 200, ptrArr.baseAddress, lenArr.baseAddress, 1)
                }
            }
        }

        XCTAssertEqual(rc, -1)
        XCTAssertEqual(ir_index_doc_count(idx), 0)
    }
    #endif

    func testOCRConcurrentScratchBufferSafety() async throws {
        let rootDir = FileManager.default.temporaryDirectory.appendingPathComponent("OCRConcurrent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer {
            OCRService.releaseScratchBuffer()
            try? FileManager.default.removeItem(at: rootDir)
        }

        let pdfA = rootDir.appendingPathComponent("OCR_A.pdf")
        let pdfB = rootDir.appendingPathComponent("OCR_B.pdf")
        VisualQAHarness.ensureRichTestPDF(at: pdfA.path, title: "Alpha Concurrent OCR", forceSynthetic: true)
        VisualQAHarness.ensureRichTestPDF(at: pdfB.path, title: "Beta Concurrent OCR", forceSynthetic: true)

        let texts = try await withThrowingTaskGroup(of: String.self) { group in
            for path in [pdfA.path, pdfB.path] {
                group.addTask {
                    guard let doc = PDFDocument(url: URL(fileURLWithPath: path)),
                          let page = doc.page(at: 0) else {
                        throw XCTSkip("Unable to load synthetic PDF")
                    }
                    let result = try OCRService.recognizeText(on: page, pageIndex: 0, recognitionLevel: .fast)
                    return result.text
                }
            }
            var collected: [String] = []
            for try await txt in group {
                collected.append(txt)
            }
            return collected
        }

        XCTAssertEqual(texts.count, 2)
        XCTAssertTrue(texts.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }

    func testUTF8SafeTruncationPreservesValidUTF8() {
        let samples = [
            "café au lait",
            "日本語テキストPDF",
            "a🎉b🚀c",
            "ééé🎉日本語"
        ]
        for sample in samples {
            let bytes = Array(sample.utf8)
            for cut in 0...bytes.count {
                let safeLen = WorkspaceIndex.utf8SafePrefixLength(sample.utf8, maxBytes: cut)
                XCTAssertLessThanOrEqual(safeLen, cut)
                let slice = Data(bytes.prefix(safeLen))
                XCTAssertNotNil(String(data: slice, encoding: .utf8), "Invalid UTF-8 for '\(sample)' at cut \(cut) -> \(safeLen)")
            }
        }
    }

    func testSettingsManagerDefaultsAndRestoreStayInSync() {
        let suite = "com.iridecence.tests.auditdefaults.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let mgr = SettingsManager(defaults: defaults)
        let expected = SettingsManager.defaultPreferenceValues()

        // Mutate values away from defaults first
        mgr.restoreSession = false
        mgr.rememberRecents = false
        mgr.defaultDisplayMode = 2
        mgr.showHiddenFiles = true
        mgr.deepWorkspaceSearch = false
        mgr.indexingEngineMode = 2
        mgr.indexingPerformanceMode = 3
        mgr.indexMaxFileSizeMB = 250
        mgr.appearanceMode = 2
        mgr.autoCopyOcr = false
        mgr.receivePrereleaseUpdates = true

        mgr.restoreAllDefaults()

        for (key, value) in expected {
            if let boolVal = value as? Bool {
                XCTAssertEqual(defaults.bool(forKey: key), boolVal, "Mismatch for Bool key \(key)")
            } else if let intVal = value as? Int {
                XCTAssertEqual(defaults.integer(forKey: key), intVal, "Mismatch for Int key \(key)")
            }
        }
    }

    func testBookmarksInspectorSingleReloadAndEvictedTabClose() throws {
        let rootDir = FileManager.default.temporaryDirectory.appendingPathComponent("InspectorEvict-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let pdfURL = rootDir.appendingPathComponent("Notes.pdf")
        VisualQAHarness.ensureRichTestPDF(at: pdfURL.path, title: "Inspector Check", forceSynthetic: true)
        let doc = try XCTUnwrap(PDFDocument(url: pdfURL))

        let pdfView = PDFView()
        pdfView.document = doc
        let inspector = BookmarksInspectorController(pdfView: pdfView)
        inspector.reload(forPath: pdfURL.path, filterMode: 0)
        XCTAssertEqual(inspector.filterMode, 0)
        inspector.reload(forPath: pdfURL.path, filterMode: 1)
        XCTAssertEqual(inspector.filterMode, 1)

        let manager = TabManager()
        let idx = manager.addTab(path: pdfURL.path, title: "Notes", document: doc, mode: .standaloneDocument)
        let session = try XCTUnwrap(manager.tabs[idx])
        XCTAssertTrue(session.hasLoadedDocument)
        XCTAssertTrue(session.evictDocumentIfClean())
        XCTAssertFalse(session.hasLoadedDocument)
        XCTAssertNil(session.loadedDocument)

        let removed = manager.removeTab(at: idx, recordClosed: false)
        XCTAssertTrue(removed === session)
        XCTAssertNil(session.loadedDocument)
    }
}
