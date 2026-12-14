import CryptoKit
import Darwin
import Foundation
import PDFKit

public struct IndexedDocument: Sendable, Equatable {
    public var path: String
    public var mtime: UInt64
    public var fileSize: UInt64
    public var pageTexts: [String]

    public init(path: String, mtime: UInt64, fileSize: UInt64, pageTexts: [String]) {
        self.path = path
        self.mtime = mtime
        self.fileSize = fileSize
        self.pageTexts = pageTexts
    }
}

public struct WorkspaceSearchMatch: Sendable, Equatable {
    public let pdfPath: String
    public let fileName: String
    public let pageIndex: Int
    public let snippet: String

    public init(pdfPath: String, fileName: String, pageIndex: Int, snippet: String) {
        self.pdfPath = pdfPath
        self.fileName = fileName
        self.pageIndex = pageIndex
        self.snippet = snippet
    }
}

/// Binary `IRIDX1` workspace full-text search index with strict defensive DoS bounds (Rule 3.2).
public final class WorkspaceIndex: @unchecked Sendable {
    public static let shared = WorkspaceIndex()

    public static let magicHeader: [UInt8] = Array("IRIDX1".utf8)
    public static let maxItemCount: Int = 50_000
    public static let maxPathLength: Int = 4_096
    public static let maxPageCount: Int = 25_000
    public static let maxPageTextLength: Int = 5_000_000

    private final class PageSearchMeta {
        let isASCII: Bool
        var bloom64: UInt64
        var foldedReady: Bool
        var foldedText: String?

        init(text: String) {
            var ascii = true
            var mask: UInt64 = 0
            text.utf8.withContiguousStorageIfAvailable { buf in
                var prev: UInt8 = 0
                var hasPrev = false
                for b in buf {
                    if b >= 0x80 {
                        ascii = false
                        break
                    }
                    let lb = (b >= 65 && b <= 90) ? (b | 32) : b
                    if hasPrev {
                        let h = ((UInt64(prev) &* 31) ^ UInt64(lb)) & 63
                        mask |= (1 &<< h)
                    }
                    prev = lb
                    hasPrev = true
                }
            } ?? {
                var prev: UInt8 = 0
                var hasPrev = false
                for b in text.utf8 {
                    if b >= 0x80 {
                        ascii = false
                        break
                    }
                    let lb = (b >= 65 && b <= 90) ? (b | 32) : b
                    if hasPrev {
                        let h = ((UInt64(prev) &* 31) ^ UInt64(lb)) & 63
                        mask |= (1 &<< h)
                    }
                    prev = lb
                    hasPrev = true
                }
            }()
            self.isASCII = ascii
            self.bloom64 = ascii ? mask : 0
            self.foldedReady = ascii
            self.foldedText = nil
        }

        func ensureFoldedBloom(for original: String) -> UInt64 {
            if foldedReady { return bloom64 }
            let folded = original.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            self.foldedText = folded
            self.bloom64 = WorkspaceIndex.computeFoldedBloom64(folded)
            self.foldedReady = true
            return self.bloom64
        }
    }

    private final class IndexedEntry {
        let doc: IndexedDocument
        let fileName: String
        let logicalPathTrimmed: String
        lazy var canonicalPathTrimmed: String = {
            UIConstants.canonicalPath(doc.path).trimmingCharacters(in: Self.slashSet)
        }()
        let pageMetas: [PageSearchMeta]

        private static let slashSet = CharacterSet(charactersIn: "/")

        init(doc: IndexedDocument) {
            self.doc = doc
            self.fileName = UIConstants.fastLastPathComponent(doc.path)
            self.logicalPathTrimmed = UIConstants.fastStandardizedLogicalPath(doc.path)
                .trimmingCharacters(in: Self.slashSet)
            self.pageMetas = doc.pageTexts.map(PageSearchMeta.init(text:))
        }
    }

    private let lock = NSLock()
    private var entries: [String: IndexedEntry] = [:]
    private var sortedEntriesCache: [IndexedEntry] = []
    private var isSortedDirty = false
    private var workspaceGeneration = UUID()

    public init() {}

    public static func defaultCacheURL() -> URL {
        if let directory = ProcessInfo.processInfo.environment["IRIDESCENCE_QA_CACHE_DIR"], directory.hasPrefix("/tmp/") {
            let folder = URL(fileURLWithPath: directory, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder.appendingPathComponent("workspace_index.bin")
        }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let bundleID = Bundle.main.bundleIdentifier ?? "com.iridecence.pdfreader.extreme"
        let appDir = caches.appendingPathComponent(bundleID, isDirectory: true)
        try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        return appDir.appendingPathComponent("workspace_index.bin")
    }

    public func upsert(_ doc: IndexedDocument) {
        let entry = IndexedEntry(doc: doc)
        lock.lock()
        if entries.count < Self.maxItemCount || entries[doc.path] != nil {
            entries[doc.path] = entry
            isSortedDirty = true
        }
        lock.unlock()
    }

    public func document(forPath path: String) -> IndexedDocument? {
        lock.lock()
        defer { lock.unlock() }
        return entries[path]?.doc
    }

    public func allDocuments() -> [IndexedDocument] {
        lock.lock()
        defer { lock.unlock() }
        return entries.values.map(\.doc)
    }

    private func sortedSnapshot() -> [IndexedEntry] {
        lock.lock()
        defer { lock.unlock() }
        if isSortedDirty {
            sortedEntriesCache = entries.values.sorted { $0.doc.path < $1.doc.path }
            isSortedDirty = false
        }
        return sortedEntriesCache
    }

    /// Invalidate outstanding writers before releasing the previous workspace.
    @discardableResult
    public func beginWorkspace() -> UUID {
        lock.withLock {
            workspaceGeneration = UUID()
            entries.removeAll(keepingCapacity: false)
            sortedEntriesCache.removeAll(keepingCapacity: false)
            isSortedDirty = false
            return workspaceGeneration
        }
    }

    public func clear() {
        beginWorkspace()
    }

    static func workspaceCacheDirectory(beside legacyCache: URL = defaultCacheURL()) -> URL {
        legacyCache.deletingLastPathComponent().appendingPathComponent("workspace_indexes", isDirectory: true)
    }

    private static func workspaceCacheURL(root: String, legacyCache: URL) -> URL {
        let hash = SHA256.hash(data: Data(UIConstants.canonicalPath(root).utf8))
        let name = hash.map { String(format: "%02x", $0) }.joined()
        return workspaceCacheDirectory(beside: legacyCache).appendingPathComponent(name + ".bin")
    }

    // MARK: - Binary IRIDX1 Serialization (Two-Pass Zero Intermediate Array)

    public static func serialize(_ docs: [IndexedDocument]) -> Data {
        let clampedDocs = docs.prefix(maxItemCount)
        var totalSize = 6 + 4
        for doc in clampedDocs {
            let pathCount = min(doc.path.utf8.count, maxPathLength)
            totalSize += 4 + pathCount + 8 + 8 + 4
            for pageText in doc.pageTexts.prefix(maxPageCount) {
                totalSize += 4 + min(pageText.utf8.count, maxPageTextLength)
            }
        }

        var data = Data(count: totalSize)
        data.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var cursor = 0

            @inline(__always)
            func writeU32(_ v: UInt32) {
                var le = v.littleEndian
                memcpy(base.advanced(by: cursor), &le, 4)
                cursor += 4
            }

            @inline(__always)
            func writeU64(_ v: UInt64) {
                var le = v.littleEndian
                memcpy(base.advanced(by: cursor), &le, 8)
                cursor += 8
            }

            @inline(__always)
            func writeUTF8(_ s: String, maxLen: Int) {
                let len = min(s.utf8.count, maxLen)
                writeU32(UInt32(len))
                guard len > 0 else { return }
                let copied: Bool = s.utf8.withContiguousStorageIfAvailable { src in
                    memcpy(base.advanced(by: cursor), src.baseAddress!, len)
                    return true
                } ?? false
                if !copied {
                    var i = cursor
                    for b in s.utf8.prefix(len) {
                        base.storeBytes(of: b, toByteOffset: i, as: UInt8.self)
                        i += 1
                    }
                }
                cursor += len
            }

            // Magic header "IRIDX1"
            base.storeBytes(of: UInt8(ascii: "I"), toByteOffset: 0, as: UInt8.self)
            base.storeBytes(of: UInt8(ascii: "R"), toByteOffset: 1, as: UInt8.self)
            base.storeBytes(of: UInt8(ascii: "I"), toByteOffset: 2, as: UInt8.self)
            base.storeBytes(of: UInt8(ascii: "D"), toByteOffset: 3, as: UInt8.self)
            base.storeBytes(of: UInt8(ascii: "X"), toByteOffset: 4, as: UInt8.self)
            base.storeBytes(of: UInt8(ascii: "1"), toByteOffset: 5, as: UInt8.self)
            cursor = 6

            writeU32(UInt32(clampedDocs.count))
            for doc in clampedDocs {
                writeUTF8(doc.path, maxLen: maxPathLength)
                writeU64(doc.mtime)
                writeU64(doc.fileSize)
                let clampedPages = doc.pageTexts.prefix(maxPageCount)
                writeU32(UInt32(clampedPages.count))
                for pageText in clampedPages {
                    writeUTF8(pageText, maxLen: maxPageTextLength)
                }
            }
        }
        return data
    }

    public static func deserialize(_ data: Data) -> [IndexedDocument]? {
        deserialize(data, matchingPath: { $0 })
    }

    private static func deserialize(_ data: Data, matchingPath: (String) -> String?) -> [IndexedDocument]? {
        let totalCount = data.count
        guard totalCount >= 10 else { return nil }

        return data.withUnsafeBytes { rawBuf -> [IndexedDocument]? in
            guard let base = rawBuf.baseAddress else { return nil }
            let bytes = rawBuf.bindMemory(to: UInt8.self)

            guard bytes[0] == UInt8(ascii: "I"),
                  bytes[1] == UInt8(ascii: "R"),
                  bytes[2] == UInt8(ascii: "I"),
                  bytes[3] == UInt8(ascii: "D"),
                  bytes[4] == UInt8(ascii: "X"),
                  bytes[5] == UInt8(ascii: "1") else {
                return nil
            }

            var offset = 6

            @inline(__always)
            func readU32() -> UInt32? {
                guard offset <= totalCount - 4 else { return nil }
                var val: UInt32 = 0
                memcpy(&val, base.advanced(by: offset), 4)
                offset += 4
                return UInt32(littleEndian: val)
            }

            @inline(__always)
            func readU64() -> UInt64? {
                guard offset <= totalCount - 8 else { return nil }
                var val: UInt64 = 0
                memcpy(&val, base.advanced(by: offset), 8)
                offset += 8
                return UInt64(littleEndian: val)
            }

            @inline(__always)
            func readStrictUTF8(length: Int) -> String? {
                if length == 0 { return "" }
                let slice = UnsafeBufferPointer(start: bytes.baseAddress!.advanced(by: offset), count: length)
                return String(bytes: slice, encoding: .utf8)
            }

            guard let countU32 = readU32() else { return nil }
            let count = Int(countU32)
            guard count <= maxItemCount else { return nil }

            var result: [IndexedDocument] = []
            result.reserveCapacity(min(count, 4096))

            for _ in 0..<count {
                guard !Task.isCancelled else { return nil }
                guard let pathLenU32 = readU32() else { return nil }
                let pathLen = Int(pathLenU32)
                guard pathLen <= maxPathLength, pathLen <= totalCount - offset else { return nil }
                guard let path = readStrictUTF8(length: pathLen) else { return nil }
                offset += pathLen

                guard let mtime = readU64(),
                      let fileSize = readU64(),
                      let pageCountU32 = readU32() else {
                    return nil
                }
                let pageCount = Int(pageCountU32)
                guard pageCount <= maxPageCount else { return nil }

                let matchedPath = matchingPath(path)
                var pages: [String] = []
                if matchedPath != nil { pages.reserveCapacity(min(pageCount, 256)) }

                for _ in 0..<pageCount {
                    guard !Task.isCancelled else { return nil }
                    guard let textLenU32 = readU32() else { return nil }
                    let textLen = Int(textLenU32)
                    guard textLen <= maxPageTextLength, textLen <= totalCount - offset else { return nil }
                    if matchedPath != nil {
                        guard let page = readStrictUTF8(length: textLen) else { return nil }
                        pages.append(page)
                    }
                    offset += textLen
                }

                if let matchedPath {
                    result.append(IndexedDocument(path: matchedPath, mtime: mtime, fileSize: fileSize, pageTexts: pages))
                }
            }
            return result
        }
    }

    public func saveToDisk(url: URL = WorkspaceIndex.defaultCacheURL()) {
        let docs = allDocuments()
        let data = Self.serialize(docs)
        try? data.write(to: url, options: .atomic)
    }

    public func loadFromDisk(url: URL = WorkspaceIndex.defaultCacheURL()) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped),
              let docs = Self.deserialize(data) else {
            return
        }
        let wrapped = docs.map { ($0.path, IndexedEntry(doc: $0)) }
        lock.lock()
        for (p, e) in wrapped {
            entries[p] = e
        }
        isSortedDirty = true
        lock.unlock()
    }

    // MARK: - Incremental Indexing & Search

    public func indexWorkspaceDirectory(_ rootPath: String, generation: UUID,
                                        legacyCache: URL = WorkspaceIndex.defaultCacheURL()) {
        guard isCurrent(generation) else { return }
        let pdfEntries = WorkspaceNode.collectAllPDFEntries(in: rootPath)
        guard isCurrent(generation) else { return }

        var pathsByIdentity: [String: String] = [:]
        pathsByIdentity.reserveCapacity(pdfEntries.count * 2)
        for entry in pdfEntries {
            guard isCurrent(generation) else { return }
            let logical = UIConstants.fastStandardizedLogicalPath(entry.path)
            pathsByIdentity[logical] = entry.path
            let canon = UIConstants.canonicalPath(entry.path)
            if canon != logical {
                pathsByIdentity[canon] = entry.path
            }
        }
        let cache = Self.workspaceCacheURL(root: rootPath, legacyCache: legacyCache)
        func load(_ file: URL) -> [IndexedDocument]? {
            guard let data = try? Data(contentsOf: file, options: .alwaysMapped) else { return nil }
            return Self.deserialize(data) { path in
                pathsByIdentity[UIConstants.fastStandardizedLogicalPath(path)]
            }
        }

        let saved = load(cache)
        let documents = saved ?? load(legacyCache) ?? []
        guard merge(documents, generation: generation) else { return }
        var changed = saved == nil && !documents.isEmpty

        // Filter files that actually need PDF parsing (skip placeholders & unchanged mtime+size)
        var toParse: [WorkspaceNode.ScannedPDFEntry] = []
        toParse.reserveCapacity(64)
        lock.lock()
        for entry in pdfEntries where !entry.isPlaceholder {
            if let existing = entries[entry.path]?.doc,
               existing.mtime == entry.mtime && existing.fileSize == entry.fileSize {
                continue
            }
            toParse.append(entry)
        }
        lock.unlock()

        if !toParse.isEmpty {
            final class ParallelParseState: @unchecked Sendable {
                let lock = NSLock()
                let items: [WorkspaceNode.ScannedPDFEntry]
                var nextIndex = 0
                var parsed: [IndexedDocument] = []

                init(items: [WorkspaceNode.ScannedPDFEntry]) {
                    self.items = items
                    self.parsed.reserveCapacity(items.count)
                }

                func nextItem() -> WorkspaceNode.ScannedPDFEntry? {
                    lock.lock()
                    defer { lock.unlock() }
                    guard nextIndex < items.count else { return nil }
                    let item = items[nextIndex]
                    nextIndex += 1
                    return item
                }

                func append(_ docs: [IndexedDocument]) {
                    guard !docs.isEmpty else { return }
                    lock.lock()
                    parsed.append(contentsOf: docs)
                    lock.unlock()
                }
            }

            let state = ParallelParseState(items: toParse)
            let workerCount = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
            let effectiveWorkers = toParse.count < 4 ? 1 : workerCount
            DispatchQueue.concurrentPerform(iterations: effectiveWorkers) { _ in
                var localParsed: [IndexedDocument] = []
                while self.isCurrent(generation), let item = state.nextItem() {
                    autoreleasepool {
                        guard let pdf = PDFDocument(url: URL(fileURLWithPath: item.path)), !pdf.isLocked else { return }
                        let pageCount = min(pdf.pageCount, Self.maxPageCount)
                        var pageTexts: [String] = []
                        pageTexts.reserveCapacity(pageCount)
                        for pIdx in 0..<pageCount {
                            if !self.isCurrent(generation) { return }
                            let text = pdf.page(at: pIdx)?.string ?? ""
                            if text.utf8.count > Self.maxPageTextLength {
                                pageTexts.append(String(text.prefix(Self.maxPageTextLength / 2)))
                            } else {
                                pageTexts.append(text)
                            }
                        }
                        localParsed.append(IndexedDocument(path: item.path, mtime: item.mtime, fileSize: item.fileSize, pageTexts: pageTexts))
                    }
                }
                state.append(localParsed)
            }

            if !state.parsed.isEmpty, isCurrent(generation) {
                if merge(state.parsed, generation: generation) { changed = true }
            }
        }

        if changed { saveWorkspaceCache(at: cache, generation: generation) }
    }

    private func isCurrent(_ generation: UUID) -> Bool {
        !Task.isCancelled && lock.withLock { workspaceGeneration == generation }
    }

    private func merge(_ documents: some Sequence<IndexedDocument>, generation: UUID) -> Bool {
        let wrapped = documents.map { ($0.path, IndexedEntry(doc: $0)) }
        return lock.withLock {
            guard !Task.isCancelled, workspaceGeneration == generation else { return false }
            for (path, entry) in wrapped where entries.count < Self.maxItemCount || entries[path] != nil {
                entries[path] = entry
                isSortedDirty = true
            }
            return true
        }
    }

    private func saveWorkspaceCache(at url: URL, generation: UUID) {
        let snapshot: [IndexedDocument]? = lock.withLock {
            guard workspaceGeneration == generation, !Task.isCancelled else { return nil }
            return entries.values.map(\.doc)
        }
        guard let snapshot else { return }
        let temporary = url.appendingPathExtension(UUID().uuidString + ".tmp")
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try Self.serialize(snapshot).write(to: temporary)
            lock.withLock {
                guard workspaceGeneration == generation, !Task.isCancelled else { return }
                _ = rename(temporary.path, url.path)
            }
        } catch {
            // Search remains available from memory when caching is unavailable.
        }
    }

    // MARK: - High-Speed Search with Bloom Prefilter & Exact Unicode Semantics

    @inline(__always)
    private static func computeFoldedBloom64(_ folded: String) -> UInt64 {
        var mask: UInt64 = 0
        var prev: UInt8 = 0
        var hasPrev = false
        for b in folded.utf8 {
            if hasPrev {
                let h = ((UInt64(prev) &* 31) ^ UInt64(b)) & 63
                mask |= (1 &<< h)
            }
            prev = b
            hasPrev = true
        }
        return mask
    }

    @inline(__always)
    private static func findASCIICaseInsensitive(needle: [UInt8], in haystack: String) -> Range<String.Index>? {
        let nLen = needle.count
        guard nLen > 0 else { return nil }
        let firstByte = needle[0]
        let lastByte = needle[nLen - 1]
        var matchOffset: Int?

        let usedContiguous: Bool = haystack.utf8.withContiguousStorageIfAvailable { hay -> Bool in
            let hLen = hay.count
            guard hLen >= nLen else { return true }
            let limit = hLen - nLen
            let p = hay.baseAddress!
            var i = 0
            while i <= limit {
                let b0 = p[i]
                let lb0 = (b0 >= 65 && b0 <= 90) ? (b0 | 32) : b0
                if lb0 == firstByte {
                    let bLast = p[i + nLen - 1]
                    let lbLast = (bLast >= 65 && bLast <= 90) ? (bLast | 32) : bLast
                    if lbLast == lastByte {
                        var matched = true
                        var j = 1
                        while j < nLen - 1 {
                            let bj = p[i + j]
                            let lbj = (bj >= 65 && bj <= 90) ? (bj | 32) : bj
                            if lbj != needle[j] {
                                matched = false
                                break
                            }
                            j += 1
                        }
                        if matched {
                            matchOffset = i
                            return true
                        }
                    }
                }
                i += 1
            }
            return true
        } ?? false

        if !usedContiguous {
            return haystack.range(of: String(decoding: needle, as: UTF8.self), options: [.caseInsensitive, .diacriticInsensitive])
        }

        guard let off = matchOffset else { return nil }
        let start = haystack.utf8.index(haystack.startIndex, offsetBy: off)
        let end = haystack.utf8.index(start, offsetBy: nLen)
        return start..<end
    }

    public func search(_ query: String, maxResults: Int = 50, within root: String? = nil) -> [WorkspaceSearchMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxResults > 0 else { return [] }

        let docs = sortedSnapshot()
        let slashes = CharacterSet(charactersIn: "/")
        let scope: (logicalPrefix: String, canonicalPrefix: String)? = root.flatMap { root in
            let canonical = UIConstants.canonicalPath(root).trimmingCharacters(in: slashes)
            guard !canonical.isEmpty else { return nil }
            let logical = UIConstants.fastStandardizedLogicalPath(root).trimmingCharacters(in: slashes)
            return (logical + "/", canonical + "/")
        }

        var queryLowerASCII: [UInt8] = []
        var queryIsASCII = true
        for b in trimmed.utf8 {
            if b >= 0x80 {
                queryIsASCII = false
                break
            }
            queryLowerASCII.append((b >= 65 && b <= 90) ? (b | 32) : b)
        }
        let foldedQuery = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let queryBloom: UInt64 = foldedQuery.utf8.count >= 2 ? Self.computeFoldedBloom64(foldedQuery) : 0
        let canUseFoldedBloom = queryBloom != 0 && foldedQuery.utf8.allSatisfy { $0 < 0x80 }

        var matches: [WorkspaceSearchMatch] = []
        matches.reserveCapacity(min(maxResults, 64))

        for entry in docs {
            guard !Task.isCancelled else { return [] }
            if let scope {
                if !entry.logicalPathTrimmed.hasPrefix(scope.logicalPrefix) {
                    guard entry.canonicalPathTrimmed.hasPrefix(scope.canonicalPrefix) else { continue }
                }
            }

            let pages = entry.doc.pageTexts
            let metas = entry.pageMetas
            for pageIdx in 0..<pages.count {
                guard !Task.isCancelled else { return [] }
                let pageText = pages[pageIdx]
                let meta = metas[pageIdx]

                if queryIsASCII && meta.isASCII {
                    if queryBloom != 0 && (meta.bloom64 & queryBloom) != queryBloom {
                        continue
                    }
                    if let range = Self.findASCIICaseInsensitive(needle: queryLowerASCII, in: pageText) {
                        let snippet = Self.buildSnippet(in: pageText, matchRange: range)
                        matches.append(WorkspaceSearchMatch(
                            pdfPath: entry.doc.path,
                            fileName: entry.fileName,
                            pageIndex: pageIdx,
                            snippet: snippet
                        ))
                        if matches.count >= maxResults { return matches }
                    }
                } else {
                    if canUseFoldedBloom {
                        let pageBloom = meta.ensureFoldedBloom(for: pageText)
                        if (pageBloom & queryBloom) != queryBloom {
                            continue
                        }
                    }
                    if let range = pageText.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) {
                        let snippet = Self.buildSnippet(in: pageText, matchRange: range)
                        matches.append(WorkspaceSearchMatch(
                            pdfPath: entry.doc.path,
                            fileName: entry.fileName,
                            pageIndex: pageIdx,
                            snippet: snippet
                        ))
                        if matches.count >= maxResults { return matches }
                    }
                }
            }
        }
        return matches
    }

    /// Single-pass whitespace collapsing snippet builder preserving exact original output semantics.
    public static func buildSnippet(in text: String, matchRange: Range<String.Index>, contextChars: Int = 36) -> String {
        let startIdx = text.index(matchRange.lowerBound, offsetBy: -contextChars, limitedBy: text.startIndex) ?? text.startIndex
        let endIdx = text.index(matchRange.upperBound, offsetBy: contextChars, limitedBy: text.endIndex) ?? text.endIndex

        let sub = text[startIdx..<endIdx]
        var collapsed = String()
        collapsed.reserveCapacity(sub.utf8.count + 2)

        var lastWasSpace = true // also trims leading spaces
        for scalar in sub.unicodeScalars {
            if scalar == "\n" || scalar == "\r" || scalar == "\t" || scalar == " " {
                if !lastWasSpace {
                    collapsed.append(" ")
                    lastWasSpace = true
                }
            } else {
                collapsed.unicodeScalars.append(scalar)
                lastWasSpace = false
            }
        }
        if lastWasSpace && !collapsed.isEmpty {
            collapsed.removeLast()
        }

        if startIdx > text.startIndex && endIdx < text.endIndex {
            return "…" + collapsed + "…"
        } else if startIdx > text.startIndex {
            return "…" + collapsed
        } else if endIdx < text.endIndex {
            return collapsed + "…"
        }
        return collapsed
    }
}
