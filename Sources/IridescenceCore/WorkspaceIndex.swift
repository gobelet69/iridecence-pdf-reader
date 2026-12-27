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

    private let lock = NSLock()
    private var entries: [String: IndexedDocument] = [:]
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
        let bundleID = Bundle.main.bundleIdentifier ?? "com.iridecence.pdfreader"
        let appDir = caches.appendingPathComponent(bundleID, isDirectory: true)
        try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        return appDir.appendingPathComponent("workspace_index.bin")
    }

    public func upsert(_ doc: IndexedDocument) {
        lock.lock()
        if entries.count < Self.maxItemCount || entries[doc.path] != nil {
            entries[doc.path] = doc
        }
        lock.unlock()
    }

    public func document(forPath path: String) -> IndexedDocument? {
        lock.lock()
        defer { lock.unlock() }
        return entries[path]
    }

    public func allDocuments() -> [IndexedDocument] {
        lock.lock()
        defer { lock.unlock() }
        return Array(entries.values)
    }

    /// Invalidate outstanding writers before releasing the previous workspace.
    @discardableResult
    public func beginWorkspace() -> UUID {
        lock.withLock {
            workspaceGeneration = UUID()
            entries.removeAll()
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

    // MARK: - Binary IRIDX1 Serialization

    public static func serialize(_ docs: [IndexedDocument]) -> Data {
        var data = Data()
        data.append(contentsOf: magicHeader)

        let clampedDocs = docs.prefix(maxItemCount)
        appendUInt32(&data, UInt32(clampedDocs.count))

        for doc in clampedDocs {
            let pathBytes = Array(doc.path.utf8.prefix(maxPathLength))
            appendUInt32(&data, UInt32(pathBytes.count))
            data.append(contentsOf: pathBytes)
            appendUInt64(&data, doc.mtime)
            appendUInt64(&data, doc.fileSize)

            let clampedPages = doc.pageTexts.prefix(maxPageCount)
            appendUInt32(&data, UInt32(clampedPages.count))

            for pageText in clampedPages {
                let textBytes = Array(pageText.utf8.prefix(maxPageTextLength))
                appendUInt32(&data, UInt32(textBytes.count))
                data.append(contentsOf: textBytes)
            }
        }
        return data
    }

    public static func deserialize(_ data: Data) -> [IndexedDocument]? {
        deserialize(data, matchingPath: { $0 })
    }

    private static func deserialize(_ data: Data, matchingPath: (String) -> String?) -> [IndexedDocument]? {
        guard data.count >= 10 else { return nil }
        let header = Array(data.prefix(6))
        guard header == magicHeader else { return nil }

        var offset = 6
        guard let countU32 = readUInt32(data, offset: &offset) else { return nil }
        let count = Int(countU32)
        guard count <= maxItemCount else { return nil }

        var result: [IndexedDocument] = []
        result.reserveCapacity(min(count, 1024))

        for _ in 0..<count {
            guard !Task.isCancelled else { return nil }
            guard let pathLenU32 = readUInt32(data, offset: &offset) else { return nil }
            let pathLen = Int(pathLenU32)
            guard pathLen <= maxPathLength, offset + pathLen <= data.count else { return nil }
            let pathSlice = data.subdata(in: offset..<(offset + pathLen))
            offset += pathLen
            guard let path = String(data: pathSlice, encoding: .utf8) else { return nil }

            guard let mtime = readUInt64(data, offset: &offset),
                  let fileSize = readUInt64(data, offset: &offset),
                  let pageCountU32 = readUInt32(data, offset: &offset) else {
                return nil
            }
            let pageCount = Int(pageCountU32)
            guard pageCount <= maxPageCount else { return nil }

            let matchedPath = matchingPath(path)
            var pages: [String] = []
            if matchedPath != nil { pages.reserveCapacity(min(pageCount, 256)) }

            for _ in 0..<pageCount {
                guard !Task.isCancelled else { return nil }
                guard let textLenU32 = readUInt32(data, offset: &offset) else { return nil }
                let textLen = Int(textLenU32)
                guard textLen <= maxPageTextLength, offset + textLen <= data.count else { return nil }
                if matchedPath != nil {
                    let bytes = data[offset..<(offset + textLen)]
                    guard let page = String(bytes: bytes, encoding: .utf8) else { return nil }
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

    public func saveToDisk(url: URL = WorkspaceIndex.defaultCacheURL()) {
        let docs = allDocuments()
        let data = Self.serialize(docs)
        try? data.write(to: url, options: .atomic)
    }

    public func loadFromDisk(url: URL = WorkspaceIndex.defaultCacheURL()) {
        guard let data = try? Data(contentsOf: url),
              let docs = Self.deserialize(data) else {
            return
        }
        lock.lock()
        for d in docs {
            entries[d.path] = d
        }
        lock.unlock()
    }

    // MARK: - Incremental Indexing & Search

    public func indexWorkspaceDirectory(_ rootPath: String, generation: UUID,
                                        legacyCache: URL = WorkspaceIndex.defaultCacheURL()) {
        // Long-lived utility tasks can scan many roots before their outer pool drains.
        // Release temporary directory metadata and cache mappings after each root.
        autoreleasepool {
            indexLocalPDFs(rootPath, generation: generation, legacyCache: legacyCache)
        }
    }

    private func indexLocalPDFs(_ rootPath: String, generation: UUID, legacyCache: URL) {
        guard isCurrent(generation) else { return }
        let pdfPaths = WorkspaceNode.collectAllPDFPaths(in: rootPath, onlyLocallyAvailable: true)
        guard isCurrent(generation) else { return }

        // Match the exact files the workspace exposes, including linked folders.
        // Decode page text only for those files when reading the old combined cache.
        func logicalPath(_ path: String) -> String {
            UIConstants.stripPrivatePrefix(URL(fileURLWithPath: path).standardizedFileURL.path)
        }
        var pathsByIdentity: [String: String] = [:]
        for path in pdfPaths {
            guard isCurrent(generation) else { return }
            pathsByIdentity[UIConstants.canonicalPath(path)] = path
            pathsByIdentity[logicalPath(path)] = path
        }
        let cache = Self.workspaceCacheURL(root: rootPath, legacyCache: legacyCache)
        func load(_ file: URL) -> [IndexedDocument]? {
            guard let data = try? Data(contentsOf: file, options: .alwaysMapped) else { return nil }
            return Self.deserialize(data) { path in
                pathsByIdentity[logicalPath(path)]
            }
        }

        let saved = load(cache)
        let documents = saved ?? load(legacyCache) ?? []
        guard merge(documents, generation: generation) else { return }
        var changed = saved == nil && !documents.isEmpty

        for path in pdfPaths {
            guard isCurrent(generation) else { return }
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { continue }
            let seconds = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            // Preserve the on-disk UInt64 field and store dates before 1970 without trapping.
            let mtime = UInt64(bitPattern: Int64(exactly: seconds.rounded(.towardZero)) ?? 0)
            let size = (attrs[.size] as? UInt64) ?? 0
            if let existing = document(forPath: path), existing.mtime == mtime && existing.fileSize == size { continue }

            autoreleasepool {
                guard let pdf = PDFDocument(url: URL(fileURLWithPath: path)), !pdf.isLocked else { return }
                let pageCount = min(pdf.pageCount, Self.maxPageCount)
                var pageTexts: [String] = []
                pageTexts.reserveCapacity(pageCount)
                for index in 0..<pageCount {
                    guard !Task.isCancelled else { return }
                    let text = pdf.page(at: index)?.string ?? ""
                    if text.utf8.count > Self.maxPageTextLength {
                        pageTexts.append(String(text.prefix(Self.maxPageTextLength / 2)))
                    } else {
                        pageTexts.append(text)
                    }
                }
                let document = IndexedDocument(path: path, mtime: mtime, fileSize: size, pageTexts: pageTexts)
                if merge(CollectionOfOne(document), generation: generation) { changed = true }
            }
        }

        if changed { saveWorkspaceCache(at: cache, generation: generation) }
    }

    private func isCurrent(_ generation: UUID) -> Bool {
        !Task.isCancelled && lock.withLock { workspaceGeneration == generation }
    }

    private func merge(_ documents: some Sequence<IndexedDocument>, generation: UUID) -> Bool {
        lock.withLock {
            guard !Task.isCancelled, workspaceGeneration == generation else { return false }
            for document in documents where entries.count < Self.maxItemCount || entries[document.path] != nil {
                entries[document.path] = document
            }
            return true
        }
    }

    private func saveWorkspaceCache(at url: URL, generation: UUID) {
        let snapshot: [IndexedDocument]? = lock.withLock {
            guard workspaceGeneration == generation, !Task.isCancelled else { return nil }
            return Array(entries.values)
        }
        guard let snapshot else { return }
        let temporary = url.appendingPathExtension(UUID().uuidString + ".tmp")
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try Self.serialize(snapshot).write(to: temporary)
            lock.withLock {
                // Commit only if this workspace still owns the index. The write
                // itself stays outside the lock so switching remains immediate.
                guard workspaceGeneration == generation, !Task.isCancelled else { return }
                _ = rename(temporary.path, url.path)
            }
        } catch {
            // Search remains available from memory when caching is unavailable.
        }
    }

    public func search(_ query: String, maxResults: Int = 50, within root: String? = nil) -> [WorkspaceSearchMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let docs = allDocuments().sorted { $0.path < $1.path }
        let slashes = CharacterSet(charactersIn: "/")
        let scope: (logicalPrefix: String, canonicalPrefix: String)? = root.flatMap { root in
            let canonical = UIConstants.canonicalPath(root).trimmingCharacters(in: slashes)
            guard !canonical.isEmpty else { return nil }
            let logical = URL(fileURLWithPath: root).standardizedFileURL.path.trimmingCharacters(in: slashes)
            return (logical + "/", canonical + "/")
        }
        var matches: [WorkspaceSearchMatch] = []

        for doc in docs {
            guard !Task.isCancelled else { return [] }
            if let scope {
                let logicalPath = URL(fileURLWithPath: doc.path).standardizedFileURL.path.trimmingCharacters(in: slashes)
                if !logicalPath.hasPrefix(scope.logicalPrefix) {
                    let canonicalPath = UIConstants.canonicalPath(doc.path).trimmingCharacters(in: slashes)
                    guard canonicalPath.hasPrefix(scope.canonicalPrefix) else { continue }
                }
            }
            let fileName = URL(fileURLWithPath: doc.path).lastPathComponent
            for (pageIdx, pageText) in doc.pageTexts.enumerated() {
                guard !Task.isCancelled else { return [] }
                if let range = pageText.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) {
                    let snippet = Self.buildSnippet(in: pageText, matchRange: range)
                    matches.append(WorkspaceSearchMatch(
                        pdfPath: doc.path,
                        fileName: fileName,
                        pageIndex: pageIdx,
                        snippet: snippet
                    ))
                    if matches.count >= maxResults {
                        return matches
                    }
                }
            }
        }
        return matches
    }

    public static func buildSnippet(in text: String, matchRange: Range<String.Index>, contextChars: Int = 36) -> String {
        let startIdx = text.index(matchRange.lowerBound, offsetBy: -contextChars, limitedBy: text.startIndex) ?? text.startIndex
        let endIdx = text.index(matchRange.upperBound, offsetBy: contextChars, limitedBy: text.endIndex) ?? text.endIndex

        var snippet = String(text[startIdx..<endIdx])
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")

        while snippet.contains("  ") {
            snippet = snippet.replacingOccurrences(of: "  ", with: " ")
        }
        snippet = snippet.trimmingCharacters(in: .whitespaces)
        if startIdx > text.startIndex {
            snippet = "…" + snippet
        }
        if endIdx < text.endIndex {
            snippet = snippet + "…"
        }
        return snippet
    }

    // MARK: - Little-Endian Helpers

    private static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt64(_ data: inout Data, _ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func readUInt32(_ data: Data, offset: inout Int) -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        var value: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &value) { dest in
            data.copyBytes(to: dest, from: offset..<(offset + 4))
        }
        offset += 4
        return UInt32(littleEndian: value)
    }

    private static func readUInt64(_ data: Data, offset: inout Int) -> UInt64? {
        guard offset + 8 <= data.count else { return nil }
        var value: UInt64 = 0
        _ = withUnsafeMutableBytes(of: &value) { dest in
            data.copyBytes(to: dest, from: offset..<(offset + 8))
        }
        offset += 8
        return UInt64(littleEndian: value)
    }
}
