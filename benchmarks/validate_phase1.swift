import AppKit
import Foundation
import PDFKit

func measureMs(_ block: () -> Void) -> Double {
    let t0 = DispatchTime.now().uptimeNanoseconds
    block()
    return Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
}

@main
enum ValidatePhase1 {
    @MainActor
    static func main() {
        let samplePages = [
            "Évaluation des systèmes d'exploitation macOS et algorithmes différentiels. Café, naïve, façade, œuvre.",
            "Cryptanalyse linéaire et différentielle sur réseaux de substitution-permutation. Protocole TLS 1.3.",
            "Apple Silicon M2 unified memory bandwidth, ARM64 NEON SIMD vectorization, and memory-mapped caches.",
            "Übergröße Straße München Zürich Genève — Ligatures: ﬁnancial ﬂow and Unicode normalization NFD e\u{0301}cole."
        ]
        let docs5k: [IndexedDocument] = (0..<5000).map { i in
            let pages = (0..<4).map { p in
                "\(samplePages[(i + p) % samplePages.count]) DocID_\(i)_Page_\(p)"
            }
            return IndexedDocument(path: "/tmp/audit_synth/folder_\(i % 25)/doc_\(i).pdf", mtime: 100, fileSize: 1000, pageTexts: pages)
        }

        let idx = WorkspaceIndex()
        _ = idx.beginWorkspace()
        for d in docs5k { idx.upsert(d) }

        var coldMissHits = 0
        let coldFirstMissMs = measureMs {
            coldMissHits = idx.search("ZZZZ_NON_EXISTENT_NEEDLE_42", maxResults: 50, within: "/tmp/audit_synth").count
        }
        let warmSecondMissMs = measureMs {
            coldMissHits += idx.search("ZZZZ_NON_EXISTENT_NEEDLE_42", maxResults: 50, within: "/tmp/audit_synth").count
        }
        let warmDiffMissMs = measureMs {
            coldMissHits += idx.search("YYYY_ANOTHER_MISS_NEEDLE_99", maxResults: 50, within: "/tmp/audit_synth").count
        }

        let asciiDocs5k: [IndexedDocument] = (0..<5000).map { i in
            IndexedDocument(
                path: "/tmp/audit_ascii/doc_\(i).pdf",
                mtime: 100,
                fileSize: 1000,
                pageTexts: (0..<4).map { p in "Pure ASCII research document number \(i) page \(p) memory optimization NEON SIMD bandwidth trace." }
            )
        }
        let asciiIdx = WorkspaceIndex()
        _ = asciiIdx.beginWorkspace()
        for d in asciiDocs5k { asciiIdx.upsert(d) }
        let coldAsciiFirstMissMs = measureMs {
            _ = asciiIdx.search("ZZZZ_NON_EXISTENT_NEEDLE_42", maxResults: 50, within: "/tmp/audit_ascii")
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()

        let pdfURL = URL(fileURLWithPath: "/tmp/iridescence-extreme-fixtures/pdfs/text_500p.pdf")
        let pdfDoc = PDFDocument(url: pdfURL)!
        let pdfView = PDFView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        pdfView.document = pdfDoc
        let thumbCtrl = PDFPageThumbnailController(pdfView: pdfView)
        thumbCtrl.reload(for: pdfDoc, documentPath: pdfURL.path)

        var views: [NSView] = []
        let thumbSubmit120Ms = measureMs {
            for row in 0..<120 {
                if let v = thumbCtrl.tableView(thumbCtrl.tableView, viewFor: nil, row: row) {
                    views.append(v)
                }
            }
        }
        let tRenderStart = DispatchTime.now().uptimeNanoseconds
        let deadline = tRenderStart + 5_000_000_000
        var renderedCount = 0
        while DispatchTime.now().uptimeNanoseconds < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            renderedCount = views.reduce(0) { acc, v in
                let hasImg = v.subviews.compactMap { $0 as? NSImageView }.first?.image != nil
                return acc + (hasImg ? 1 : 0)
            }
            if renderedCount == views.count { break }
        }
        let thumbTotalAsyncCompleteMs = thumbSubmit120Ms + Double(DispatchTime.now().uptimeNanoseconds - tRenderStart) / 1_000_000.0

        print(String(format: "AUDIT_SEARCH cold_unicode_first_miss=%.3f ms  warm_repeat_miss=%.3f ms  warm_new_miss=%.3f ms  cold_ascii_first_miss=%.3f ms  (hits=%d)",
                     coldFirstMissMs, warmSecondMissMs, warmDiffMissMs, coldAsciiFirstMissMs, coldMissHits))
        print(String(format: "AUDIT_THUMBS main_thread_submit_120=%.3f ms  async_complete_120=%.3f ms  rendered=%d/120",
                     thumbSubmit120Ms, thumbTotalAsyncCompleteMs, renderedCount))
    }
}
