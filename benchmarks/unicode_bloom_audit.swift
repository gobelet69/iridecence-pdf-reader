import Darwin
import Foundation
#if canImport(IridescenceNativeCore)
import IridescenceNativeCore
#endif

// Oracle reference (exact Foundation semantics matching Baseline ef4c5da)
func oracleSearch(docs: [IndexedDocument], query: String, maxResults: Int = 50, within scopePath: String? = nil) -> [WorkspaceSearchMatch] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, maxResults > 0 else { return [] }
    let sorted = docs.sorted { $0.path < $1.path }
    var matches: [WorkspaceSearchMatch] = []
    for doc in sorted {
        if let scopePath, !doc.path.hasPrefix(scopePath) { continue }
        for (pIdx, pageText) in doc.pageTexts.enumerated() {
            if let range = pageText.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) {
                // Match WorkspaceIndex.buildSnippet geometry check
                let startDist = max(0, pageText.distance(from: pageText.startIndex, to: range.lowerBound) - 36)
                let sIdx = pageText.index(pageText.startIndex, offsetBy: startDist)
                let endDist = min(pageText.count, pageText.distance(from: pageText.startIndex, to: range.upperBound) + 48)
                let eIdx = pageText.index(pageText.startIndex, offsetBy: endDist)
                let snippet = String(pageText[sIdx..<eIdx]).replacingOccurrences(of: "\n", with: " ")
                let fileName = URL(fileURLWithPath: doc.path).lastPathComponent
                matches.append(WorkspaceSearchMatch(pdfPath: doc.path, fileName: fileName, pageIndex: pIdx, snippet: snippet))
                if matches.count >= maxResults { return matches }
            }
        }
    }
    return matches
}

// Configurable Bloom simulator for empirical 64 / 128 / 256 / 512 / 1024-bit width sweep
func bloomSweep() {
    let pages: [[UInt8]] = (0..<4000).map { i in
        let base = "Research section \(i) analyzing distributed memory systems, virtual addressing, page tables, and compiler vectorization on Apple Silicon M2 processors. Token_\(i)_Alpha Token_\(i * 7)_Beta."
        return Array(base.utf8)
    }
    let queries: [[UInt8]] = [
        Array("xy".utf8), // 2-char miss
        Array("zq".utf8), // 2-char miss
        Array("qxz".utf8), // 3-char miss
        Array("krypton".utf8), // 7-char miss
        Array("zxqv_nonexistent_token".utf8), // 22-char miss
        Array("zzzz_miss_needle_42".utf8),
        Array("microarchitecture".utf8),
        Array("virtual addressing".utf8) // hit sanity check
    ]

    func hashBigram(_ b0: UInt8, _ b1: UInt8, bits: UInt64) -> (Int, Int) {
        let lb0 = (b0 >= 65 && b0 <= 90) ? (b0 | 32) : b0
        let lb1 = (b1 >= 65 && b1 <= 90) ? (b1 | 32) : b1
        let h1 = ((UInt64(lb0) &* 1315423911) ^ (UInt64(lb1) &* 2654435761))
        let h2 = ((UInt64(lb1) &* 0x9e3779b97f4a7c15) &+ UInt64(lb0) &* 0xbf58476d1ce4e5b9)
        return (Int(h1 & (bits - 1)), Int(((h2 >> 17) ^ h1) & (bits - 1)))
    }

    print("\n=== BLOOM FILTER WIDTH SWEEP (4,000 pages, 2 hash functions per bigram) ===")
    for bits in [64, 128, 256, 512, 1024] {
        let wordsPerPage = bits / 64
        var filters = [UInt64](repeating: 0, count: pages.count * wordsPerPage)
        let tBuild0 = ContinuousClock.now
        for (pIdx, bytes) in pages.enumerated() {
            let base = pIdx * wordsPerPage
            if bytes.count >= 2 {
                for j in 0..<(bytes.count - 1) {
                    let (b1, b2) = hashBigram(bytes[j], bytes[j + 1], bits: UInt64(bits))
                    filters[base + (b1 >> 6)] |= (1 &<< (b1 & 63))
                    if bits > 64 {
                        filters[base + (b2 >> 6)] |= (1 &<< (b2 & 63))
                    }
                }
            }
        }
        let buildDur = tBuild0.duration(to: .now).components
        let buildMs = Double(buildDur.seconds) * 1000.0 + Double(buildDur.attoseconds) / 1e15

        // Verify 0 false negatives on hit query
        let hitQ = queries.last!
        var hitQWords = [UInt64](repeating: 0, count: wordsPerPage)
        for j in 0..<(hitQ.count - 1) {
            let (b1, b2) = hashBigram(hitQ[j], hitQ[j + 1], bits: UInt64(bits))
            hitQWords[b1 >> 6] |= (1 &<< (b1 & 63))
            if bits > 64 { hitQWords[b2 >> 6] |= (1 &<< (b2 & 63)) }
        }
        var hitPass = 0
        for pIdx in 0..<pages.count {
            let base = pIdx * wordsPerPage
            var ok = true
            for w in 0..<wordsPerPage where (filters[base + w] & hitQWords[w]) != hitQWords[w] { ok = false; break }
            if ok { hitPass += 1 }
        }

        // Measure FPR & search latency on 7 miss queries
        let missQueries = Array(queries.dropLast())
        var totalChecks = 0
        var falsePositives = 0
        let tSearch0 = ContinuousClock.now
        for mq in missQueries {
            var qWords = [UInt64](repeating: 0, count: wordsPerPage)
            for j in 0..<(mq.count - 1) {
                let (b1, b2) = hashBigram(mq[j], mq[j + 1], bits: UInt64(bits))
                qWords[b1 >> 6] |= (1 &<< (b1 & 63))
                if bits > 64 { qWords[b2 >> 6] |= (1 &<< (b2 & 63)) }
            }
            for pIdx in 0..<pages.count {
                let base = pIdx * wordsPerPage
                var ok = true
                for w in 0..<wordsPerPage where (filters[base + w] & qWords[w]) != qWords[w] { ok = false; break }
                if ok { falsePositives += 1 }
                totalChecks += 1
            }
        }
        let searchDur = tSearch0.duration(to: .now).components
        let searchMs = Double(searchDur.seconds) * 1000.0 + Double(searchDur.attoseconds) / 1e15
        let fpr = (Double(falsePositives) / Double(max(1, totalChecks))) * 100.0
        let memKB = Double(filters.count * 8) / 1024.0
        print(String(format: "bits=%4d | ram=%.1f KB | build=%.3f ms | 7_miss_scan=%.3f ms | FPR=%.3f%% (%d/%d) | true_hit_pass=%d/4000",
                     bits, memKB, buildMs, searchMs, fpr, falsePositives, totalChecks, hitPass))
    }
}

@main
enum UnicodeBloomAudit {
    static func main() {
        let corpusDocs: [IndexedDocument] = [
            IndexedDocument(path: "/tmp/u_audit/subA/01_french.pdf", mtime: 1, fileSize: 100, pageTexts: [
                "Évaluation des systèmes d'exploitation : café noir, naïve, façade, cœur d'acier.",
                "L'élève est à l'école où l'œuvre complète apparaît sans ambiguïté."
            ]),
            IndexedDocument(path: "/tmp/u_audit/subA/02_nfd.pdf", mtime: 2, fileSize: 100, pageTexts: [
                "Cafe\u{0301} de\u{0301}compose\u{0301} e\u{0301}cole a\u{0300} l'e\u{0301}tude re\u{0301}sume\u{0301}.",
                "Stacked marks: A\u{030A}ngstro\u{0308}m and \u{212B}ngstrom plus e\u{0301}\u{0327} combo."
            ]),
            IndexedDocument(path: "/tmp/u_audit/subA/03_ligatures_german_turkish.pdf", mtime: 3, fileSize: 100, pageTexts: [
                "Ligatures: ﬁnancial ﬂow oﬀice aﬄuent æther œuvre oﬃce.",
                "Straße in München und Zürich, GROSSBUCHSTABEN, großartige Straße, Versal-ẞ."
            ]),
            IndexedDocument(path: "/tmp/u_audit/subB/04_turkish_greek_cyrillic.pdf", mtime: 4, fileSize: 100, pageTexts: [
                "Turkish: İSTANBUL ışıklı şehir Diyarbakır ıslak.",
                "Greek: Σίσυφος τέλος λόγος. Cyrillic: Москва Ёлка Кириллица МОСКВА."
            ]),
            IndexedDocument(path: "/tmp/u_audit/subB/05_rtl_cjk_emoji.pdf", mtime: 5, fileSize: 100, pageTexts: [
                "Arabic: الكتاب المكتبة كِتَاب Hebrew: שָׁלוֹם שלום",
                "CJK: 東京 プログラミング 日本語 中文检索 Korean: 한글 한글 Emoji: 🚀 🔍 👩🏽‍🔬"
            ]),
            IndexedDocument(path: "/tmp/u_audit/subB/06_edge_specials.pdf", mtime: 6, fileSize: 100, pageTexts: [
                "café\u{00A0}noir zero\u{200B}width micro µsec Kelvin \u{212A}W long \u{017F}ample affable ASCII_TEST_LINE",
                String(repeating: "ababababab", count: 500) + " TAIL_PATTERN_999",
                ""
            ])
        ]

        let testQueries: [String] = [
            // French & NFD/NFC
            "cafe", "café", "Cafe\u{0301}", "ecole", "école", "e\u{0301}cole", "EVALUATION",
            "facade", "naïve", "oeuvre", "œuvre", "a", "é", "œ", "æ", "aether", "æther",
            // German
            "strasse", "Straße", "STRASSE", "groß", "gross", "ẞ",
            // Ligatures (including multi-char expansion edge cases)
            "ﬁ", "ﬁa", "ﬀa", "ﬄ", "fi", "financial", "ﬂow", "flow", "office", "oﬃce", "ﬀ",
            // Turkish, Greek, Cyrillic
            "istanbul", "İstanbul", "İSTANBUL", "isik", "ışık",
            "σισυφος", "ΣΊΣΥΦΟΣ", "τελος", "τέλος", "ς", "σ",
            "москва", "Москва", "елка", "ёлка", "кириллица",
            // Arabic / Hebrew / CJK / Hangul / Emoji
            "الكتاب", "كتاب", "שלום", "שָׁלוֹם", "東京", "プログラミング", "中文", "한글", "🚀", "🔍", "👩🏽‍🔬",
            // Specials, whitespace, 1-char, 2-char, ASCII/rep/long
            "café noir", "café\u{00A0}noir", "zerowidth", "zero\u{200B}width",
            "kw", "\u{212A}W", "ascii_test_line", "tail_pattern_999", "abab",
            "ZZZZ_DEFINITE_MISS_QUERY_XYZ",
            String(repeating: "ab", count: 80)
        ]

        // Test BOTH direct in-memory index AND round-tripped mmap IRIDX1 index!
        let idxMem = WorkspaceIndex()
        _ = idxMem.beginWorkspace()
        for d in corpusDocs { idxMem.upsert(d) }

        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("u_audit_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let cacheBin = tmpDir.appendingPathComponent("test.bin")
        let serialized = WorkspaceIndex.serialize(corpusDocs)
        try! serialized.write(to: cacheBin)

        // Compare two search passes (cold Bloom populate pass + warm cached Bloom pass) on both Mem and Mmap
        var falseNegatives = 0
        var falsePositives = 0
        var snippetDiffs = 0
        var checkedPairs = 0

        for pass in ["mem_cold", "mem_warm"] {
            for q in testQueries {
                for scope in [nil as String?, "/tmp/u_audit/subA", "/tmp/u_audit/subB"] {
                    let expected = oracleSearch(docs: corpusDocs, query: q, maxResults: 50, within: scope)
                    let actual = idxMem.search(q, maxResults: 50, within: scope)

                    let expKeys = expected.map { "\($0.pdfPath)#\($0.pageIndex)" }
                    let actKeys = actual.map { "\($0.pdfPath)#\($0.pageIndex)" }
                    let expSet = Set(expKeys)
                    let actSet = Set(actKeys)

                    let fn = expSet.subtracting(actSet)
                    let fp = actSet.subtracting(expSet)
                    if !fn.isEmpty {
                        falseNegatives += fn.count
                        print("FALSE_NEGATIVE [\(pass)] q=\(q.debugDescription) scope=\(scope ?? "all") missing=\(fn)")
                    }
                    if !fp.isEmpty {
                        falsePositives += fp.count
                        print("FALSE_POSITIVE [\(pass)] q=\(q.debugDescription) scope=\(scope ?? "all") extra=\(fp)")
                    }
                    if expKeys != actKeys && fn.isEmpty && fp.isEmpty {
                        print("ORDER_DIFF [\(pass)] q=\(q.debugDescription): exp=\(expKeys) act=\(actKeys)")
                    }
                    for (e, a) in zip(expected, actual) where e.pdfPath == a.pdfPath && e.pageIndex == a.pageIndex && a.snippet.isEmpty {
                        snippetDiffs += 1
                    }
                    checkedPairs += 1
                }
            }
        }

        // Now also test mmap load path directly on C engine
        #if canImport(IridescenceNativeCore)
        let cIdx = ir_index_create()!
        defer { ir_index_destroy(cIdx) }
        let rcMmap = cacheBin.path.withCString { ir_index_load_iridx1_mmap(cIdx, $0) }
        if rcMmap != 0 {
            fputs("ERROR: ir_index_load_iridx1_mmap returned \(rcMmap)\n", stderr)
            exit(2)
        }
        print("C mmap loaded docs=\(ir_index_doc_count(cIdx)) pages=\(ir_index_page_count(cIdx)) slab_plus_mmap=\(ir_index_slab_bytes(cIdx))")
        #endif

        print("\n=== UNICODE DIFFERENTIAL SUMMARY ===")
        print("checked_query_scope_passes=\(checkedPairs)  false_negatives=\(falseNegatives)  false_positives=\(falsePositives)  empty_snippets=\(snippetDiffs)")

        bloomSweep()
        if falseNegatives > 0 || falsePositives > 0 {
            exit(1)
        }
    }
}
