import AppKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import IridescenceCore
#if canImport(IridescenceNativeCore)
import IridescenceNativeCore
#endif

@MainActor
final class Phase2HardeningTests: XCTestCase {

    private func makePDF(at url: URL, pageCount: Int = 4, textPrefix: String = "Phase2IntegrityText") throws {
        var doc = PDFDocument()
        for p in 0..<pageCount {
            let img = NSImage(size: NSSize(width: 612, height: 792), flipped: false) { rect in
                NSColor.white.setFill()
                rect.fill()
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 18),
                    .foregroundColor: NSColor.black
                ]
                ("\(textPrefix) Page \(p + 1)" as NSString).draw(at: NSPoint(x: 48, y: 700), withAttributes: attrs)
                return true
            }
            if let page = PDFPage(image: img) {
                doc.insert(page, at: p)
            }
        }
        // Build vector text PDF using CoreGraphics so PDFSelection works deterministically!
        doc = PDFDocument()
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "Phase2Tests", code: 1)
        }
        for p in 0..<pageCount {
            ctx.beginPDFPage(nil)
            let str = "\(textPrefix) PageNumber_\(p + 1) Cryptanalyse Differential Verification"
            let attrStr = NSAttributedString(string: str, attributes: [
                .font: NSFont.systemFont(ofSize: 16),
                .foregroundColor: NSColor.black
            ]) as CFAttributedString
            let ctLine = CTLineCreateWithAttributedString(attrStr)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: 54, y: 710)
            CTLineDraw(ctLine, ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        try (data as Data).write(to: url)
        _ = doc
    }

    func testUnicodeLigatureAndDiacriticNoFalseNegatives() throws {
        let docs = [
            IndexedDocument(path: "/tmp/p2_u/01.pdf", mtime: 1, fileSize: 100, pageTexts: [
                "Évaluation des systèmes d'exploitation : café noir, naïve, façade, œuvre.",
                "Ligatures: ﬁnancial ﬂow oﬃce aﬄuent affable æther Straße İSTANBUL Σίσυφος Москва الكتاب שלום 東京 한글 🚀"
            ])
        ]
        let idx = WorkspaceIndex()
        _ = idx.beginWorkspace()
        for d in docs { idx.upsert(d) }

        for q in ["ẞ", "ß", "ﬁ", "ﬁa", "ﬀ", "ﬀa", "ﬄ", "école", "cafe", "évaluation", "strasse", "istanbul", "σισυφος", "москва", "الكتاب", "שלום", "東京", "한글", "🚀"] {
            let expectedMatches = docs[0].pageTexts.enumerated().filter {
                $0.element.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }.map(\.offset)
            let actual = idx.search(q, maxResults: 50, within: "/tmp/p2_u").map(\.pageIndex)
            XCTAssertEqual(Set(actual), Set(expectedMatches), "Mismatch for query '\(q)'")
        }
    }

    func testCommandPaletteCacheDetectsInteriorPathMutation() {
        let palette = CommandPaletteController()
        var paths = [
            "/tmp/pal/doc_a.pdf",
            "/tmp/pal/doc_b.pdf",
            "/tmp/pal/interior_old.pdf",
            "/tmp/pal/doc_d.pdf",
            "/tmp/pal/doc_e.pdf"
        ]
        palette.workspaceFilesProvider = { paths }
        palette.recentFilesProvider = { [] }

        palette.updateSearch("interior_old")
        XCTAssertTrue(palette.items.contains { $0.title.contains("interior_old") })

        // Mutate interior element keeping count, first, and last IDENTICAL!
        paths[2] = "/tmp/pal/interior_renamed_v2.pdf"
        palette.updateSearch("interior_renamed_v2")
        XCTAssertTrue(palette.items.contains { $0.title.contains("interior_renamed_v2") })
        palette.updateSearch("interior_old")
        XCTAssertFalse(palette.items.contains { $0.title.contains("interior_old") })
    }

    func testConcurrencyWorkspaceSwitchIsolationAndCancelledSearch() async {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("p2_conc_\(UUID().uuidString)")
        let wsOld = tmp.appendingPathComponent("ws_old")
        let wsNew = tmp.appendingPathComponent("ws_new")
        let cacheURL = tmp.appendingPathComponent("cache/legacy.bin")
        try? fm.createDirectory(at: wsOld, withIntermediateDirectories: true)
        try? fm.createDirectory(at: wsNew, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        for i in 0..<25 {
            try? makePDF(at: wsOld.appendingPathComponent("old_\(i).pdf"), pageCount: 3, textPrefix: "OldStaleToken")
        }
        for i in 0..<5 {
            try? makePDF(at: wsNew.appendingPathComponent("new_\(i).pdf"), pageCount: 2, textPrefix: "NewActiveToken")
        }

        let idx = WorkspaceIndex()
        let oldGen = idx.beginWorkspace()
        let oldTask = Task.detached {
            idx.indexWorkspaceDirectory(wsOld.path, generation: oldGen, legacyCache: cacheURL)
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
        // Rapid workspace switch invalidates oldGen before completion
        let newGen = idx.beginWorkspace()
        idx.indexWorkspaceDirectory(wsNew.path, generation: newGen, legacyCache: cacheURL)
        await oldTask.value

        XCTAssertTrue(idx.search("OldStaleToken", within: nil).isEmpty, "Cancelled old workspace polluted new index")
        XCTAssertEqual(idx.search("NewActiveToken", within: nil).count, 10)
        XCTAssertEqual(idx.search("NewActiveToken", within: wsNew.path).count, 10)
    }

    func testPDFAnnotationsSaveSaveAsMarkdownExportAndIntegrity() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("p2_pdf_int_\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let pdfURL = tmp.appendingPathComponent("sample.pdf")
        try makePDF(at: pdfURL, pageCount: 5, textPrefix: "ContractClause")

        guard let doc = PDFDocument(url: pdfURL) else {
            return XCTFail("Failed to open synthetic PDF")
        }
        let pdfView = PDFView(frame: NSRect(x: 0, y: 0, width: 640, height: 820))
        pdfView.document = doc

        // Select text on page 0 & apply all 4 annotation types
        guard let page0 = doc.page(at: 0),
              let sel = doc.findString("ContractClause", withOptions: []).first else {
            return XCTFail("Expected text selection")
        }
        pdfView.setCurrentSelection(sel, animate: false)
        XCTAssertTrue(AnnotationsManager.addAnnotationToSelection(in: pdfView, type: .highlight))
        pdfView.setCurrentSelection(sel, animate: false)
        XCTAssertTrue(AnnotationsManager.addAnnotationToSelection(in: pdfView, type: .underline))
        pdfView.setCurrentSelection(sel, animate: false)
        XCTAssertTrue(AnnotationsManager.addAnnotationToSelection(in: pdfView, type: .strikeout))
        pdfView.setCurrentSelection(sel, animate: false)
        XCTAssertTrue(AnnotationsManager.addAnnotationToSelection(in: pdfView, type: .textNote, noteText: "Phase2AuditNote"))

        let beforeSaveCount = AnnotationsManager.getDocumentAnnotations(in: doc).count
        XCTAssertEqual(beforeSaveCount, 4)

        // Save in-place
        try AnnotationsManager.saveDocumentSafely(doc, to: pdfURL.path)

        // Reopen & verify pageCount, text preservation on page 4, and all 4 annotations
        guard let reopened = PDFDocument(url: pdfURL) else {
            return XCTFail("Failed to reopen saved PDF")
        }
        XCTAssertEqual(reopened.pageCount, 5)
        XCTAssertTrue((reopened.page(at: 4)?.string ?? "").contains("PageNumber_5"))
        let reopenedAnnots = AnnotationsManager.getDocumentAnnotations(in: reopened)
        XCTAssertEqual(reopenedAnnots.count, 4)
        XCTAssertTrue(reopenedAnnots.contains { $0.textPreview.contains("Phase2AuditNote") })

        // Remove 1 annotation & Save As
        if let firstAnn = reopenedAnnots.first {
            XCTAssertTrue(AnnotationsManager.removeAnnotation(
                in: reopened,
                pageIndex: firstAnn.pageIndex,
                targetBounds: firstAnn.bounds,
                targetSubtype: firstAnn.subtype
            ))
        }
        let saveAsURL = tmp.appendingPathComponent("sample_copy.pdf")
        try AnnotationsManager.saveDocumentSafely(reopened, to: saveAsURL.path)
        let copyDoc = try XCTUnwrap(PDFDocument(url: saveAsURL))
        XCTAssertEqual(copyDoc.pageCount, 5)
        XCTAssertEqual(AnnotationsManager.getDocumentAnnotations(in: copyDoc).count, 3)

        // Bookmark + Markdown Export
        let suite = UserDefaults(suiteName: "p2_bm_\(UUID().uuidString)")!
        let bm = BookmarksManager(defaults: suite)
        _ = bm.toggleBookmark(pdfPath: saveAsURL.path, pageIndex: 2, defaultLabel: "Key Clause")
        let md = bm.exportNotesAndAnnotationsMarkdown(
            pdfPath: saveAsURL.path,
            title: "AuditDoc",
            annotations: AnnotationsManager.getDocumentAnnotations(in: copyDoc)
        )
        XCTAssertTrue(md.contains("Key Clause"))
        XCTAssertTrue(md.contains("Phase2AuditNote"))

        // Read-only failure preserves original bytes untouched
        let roDir = tmp.appendingPathComponent("ro_dir")
        try fm.createDirectory(at: roDir, withIntermediateDirectories: true)
        let roFile = roDir.appendingPathComponent("locked.pdf")
        try makePDF(at: roFile, pageCount: 1, textPrefix: "ImmutableBytes")
        let origBytes = try Data(contentsOf: roFile)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roDir.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roDir.path) }
        XCTAssertThrowsError(try AnnotationsManager.saveDocumentSafely(copyDoc, to: roFile.path))
        XCTAssertEqual(try Data(contentsOf: roFile), origBytes)

        // MASTER protection string invariant (never touches real directory)
        XCTAssertTrue(AnnotationsManager.isMasterProtectedPath(NSHomeDirectory() + "/Documents/MASTER/important.pdf"))
        _ = page0
    }

    func testMultiTabStatePreservation25TabsAndDirtyEvictionProtection() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("p2_tabs_\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let mgr = TabManager()
        var urls: [URL] = []
        for i in 0..<25 {
            let u = tmp.appendingPathComponent("tab_\(i).pdf")
            try makePDF(at: u, pageCount: 6, textPrefix: "Tab_\(i)")
            urls.append(u)
            let doc = try XCTUnwrap(PDFDocument(url: u))
            mgr.addTab(path: u.path, title: "tab_\(i)", document: doc, mode: .standaloneDocument, workspaceRoot: nil)
            mgr.tabs[i].pageIndex = (i % 5) + 1
            mgr.tabs[i].scaleFactor = 1.0 + CGFloat(i % 4) * 0.25
            if i == 0 {
                // Mark tab #0 dirty before subsequent tabs trigger LRU clean eviction
                mgr.tabs[0].isEdited = true
            }
        }

        // Visit top tabs -> triggers LRU clean eviction past maxResidentCleanDocuments (3 on 8GB)
        for i in 20..<25 {
            mgr.activeIndex = i
            mgr.markAccessed(at: i)
        }

        XCTAssertTrue(mgr.tabs[0].hasLoadedDocument, "Dirty unsaved tab #0 MUST NEVER be evicted")
        XCTAssertEqual(mgr.tabs[0].pageIndex, 1)
        XCTAssertFalse(mgr.tabs[5].hasLoadedDocument, "Old clean inactive tab #5 should be evicted to respect RAM budget")

        // Revisiting evicted tab #5 lazily reloads PDFDocument while preserving exact page & zoom state
        XCTAssertNotNil(mgr.tabs[5].ensureDocumentLoaded())
        XCTAssertEqual(mgr.tabs[5].pageIndex, 1)
        XCTAssertEqual(mgr.tabs[5].scaleFactor, 1.25)
    }

    func testFilesystemHardLinksUnreadableSubdirsUnicodeAndICloudSafety() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("p2_fs_\(UUID().uuidString)")
        let ws = tmp.appendingPathComponent("ws")
        let subHidden = ws.appendingPathComponent(".hidden_dir")
        let subLocked = ws.appendingPathComponent("locked_dir")
        try fm.createDirectory(at: subHidden, withIntermediateDirectories: true)
        try fm.createDirectory(at: subLocked, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: subLocked.path)
            try? fm.removeItem(at: tmp)
        }

        let uPDF = ws.appendingPathComponent("Café_日本語_🚀.pdf")
        try makePDF(at: uPDF, pageCount: 1, textPrefix: "UnicodeFS")
        // Hard link in same workspace
        let hardLink = ws.appendingPathComponent("HardLinkCopy.pdf")
        XCTAssertEqual(link(uPDF.path, hardLink.path), 0)
        // Symlink loop
        try fm.createSymbolicLink(atPath: ws.appendingPathComponent("loop_self").path, withDestinationPath: ws.path)
        // Hidden file + iCloud placeholder
        try makePDF(at: subHidden.appendingPathComponent("secret.pdf"), pageCount: 1, textPrefix: "Hidden")
        try Data("stub".utf8).write(to: ws.appendingPathComponent(".evicted_cloud.pdf.icloud"))
        // Permission denied dir
        try makePDF(at: subLocked.appendingPathComponent("unreadable.pdf"), pageCount: 1, textPrefix: "Locked")
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: subLocked.path)

        let visibleLocal = WorkspaceNode.collectAllPDFPaths(in: ws.path, showHiddenFiles: false, onlyLocallyAvailable: true)
        let visibleAll = WorkspaceNode.collectAllPDFPaths(in: ws.path, showHiddenFiles: false, onlyLocallyAvailable: false)
        let hiddenShown = WorkspaceNode.collectAllPDFPaths(in: ws.path, showHiddenFiles: true, onlyLocallyAvailable: true)

        XCTAssertTrue(visibleLocal.contains(uPDF.path))
        XCTAssertTrue(visibleLocal.contains(hardLink.path))
        XCTAssertEqual(visibleLocal.count, 2, "Must skip loop, hidden, locked, and .icloud when local-only: \(visibleLocal)")
        XCTAssertEqual(visibleAll.count, 3, "Must include .icloud placeholder without downloading: \(visibleAll)")
        XCTAssertTrue(hiddenShown.contains(subHidden.appendingPathComponent("secret.pdf").path))
    }
}
