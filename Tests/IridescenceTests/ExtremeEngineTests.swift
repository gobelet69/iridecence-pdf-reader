import AppKit
import Foundation
import PDFKit
import Vision
import XCTest
@testable import IridescenceCore
#if canImport(IridescenceNativeCore)
import IridescenceNativeCore
#endif

@MainActor
final class ExtremeEngineTests: XCTestCase {

    private func referenceSearch(
        docs: [IndexedDocument],
        query: String,
        maxResults: Int = 50,
        within root: String? = nil
    ) -> [WorkspaceSearchMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxResults > 0 else { return [] }
        let sorted = docs.sorted { $0.path < $1.path }
        let scopePrefix: String? = root.map {
            UIConstants.canonicalPath($0).trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"
        }

        var out: [WorkspaceSearchMatch] = []
        for doc in sorted {
            if let scopePrefix {
                let norm = UIConstants.canonicalPath(doc.path).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !norm.hasPrefix(scopePrefix) { continue }
            }
            for (pIdx, page) in doc.pageTexts.enumerated() {
                if let range = page.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) {
                    let snippet = WorkspaceIndex.buildSnippet(in: page, matchRange: range)
                    out.append(WorkspaceSearchMatch(
                        pdfPath: doc.path,
                        fileName: URL(fileURLWithPath: doc.path).lastPathComponent,
                        pageIndex: pIdx,
                        snippet: snippet
                    ))
                    if out.count >= maxResults { return out }
                }
            }
        }
        return out
    }

    func testDifferentialSearchEquivalenceAcrossMmapAndInMemory() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("extreme_diff_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let docs: [IndexedDocument] = [
            IndexedDocument(
                path: tmp.appendingPathComponent("sub_a/01_ascii.pdf").path,
                mtime: 100,
                fileSize: 1000,
                pageTexts: [
                    "Pure ASCII alpha beta gamma delta implementation notes line one.\nSecond   line\twith   tabs.",
                    "A" // 1-char edge case
                ]
            ),
            IndexedDocument(
                path: tmp.appendingPathComponent("sub_a/02_french.pdf").path,
                mtime: 101,
                fileSize: 2000,
                pageTexts: [
                    "Évaluation système: Café, naïve, façade, œuvre, résumé technique.",
                    "NFD normalization test: L'e\u{0301}cole Polytechnique et l'a\u{0300} propos."
                ]
            ),
            IndexedDocument(
                path: tmp.appendingPathComponent("sub_b/03_unicode.pdf").path,
                mtime: 102,
                fileSize: 3000,
                pageTexts: [
                    "Übergröße Straße München Zürich Genève — Ligatures: ﬁnancial ﬂow.",
                    "Japanese 日本語テスト and Emoji 🔍 rocket 🚀 search needle_tail!"
                ]
            ),
            IndexedDocument(
                path: tmp.appendingPathComponent("sub_b/04_empty_and_tail.pdf").path,
                mtime: 103,
                fileSize: 4000,
                pageTexts: ["", "End sentinel ASCII_TAIL_KEY and CRLF\r\nboundary check around needle_tail\r\nending."]
            )
        ]

        let idx = WorkspaceIndex()
        _ = idx.beginWorkspace()
        for d in docs { idx.upsert(d) }

        let binURL = tmp.appendingPathComponent("cache.bin")
        idx.saveToDisk(url: binURL)

        let mmapIdx = WorkspaceIndex()
        mmapIdx.loadFromDisk(url: binURL)

        let queries: [(q: String, scope: String?, limit: Int)] = [
            ("IMPLEMENTATION", nil, 50),
            ("a", nil, 50), // 1-char needle + matches page 1 "A" and ASCII/Unicode docs
            ("resume", nil, 50),
            ("ÉCOLE", nil, 50),
            ("ecole", tmp.appendingPathComponent("sub_a").path, 50),
            ("financial", nil, 50),
            ("strasse", nil, 50),
            ("日本語", nil, 50),
            ("🚀", nil, 50),
            ("needle_tail", nil, 1),
            ("needle_tail", tmp.appendingPathComponent("sub_b").path, 50),
            ("NON_EXISTENT_XYZ_999", nil, 50),
            ("   ", nil, 50)
        ]

        for testCase in queries {
            let expected = referenceSearch(docs: docs, query: testCase.q, maxResults: testCase.limit, within: testCase.scope)
            let gotMem = idx.search(testCase.q, maxResults: testCase.limit, within: testCase.scope)
            let gotMmap = mmapIdx.search(testCase.q, maxResults: testCase.limit, within: testCase.scope)
            XCTAssertEqual(gotMem, expected, "In-memory search mismatch for '\(testCase.q)'")
            XCTAssertEqual(gotMmap, expected, "mmap search mismatch for '\(testCase.q)'")
        }

        // Verify lazy materialization from mmap-backed store equals original documents
        XCTAssertEqual(Set(mmapIdx.allDocuments().map(\.path)), Set(docs.map(\.path)))
        for d in docs {
            XCTAssertEqual(mmapIdx.document(forPath: d.path), d)
        }
    }

    func testDifferentialScannerVsFileManagerAndCycles() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("extreme_fs_\(UUID().uuidString)")
        let fm = FileManager.default
        let sub1 = tmp.appendingPathComponent("alpha")
        let sub2 = tmp.appendingPathComponent("beta/nested")
        let hiddenDir = tmp.appendingPathComponent(".secret")
        let loopDir = tmp.appendingPathComponent("loop")
        try fm.createDirectory(at: sub1, withIntermediateDirectories: true)
        try fm.createDirectory(at: sub2, withIntermediateDirectories: true)
        try fm.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: loopDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let aPDF = sub1.appendingPathComponent("A.pdf")
        let bPDF = sub2.appendingPathComponent("b.PDF")
        let phOnly = sub1.appendingPathComponent(".CloudOnly.pdf.icloud")
        let phShadowed = sub1.appendingPathComponent(".A.pdf.icloud")
        let txt = sub1.appendingPathComponent("notes.txt")
        let hiddenPDF = hiddenDir.appendingPathComponent("hid.pdf")

        for u in [aPDF, bPDF, phOnly, phShadowed, txt, hiddenPDF] {
            try Data("test".utf8).write(to: u)
        }
        // Symlink cycle pointing back to root
        try? fm.createSymbolicLink(atPath: loopDir.appendingPathComponent("back").path, withDestinationPath: tmp.path)

        let entriesAll = WorkspaceNode.collectAllPDFEntries(in: tmp.path, showHiddenFiles: false, onlyLocallyAvailable: false)
        let pathsAll = Set(entriesAll.map { UIConstants.canonicalPath($0.path) })
        XCTAssertTrue(pathsAll.contains(UIConstants.canonicalPath(aPDF.path)))
        XCTAssertTrue(pathsAll.contains(UIConstants.canonicalPath(bPDF.path)))
        XCTAssertTrue(pathsAll.contains(UIConstants.canonicalPath(phOnly.path)))
        XCTAssertFalse(pathsAll.contains(UIConstants.canonicalPath(phShadowed.path)), "Shadowed .icloud should be deduplicated")
        XCTAssertFalse(pathsAll.contains(UIConstants.canonicalPath(txt.path)))
        XCTAssertFalse(pathsAll.contains(UIConstants.canonicalPath(hiddenPDF.path)))

        let entriesLocal = WorkspaceNode.collectAllPDFEntries(in: tmp.path, showHiddenFiles: false, onlyLocallyAvailable: true)
        let pathsLocal = Set(entriesLocal.map { UIConstants.canonicalPath($0.path) })
        XCTAssertFalse(pathsLocal.contains(UIConstants.canonicalPath(phOnly.path)))
        XCTAssertEqual(pathsLocal.count, 2)

        let entriesHidden = WorkspaceNode.collectAllPDFEntries(in: tmp.path, showHiddenFiles: true, onlyLocallyAvailable: true)
        let pathsHidden = Set(entriesHidden.map { UIConstants.canonicalPath($0.path) })
        XCTAssertTrue(pathsHidden.contains(UIConstants.canonicalPath(hiddenPDF.path)))
    }

    func testIRIDX1CorruptionFuzzAndDoSBounds() throws {
        // 1. Swift static deserializer adversarial checks
        XCTAssertNil(WorkspaceIndex.deserialize(Data()))
        XCTAssertNil(WorkspaceIndex.deserialize(Data("BAD!\0\0\0\0\0\0".utf8)))

        // doc_count > maxItemCount (50_000)
        var hugeDocs = Data("IRIDX1".utf8)
        var nDocs = UInt32(50_001).littleEndian
        hugeDocs.append(Data(bytes: &nDocs, count: 4))
        XCTAssertNil(WorkspaceIndex.deserialize(hugeDocs))

        // integer-overflow / huge path_len
        var ovPath = Data("IRIDX1".utf8)
        var oneDoc = UInt32(1).littleEndian
        var giantLen = UInt32.max.littleEndian
        ovPath.append(Data(bytes: &oneDoc, count: 4))
        ovPath.append(Data(bytes: &giantLen, count: 4))
        XCTAssertNil(WorkspaceIndex.deserialize(ovPath))

        // Invalid UTF-8 path
        var badUTF = Data("IRIDX1".utf8)
        badUTF.append(Data(bytes: &oneDoc, count: 4))
        var pLen = UInt32(3).littleEndian
        badUTF.append(Data(bytes: &pLen, count: 4))
        badUTF.append(contentsOf: [0xFF, 0xFE, 0x80])
        badUTF.append(contentsOf: [UInt8](repeating: 0, count: 20))
        XCTAssertNil(WorkspaceIndex.deserialize(badUTF))

        // 2. Native C IRIDX1 fuzzing (200 mutated payloads + truncated cache file)
        #if canImport(IridescenceNativeCore)
        let validDoc = IndexedDocument(path: "/tmp/fuzz.pdf", mtime: 42, fileSize: 123, pageTexts: ["Hello world", "Caf\u{00E9}"])
        let validBlob = WorkspaceIndex.serialize([validDoc])

        let cIdx = ir_index_create()!
        defer { ir_index_destroy(cIdx) }

        // Valid load
        XCTAssertEqual(validBlob.withUnsafeBytes { raw in
            ir_index_load_iridx1(cIdx, raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
        }, 0)

        // Every truncated prefix must fail safely cleanly without crash
        for trunc in 0..<validBlob.count {
            let prefix = validBlob.prefix(trunc)
            let rc = prefix.withUnsafeBytes { raw in
                ir_index_load_iridx1(cIdx, raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
            }
            XCTAssertEqual(rc, -1, "Truncated prefix len=\(trunc) should be rejected")
        }

        // Seeded pseudo-random byte-mutation fuzzing (200 iterations)
        var seed: UInt64 = 0x9E3779B97F4A7C15
        for _ in 0..<200 {
            var mutated = Array(validBlob)
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let pos = Int(seed % UInt64(mutated.count))
            mutated[pos] ^= UInt8((seed >> 8) & 0xFF) | 1
            _ = mutated.withUnsafeBufferPointer { buf in
                ir_index_load_iridx1(cIdx, buf.baseAddress, buf.count)
            }
        }
        #endif
    }

    func testDirtyTabNeverEvictedUnderBudgetAndPressure() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("extreme_tabs_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let pdfDoc = PDFDocument()
        let img = NSImage(size: NSSize(width: 200, height: 200), flipped: false) { r in
            NSColor.white.setFill(); r.fill(); return true
        }
        pdfDoc.insert(PDFPage(image: img)!, at: 0)

        let mgr = TabManager()
        var urls: [URL] = []
        for i in 0..<8 {
            let u = tmp.appendingPathComponent("tab_\(i).pdf")
            XCTAssertTrue(pdfDoc.write(to: u))
            urls.append(u)
            let loaded = PDFDocument(url: u)!
            mgr.addTab(path: u.path, title: "tab_\(i)", document: loaded, mode: .standaloneDocument)
            if i == 0 {
                mgr.tabs[0].isEdited = true // Dirty tab!
                mgr.tabs[0].pageIndex = 0
                mgr.tabs[0].scaleFactor = 1.75
            }
        }

        // Verify dirty tab #0 stays resident while older clean inactive tabs are evicted
        XCTAssertTrue(mgr.tabs[0].hasLoadedDocument, "Dirty tab must NEVER be evicted")
        let cleanLoadedCount = mgr.tabs.enumerated().filter { !$0.element.isEdited && $0.element.hasLoadedDocument }.count
        XCTAssertLessThanOrEqual(cleanLoadedCount, TabManager.maxResidentCleanDocuments)

        // Memory pressure eviction still spares dirty tab #0 & active tab
        _ = mgr.evictInactiveCleanDocuments(keepingActive: true)
        XCTAssertTrue(mgr.tabs[0].hasLoadedDocument)

        // Reloading an evicted clean tab restores its PDF transparently
        let cleanEvicted = mgr.tabs.first { !$0.isEdited && !$0.hasLoadedDocument }
        if let cleanEvicted {
            XCTAssertNotNil(cleanEvicted.ensureDocumentLoaded())
            XCTAssertTrue(cleanEvicted.hasLoadedDocument)
        }
    }

    func testOCREquivalenceOnSyntheticPage() throws {
        let img = NSImage(size: NSSize(width: 720, height: 320), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 32), .foregroundColor: NSColor.black]
            ("Iridescence OCR Check 2026" as NSString).draw(at: NSPoint(x: 32, y: 180), withAttributes: attrs)
            return true
        }
        let doc = PDFDocument()
        doc.insert(PDFPage(image: img)!, at: 0)
        let page = doc.page(at: 0)!
        let res = try OCRService.recognizeText(on: page, pageIndex: 0, recognitionLevel: .accurate)
        let normalized = res.text.lowercased()
        XCTAssertTrue(normalized.contains("iridescence"))
        XCTAssertTrue(normalized.contains("2026"))
        OCRService.releaseScratchBuffer()
    }
}
