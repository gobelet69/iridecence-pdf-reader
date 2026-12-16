import CryptoKit
import Darwin
import Foundation
import PDFKit
#if canImport(IridescenceNativeCore)
import IridescenceNativeCore
#endif

public extension Notification.Name {
    static let iridescenceIndexStateDidChange = Notification.Name("IridescenceIndexStateDidChange")
}

public enum WorkspaceIndexingPhase: String, Sendable, Equatable {
    case idle
    case disabled
    case scanning
    case loadingCache
    case indexing
    case finalizing
    case ready
    case cancelled
    case failed

    public var isBusy: Bool {
        switch self {
        case .scanning, .loadingCache, .indexing, .finalizing:
            return true
        case .idle, .disabled, .ready, .cancelled, .failed:
            return false
        }
    }
}

public enum WorkspaceIndexingEngine: String, Sendable, Equatable {
    case none
    case cached
    case helper
    case inProcess

    public var displayName: String {
        switch self {
        case .none:
            return "Idle"
        case .cached:
            return "Cache (mmap)"
        case .helper:
            return "Helper"
        case .inProcess:
            return "In-Process"
        }
    }
}

public struct WorkspaceIndexSnapshot: Sendable, Equatable {
    public var phase: WorkspaceIndexingPhase
    public var workspaceRoot: String?
    public var totalFiles: Int
    public var processedFiles: Int
    public var cachedFiles: Int
    public var parsedFiles: Int
    public var skippedCloudFiles: Int
    public var skippedOversizedFiles: Int
    public var indexedDocuments: Int
    public var indexedPages: Int
    public var currentFileName: String?
    public var engine: WorkspaceIndexingEngine
    public var workspaceCacheBytes: UInt64
    public var totalCacheBytes: UInt64
    public var lastCompletedAt: Date?
    public var lastDurationSeconds: TimeInterval?
    public var errorMessage: String?

    public init(
        phase: WorkspaceIndexingPhase = .idle,
        workspaceRoot: String? = nil,
        totalFiles: Int = 0,
        processedFiles: Int = 0,
        cachedFiles: Int = 0,
        parsedFiles: Int = 0,
        skippedCloudFiles: Int = 0,
        skippedOversizedFiles: Int = 0,
        indexedDocuments: Int = 0,
        indexedPages: Int = 0,
        currentFileName: String? = nil,
        engine: WorkspaceIndexingEngine = .none,
        workspaceCacheBytes: UInt64 = 0,
        totalCacheBytes: UInt64 = 0,
        lastCompletedAt: Date? = nil,
        lastDurationSeconds: TimeInterval? = nil,
        errorMessage: String? = nil
    ) {
        self.phase = phase
        self.workspaceRoot = workspaceRoot
        self.totalFiles = totalFiles
        self.processedFiles = processedFiles
        self.cachedFiles = cachedFiles
        self.parsedFiles = parsedFiles
        self.skippedCloudFiles = skippedCloudFiles
        self.skippedOversizedFiles = skippedOversizedFiles
        self.indexedDocuments = indexedDocuments
        self.indexedPages = indexedPages
        self.currentFileName = currentFileName
        self.engine = engine
        self.workspaceCacheBytes = workspaceCacheBytes
        self.totalCacheBytes = totalCacheBytes
        self.lastCompletedAt = lastCompletedAt
        self.lastDurationSeconds = lastDurationSeconds
        self.errorMessage = errorMessage
    }

    public static let idle = WorkspaceIndexSnapshot()

    public var progressFraction: Double {
        if totalFiles > 0 {
            return min(1.0, max(0.0, Double(processedFiles) / Double(totalFiles)))
        }
        return phase == .ready ? 1.0 : 0.0
    }

    public var isBusy: Bool {
        phase.isBusy
    }
}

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

/// Binary `IRIDX1` workspace full-text search index backed by contiguous UTF-8 slabs,
/// zero-copy `mmap` cache loading, 64-bit bigram Bloom filters, and NEON SIMD search
/// with strict defensive DoS bounds (Rule 3.2).
public final class WorkspaceIndex: @unchecked Sendable {
    public static let shared = WorkspaceIndex()

    public static let magicHeader: [UInt8] = Array("IRIDX1".utf8)
    public static let maxItemCount: Int = 50_000
    public static let maxPathLength: Int = 4_096
    public static let maxPageCount: Int = 25_000
    public static let maxPageTextLength: Int = 5_000_000

    #if canImport(IridescenceNativeCore)
    private final class NativeDocEntry {
        let docIdx: UInt32
        let path: String
        let fileName: String
        let logicalPathTrimmedUTF8: [UInt8]
        lazy var canonicalPathTrimmedUTF8: [UInt8] = {
            Array(UIConstants.canonicalPath(path).trimmingCharacters(in: Self.slashSet).utf8)
        }()
        let mtime: UInt64
        let fileSize: UInt64
        let pageCount: Int

        private static let slashSet = CharacterSet(charactersIn: "/")

        init(docIdx: UInt32, path: String, mtime: UInt64, fileSize: UInt64, pageCount: Int) {
            self.docIdx = docIdx
            self.path = path
            self.fileName = UIConstants.fastLastPathComponent(path)
            self.logicalPathTrimmedUTF8 = Array(
                UIConstants.fastStandardizedLogicalPath(path).trimmingCharacters(in: Self.slashSet).utf8
            )
            self.mtime = mtime
            self.fileSize = fileSize
            self.pageCount = pageCount
        }
    }

    private var nativeIndex: OpaquePointer?
    private var nativeEntries: [String: NativeDocEntry] = [:]
    private var sortedNativeCache: [NativeDocEntry] = []
    private var sortedDocIndicesCache: [UInt32] = []
    private var entriesByDocIdx: [NativeDocEntry?] = []
    private var unreferencedNativeDocs: Int = 0
    #endif

    // Pure-Swift fallback types retained for non-C builds.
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
    private var activeHelperCancelByGen: [UUID: @Sendable () -> Void] = [:]
    private var statusSnapshot = WorkspaceIndexSnapshot.idle
    private var lastProgressNotifyTime: CFAbsoluteTime = 0

    public var snapshot: WorkspaceIndexSnapshot {
        lock.withLock { statusSnapshot }
    }

    private func updateSnapshot(forceNotify: Bool = false, _ mutate: (inout WorkspaceIndexSnapshot) -> Void) {
        let shouldNotify: Bool = lock.withLock {
            let oldPhase = statusSnapshot.phase
            mutate(&statusSnapshot)
            let now = CFAbsoluteTimeGetCurrent()
            let reachedEnd = statusSnapshot.totalFiles > 0 && statusSnapshot.processedFiles >= statusSnapshot.totalFiles
            if forceNotify || statusSnapshot.phase != oldPhase || reachedEnd || (now - lastProgressNotifyTime) >= 0.08 {
                lastProgressNotifyTime = now
                return true
            }
            return false
        }
        if shouldNotify {
            if Thread.isMainThread {
                NotificationCenter.default.post(name: .iridescenceIndexStateDidChange, object: self)
            } else {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .iridescenceIndexStateDidChange, object: self)
                }
            }
        }
    }

    public init() {
        #if canImport(IridescenceNativeCore)
        self.nativeIndex = ir_index_create()
        #endif
    }

    deinit {
        #if canImport(IridescenceNativeCore)
        if let idx = nativeIndex {
            ir_index_destroy(idx)
            nativeIndex = nil
        }
        #endif
    }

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

    #if canImport(IridescenceNativeCore)
    @discardableResult
    private static func appendNativeDoc(_ idx: OpaquePointer, doc: IndexedDocument) -> UInt32? {
        let loaded = appendNativeDocBuffers(idx, path: doc.path, mtime: doc.mtime, fileSize: doc.fileSize, pageTexts: doc.pageTexts)
        return loaded
    }

    @discardableResult
    private static func appendNativeDocBuffers(_ idx: OpaquePointer, path: String, mtime: UInt64, fileSize: UInt64, pageTexts: [String]) -> UInt32? {
        let clampedPages = min(pageTexts.count, maxPageCount)
        var ptrs: [UnsafePointer<UInt8>?] = Array(repeating: nil, count: clampedPages)
        var lens: [UInt32] = Array(repeating: 0, count: clampedPages)
        var offsets: [Int] = Array(repeating: 0, count: clampedPages)

        var totalEstimate = 0
        for p in pageTexts.prefix(clampedPages) { totalEstimate += min(p.utf8.count, maxPageTextLength) }
        var flat: [UInt8] = []
        flat.reserveCapacity(max(totalEstimate, 1))

        for i in 0..<clampedPages {
            let off = flat.count
            offsets[i] = off
            Self.appendUTF8Safe(pageTexts[i], maxBytes: maxPageTextLength, into: &flat)
            lens[i] = UInt32(flat.count - off)
        }

        var pathBytes = Array(path.utf8.prefix(maxPathLength))
        let added: Int32 = flat.withUnsafeBufferPointer { flatBuf in
            let base = flatBuf.baseAddress
            for i in 0..<clampedPages {
                ptrs[i] = (lens[i] > 0) ? base?.advanced(by: offsets[i]) : nil
            }
            return pathBytes.withUnsafeMutableBufferPointer { pBuf in
                let pPtr = UnsafePointer<CChar>(OpaquePointer(pBuf.baseAddress))
                return ptrs.withUnsafeBufferPointer { ptrArr in
                    lens.withUnsafeBufferPointer { lenArr in
                        ir_index_add_doc(
                            idx,
                            pPtr,
                            UInt32(pBuf.count),
                            mtime,
                            fileSize,
                            ptrArr.baseAddress,
                            lenArr.baseAddress,
                            UInt32(clampedPages)
                        )
                    }
                }
            }
        }
        return added >= 0 ? UInt32(added) : nil
    }

    private static func materializeDoc(native: OpaquePointer, entry: NativeDocEntry) -> IndexedDocument {
        var pages: [String] = []
        pages.reserveCapacity(entry.pageCount)
        for p in 0..<entry.pageCount {
            var ptr: UnsafePointer<UInt8>?
            var len: UInt32 = 0
            var flags: UInt8 = 0
            if ir_index_get_page_slice(native, entry.docIdx, UInt32(p), &ptr, &len, &flags) == 0,
               len > 0,
               let base = ptr {
                let buf = UnsafeBufferPointer(start: base, count: Int(len))
                pages.append(String(decoding: buf, as: UTF8.self))
            } else {
                pages.append("")
            }
        }
        return IndexedDocument(
            path: entry.path,
            mtime: entry.mtime,
            fileSize: entry.fileSize,
            pageTexts: pages
        )
    }

    private static func decodeDocPath(native: OpaquePointer, docIdx: UInt32) -> (path: String, mtime: UInt64, fileSize: UInt64, pageCount: Int)? {
        var pathPtr: UnsafePointer<CChar>?
        var pathLen: UInt32 = 0
        var mtime: UInt64 = 0
        var fileSize: UInt64 = 0
        var firstPage: UInt32 = 0
        var pageCount: UInt32 = 0
        guard ir_index_get_doc_meta(native, docIdx, &pathPtr, &pathLen, &mtime, &fileSize, &firstPage, &pageCount) == 0,
              let base = pathPtr else {
            return nil
        }
        let u8Ptr = UnsafeRawPointer(base).assumingMemoryBound(to: UInt8.self)
        let path = String(decoding: UnsafeBufferPointer(start: u8Ptr, count: Int(pathLen)), as: UTF8.self)
        return (path, mtime, fileSize, Int(pageCount))
    }

    private func rebuildSortedNativeIfNeededLocked() {
        guard isSortedDirty else { return }
        sortedNativeCache = nativeEntries.values.sorted { $0.path < $1.path }
        sortedDocIndicesCache = sortedNativeCache.map(\.docIdx)
        if let idx = nativeIndex {
            let total = Int(ir_index_doc_count(idx))
            entriesByDocIdx = Array(repeating: nil, count: total)
            for entry in sortedNativeCache {
                let d = Int(entry.docIdx)
                if d < entriesByDocIdx.count {
                    entriesByDocIdx[d] = entry
                }
            }
        }
        isSortedDirty = false
    }

    private func appendDocPagesLocked(_ idx: OpaquePointer, from src: OpaquePointer, srcDocIdx: UInt32, resolvedPath: String, mtime: UInt64, fileSize: UInt64, pageCount: Int) -> UInt32? {
        var ptrs: [UnsafePointer<UInt8>?] = Array(repeating: nil, count: pageCount)
        var lens: [UInt32] = Array(repeating: 0, count: pageCount)
        for p in 0..<pageCount {
            var pPtr: UnsafePointer<UInt8>?
            var pLen: UInt32 = 0
            var flags: UInt8 = 0
            if ir_index_get_page_slice(src, srcDocIdx, UInt32(p), &pPtr, &pLen, &flags) == 0 {
                ptrs[p] = pPtr
                lens[p] = pLen
            }
        }
        var pathBytes = Array(resolvedPath.utf8.prefix(Self.maxPathLength))
        let added = pathBytes.withUnsafeMutableBufferPointer { pBuf in
            let cPath = UnsafePointer<CChar>(OpaquePointer(pBuf.baseAddress))
            return ptrs.withUnsafeBufferPointer { ptrArr in
                lens.withUnsafeBufferPointer { lenArr in
                    ir_index_add_doc(
                        idx,
                        cPath,
                        UInt32(pBuf.count),
                        mtime,
                        fileSize,
                        ptrArr.baseAddress,
                        lenArr.baseAddress,
                        UInt32(pageCount)
                    )
                }
            }
        }
        return added >= 0 ? UInt32(added) : nil
    }
    #endif

    public func upsert(_ doc: IndexedDocument) {
        #if canImport(IridescenceNativeCore)
        lock.lock()
        defer { lock.unlock() }
        guard let idx = nativeIndex else { return }
        guard nativeEntries.count < Self.maxItemCount || nativeEntries[doc.path] != nil else { return }
        if nativeEntries[doc.path] != nil {
            unreferencedNativeDocs += 1
        }
        if let docIdx = Self.appendNativeDoc(idx, doc: doc) {
            nativeEntries[doc.path] = NativeDocEntry(
                docIdx: docIdx,
                path: doc.path,
                mtime: doc.mtime,
                fileSize: doc.fileSize,
                pageCount: min(doc.pageTexts.count, Self.maxPageCount)
            )
            isSortedDirty = true
        }
        #else
        let entry = IndexedEntry(doc: doc)
        lock.lock()
        if entries.count < Self.maxItemCount || entries[doc.path] != nil {
            entries[doc.path] = entry
            isSortedDirty = true
        }
        lock.unlock()
        #endif
    }

    public func document(forPath path: String) -> IndexedDocument? {
        #if canImport(IridescenceNativeCore)
        lock.lock()
        defer { lock.unlock() }
        guard let idx = nativeIndex, let entry = nativeEntries[path] else { return nil }
        return Self.materializeDoc(native: idx, entry: entry)
        #else
        lock.lock()
        defer { lock.unlock() }
        return entries[path]?.doc
        #endif
    }

    public func allDocuments() -> [IndexedDocument] {
        #if canImport(IridescenceNativeCore)
        lock.lock()
        defer { lock.unlock() }
        guard let idx = nativeIndex else { return [] }
        return nativeEntries.values.map { Self.materializeDoc(native: idx, entry: $0) }
        #else
        lock.lock()
        defer { lock.unlock() }
        return entries.values.map(\.doc)
        #endif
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
    private static var allowPressureRelief: Bool {
        ProcessInfo.processInfo.environment["IRIDESCENCE_PRESSURE_RELIEF"] != "0"
    }

    @discardableResult
    public func beginWorkspace() -> UUID {
        let (gen, shouldRelieve, pendingCancels): (UUID, Bool, [@Sendable () -> Void]) = lock.withLock {
            let cancels = Array(activeHelperCancelByGen.values)
            activeHelperCancelByGen.removeAll()
            workspaceGeneration = UUID()
            #if canImport(IridescenceNativeCore)
            let hadData = !nativeEntries.isEmpty || (nativeIndex.map { ir_index_slab_bytes($0) > 0 } ?? false)
            if let idx = nativeIndex {
                ir_index_clear(idx)
            }
            nativeEntries.removeAll(keepingCapacity: false)
            sortedNativeCache.removeAll(keepingCapacity: false)
            sortedDocIndicesCache.removeAll(keepingCapacity: false)
            entriesByDocIdx.removeAll(keepingCapacity: false)
            unreferencedNativeDocs = 0
            #else
            let hadData = !entries.isEmpty
            entries.removeAll(keepingCapacity: false)
            sortedEntriesCache.removeAll(keepingCapacity: false)
            #endif
            isSortedDirty = false
            return (workspaceGeneration, hadData, cancels)
        }
        for cancel in pendingCancels {
            cancel()
        }
        #if canImport(IridescenceNativeCore)
        if shouldRelieve && Self.allowPressureRelief {
            if Thread.isMainThread {
                DispatchQueue.global(qos: .utility).async { ir_malloc_pressure_relief() }
            } else {
                ir_malloc_pressure_relief()
            }
        }
        #endif
        return gen
    }

    public func clear() {
        beginWorkspace()
    }

    public func currentMemoryStats() -> (documents: Int, pages: Int) {
        lock.withLock {
            #if canImport(IridescenceNativeCore)
            let docs = nativeEntries.count
            let pages = nativeEntries.values.reduce(0) { $0 + $1.pageCount }
            return (docs, pages)
            #else
            let docs = entries.count
            let pages = entries.values.reduce(0) { $0 + $1.doc.pageTexts.count }
            return (docs, pages)
            #endif
        }
    }

    public static func workspaceCacheFileURL(
        forRoot rootPath: String,
        legacyCache: URL = defaultCacheURL()
    ) -> URL {
        workspaceCacheURL(root: rootPath, legacyCache: legacyCache)
    }

    public static func cacheDiskUsage(
        forWorkspaceRoot rootPath: String?,
        legacyCache: URL = defaultCacheURL()
    ) -> (workspaceBytes: UInt64, totalBytes: UInt64) {
        let fm = FileManager.default
        let workspaceBytes: UInt64
        if let rootPath, !rootPath.isEmpty {
            let wsURL = workspaceCacheURL(root: rootPath, legacyCache: legacyCache)
            let attrs = try? fm.attributesOfItem(atPath: wsURL.path)
            workspaceBytes = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        } else {
            workspaceBytes = 0
        }

        var totalBytes: UInt64 = 0
        if let legacyAttrs = try? fm.attributesOfItem(atPath: legacyCache.path),
           let legacySize = (legacyAttrs[.size] as? NSNumber)?.uint64Value {
            totalBytes &+= legacySize
        }

        let dirURL = workspaceCacheDirectory(beside: legacyCache)
        if let files = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for fileURL in files {
                if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                   vals.isRegularFile == true,
                   let size = vals.fileSize, size > 0 {
                    totalBytes &+= UInt64(size)
                }
            }
        }
        return (workspaceBytes, totalBytes)
    }

    public func removeWorkspaceCache(
        forRoot rootPath: String,
        legacyCache: URL = defaultCacheURL()
    ) {
        let wsURL = Self.workspaceCacheURL(root: rootPath, legacyCache: legacyCache)
        try? FileManager.default.removeItem(at: wsURL)
        refreshCacheMetrics(workspaceRoot: rootPath, legacyCache: legacyCache)
    }

    public func clearAllCaches(
        workspaceRoot: String? = nil,
        isEnabled: Bool = SettingsManager.shared.deepWorkspaceSearch,
        legacyCache: URL = defaultCacheURL()
    ) {
        beginWorkspace()
        try? FileManager.default.removeItem(at: legacyCache)
        try? FileManager.default.removeItem(at: Self.workspaceCacheDirectory(beside: legacyCache))
        updateSnapshot(forceNotify: true) { snap in
            snap = WorkspaceIndexSnapshot(
                phase: isEnabled ? .idle : .disabled,
                workspaceRoot: workspaceRoot,
                totalFiles: 0,
                processedFiles: 0,
                cachedFiles: 0,
                parsedFiles: 0,
                skippedCloudFiles: 0,
                skippedOversizedFiles: 0,
                indexedDocuments: 0,
                indexedPages: 0,
                currentFileName: nil,
                engine: .none,
                workspaceCacheBytes: 0,
                totalCacheBytes: 0,
                lastCompletedAt: nil,
                lastDurationSeconds: nil,
                errorMessage: nil
            )
        }
    }

    public func markIndexingQueued(workspaceRoot: String, generation: UUID) {
        updateSnapshot(forceNotify: true) { snap in
            guard workspaceGeneration == generation else { return }
            snap.phase = .scanning
            snap.workspaceRoot = workspaceRoot
            snap.totalFiles = 0
            snap.processedFiles = 0
            snap.cachedFiles = 0
            snap.parsedFiles = 0
            snap.skippedCloudFiles = 0
            snap.skippedOversizedFiles = 0
            snap.currentFileName = nil
            snap.engine = .none
            snap.errorMessage = nil
        }
    }

    public func markDisabled(
        workspaceRoot: String?,
        legacyCache: URL = defaultCacheURL()
    ) {
        let disk = Self.cacheDiskUsage(forWorkspaceRoot: workspaceRoot, legacyCache: legacyCache)
        updateSnapshot(forceNotify: true) { snap in
            snap.phase = .disabled
            snap.workspaceRoot = workspaceRoot
            snap.totalFiles = 0
            snap.processedFiles = 0
            snap.cachedFiles = 0
            snap.parsedFiles = 0
            snap.skippedCloudFiles = 0
            snap.skippedOversizedFiles = 0
            snap.indexedDocuments = 0
            snap.indexedPages = 0
            snap.currentFileName = nil
            snap.engine = .none
            snap.workspaceCacheBytes = disk.workspaceBytes
            snap.totalCacheBytes = disk.totalBytes
            snap.errorMessage = nil
        }
    }

    public func markIdle(
        workspaceRoot: String? = nil,
        legacyCache: URL = defaultCacheURL()
    ) {
        let mem = currentMemoryStats()
        let disk = Self.cacheDiskUsage(forWorkspaceRoot: workspaceRoot, legacyCache: legacyCache)
        updateSnapshot(forceNotify: true) { snap in
            snap.phase = .idle
            snap.workspaceRoot = workspaceRoot
            snap.totalFiles = 0
            snap.processedFiles = 0
            snap.cachedFiles = 0
            snap.parsedFiles = 0
            snap.skippedCloudFiles = 0
            snap.skippedOversizedFiles = 0
            snap.indexedDocuments = mem.documents
            snap.indexedPages = mem.pages
            snap.currentFileName = nil
            snap.engine = .none
            snap.workspaceCacheBytes = disk.workspaceBytes
            snap.totalCacheBytes = disk.totalBytes
            snap.errorMessage = nil
        }
    }

    public func cancelActiveIndexing(
        workspaceRoot: String? = nil,
        legacyCache: URL = defaultCacheURL()
    ) {
        let pendingCancels: [@Sendable () -> Void] = lock.withLock {
            let cancels = Array(activeHelperCancelByGen.values)
            activeHelperCancelByGen.removeAll()
            workspaceGeneration = UUID()
            return cancels
        }
        for cancel in pendingCancels {
            cancel()
        }
        let mem = currentMemoryStats()
        let effectiveRoot = workspaceRoot ?? snapshot.workspaceRoot
        let disk = Self.cacheDiskUsage(forWorkspaceRoot: effectiveRoot, legacyCache: legacyCache)
        updateSnapshot(forceNotify: true) { snap in
            snap.phase = .cancelled
            snap.workspaceRoot = effectiveRoot
            snap.indexedDocuments = mem.documents
            snap.indexedPages = mem.pages
            snap.currentFileName = nil
            snap.workspaceCacheBytes = disk.workspaceBytes
            snap.totalCacheBytes = disk.totalBytes
        }
    }

    public func refreshCacheMetrics(
        workspaceRoot: String? = nil,
        legacyCache: URL = defaultCacheURL()
    ) {
        let mem = currentMemoryStats()
        let effectiveRoot = workspaceRoot ?? snapshot.workspaceRoot
        let disk = Self.cacheDiskUsage(forWorkspaceRoot: effectiveRoot, legacyCache: legacyCache)
        updateSnapshot(forceNotify: true) { snap in
            if snap.workspaceRoot == nil, let workspaceRoot {
                snap.workspaceRoot = workspaceRoot
            }
            if !snap.isBusy {
                snap.indexedDocuments = mem.documents
                snap.indexedPages = mem.pages
            }
            snap.workspaceCacheBytes = disk.workspaceBytes
            snap.totalCacheBytes = disk.totalBytes
        }
    }

    /// Test helper to update snapshot deterministically when exercising UI synchronization.
    internal func setSnapshotForTesting(_ newSnapshot: WorkspaceIndexSnapshot) {
        updateSnapshot(forceNotify: true) { snap in
            snap = newSnapshot
        }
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
        #if canImport(IridescenceNativeCore)
        let data: Data? = lock.withLock {
            guard let idx = nativeIndex else { return nil }
            rebuildSortedNativeIfNeededLocked()
            let docIndices = sortedDocIndicesCache
            var outBuf: UnsafeMutablePointer<UInt8>?
            var outLen: Int = 0
            let rc = docIndices.withUnsafeBufferPointer { arr in
                ir_index_serialize_subset_iridx1(idx, arr.baseAddress, UInt32(arr.count), &outBuf, &outLen)
            }
            guard rc == 0, let buf = outBuf else { return nil }
            return Data(bytesNoCopy: buf, count: outLen, deallocator: .custom { ptr, _ in ir_free(ptr) })
        }
        if let data {
            try? data.write(to: url, options: .atomic)
        }
        #else
        let docs = allDocuments()
        let data = Self.serialize(docs)
        try? data.write(to: url, options: .atomic)
        #endif
    }

    public func loadFromDisk(url: URL = WorkspaceIndex.defaultCacheURL()) {
        #if canImport(IridescenceNativeCore)
        guard let tmpIdx = ir_index_create() else { return }
        let loaded = url.path.withCString { cPath in
            ir_index_load_iridx1_mmap(tmpIdx, cPath)
        }
        guard loaded == 0 else {
            ir_index_destroy(tmpIdx)
            return
        }
        let docCount = ir_index_doc_count(tmpIdx)
        lock.lock()
        defer { lock.unlock() }
        if nativeEntries.isEmpty, let oldIdx = nativeIndex {
            // Fast path: swap zero-copy mmap index directly without copying any pages to heap!
            ir_index_destroy(oldIdx)
            nativeIndex = tmpIdx
            for d in 0..<docCount {
                guard let meta = Self.decodeDocPath(native: tmpIdx, docIdx: d) else { continue }
                nativeEntries[meta.path] = NativeDocEntry(
                    docIdx: d,
                    path: meta.path,
                    mtime: meta.mtime,
                    fileSize: meta.fileSize,
                    pageCount: meta.pageCount
                )
            }
            isSortedDirty = true
        } else if let idx = nativeIndex {
            for d in 0..<docCount {
                guard let meta = Self.decodeDocPath(native: tmpIdx, docIdx: d) else { continue }
                guard nativeEntries.count < Self.maxItemCount || nativeEntries[meta.path] != nil else { continue }
                if nativeEntries[meta.path] != nil { unreferencedNativeDocs += 1 }
                if let newDocIdx = appendDocPagesLocked(idx, from: tmpIdx, srcDocIdx: d, resolvedPath: meta.path, mtime: meta.mtime, fileSize: meta.fileSize, pageCount: meta.pageCount) {
                    nativeEntries[meta.path] = NativeDocEntry(
                        docIdx: newDocIdx,
                        path: meta.path,
                        mtime: meta.mtime,
                        fileSize: meta.fileSize,
                        pageCount: meta.pageCount
                    )
                }
            }
            isSortedDirty = true
            ir_index_destroy(tmpIdx)
        } else {
            ir_index_destroy(tmpIdx)
        }
        #else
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
        #endif
    }

    // MARK: - Incremental Indexing & Search

    public func indexWorkspaceDirectory(
        _ rootPath: String,
        generation: UUID,
        legacyCache: URL = WorkspaceIndex.defaultCacheURL(),
        engineModeOverride: Int? = nil,
        performanceModeOverride: Int? = nil,
        maxFileSizeBytesOverride: UInt64? = nil
    ) {
        let startTime = CFAbsoluteTimeGetCurrent()
        let effectiveEngineMode = engineModeOverride ?? SettingsManager.shared.indexingEngineMode
        let effectivePerfMode = performanceModeOverride ?? SettingsManager.shared.indexingPerformanceMode
        let maxFileSizeBytes = maxFileSizeBytesOverride ?? SettingsManager.shared.indexMaxFileSizeBytes

        guard isCurrent(generation) else { return }
        updateSnapshot(forceNotify: true) { snap in
            snap.phase = .scanning
            snap.workspaceRoot = rootPath
            snap.totalFiles = 0
            snap.processedFiles = 0
            snap.cachedFiles = 0
            snap.parsedFiles = 0
            snap.skippedCloudFiles = 0
            snap.skippedOversizedFiles = 0
            snap.currentFileName = nil
            snap.engine = .none
            snap.errorMessage = nil
        }

        let pdfEntries = WorkspaceNode.collectAllPDFEntries(in: rootPath)
        guard isCurrent(generation) else { return }

        var eligibleEntries: [WorkspaceNode.ScannedPDFEntry] = []
        eligibleEntries.reserveCapacity(pdfEntries.count)
        var skippedCloudFiles = 0
        var skippedOversizedFiles = 0
        for entry in pdfEntries {
            guard isCurrent(generation) else { return }
            if entry.isPlaceholder {
                skippedCloudFiles += 1
                continue
            }
            if maxFileSizeBytes > 0 && entry.fileSize > maxFileSizeBytes {
                skippedOversizedFiles += 1
                continue
            }
            eligibleEntries.append(entry)
        }

        var pathsByIdentity: [String: String] = [:]
        pathsByIdentity.reserveCapacity(eligibleEntries.count * 2)
        for entry in eligibleEntries {
            guard isCurrent(generation) else { return }
            let logical = UIConstants.fastStandardizedLogicalPath(entry.path)
            pathsByIdentity[logical] = entry.path
            let canon = UIConstants.canonicalPath(entry.path)
            if canon != logical {
                pathsByIdentity[canon] = entry.path
            }
        }
        let cache = Self.workspaceCacheURL(root: rootPath, legacyCache: legacyCache)
        let totalEligible = eligibleEntries.count

        updateSnapshot(forceNotify: true) { snap in
            snap.phase = .loadingCache
            snap.workspaceRoot = rootPath
            snap.totalFiles = totalEligible
            snap.processedFiles = 0
            snap.cachedFiles = 0
            snap.parsedFiles = 0
            snap.skippedCloudFiles = skippedCloudFiles
            snap.skippedOversizedFiles = skippedOversizedFiles
        }

        #if canImport(IridescenceNativeCore)
        var changed = false
        let loadedFromWorkspaceCache: Bool = loadNativeCacheFile(cache, pathsByIdentity: pathsByIdentity, generation: generation)
        if !loadedFromWorkspaceCache {
            let loadedLegacy = loadNativeCacheFile(legacyCache, pathsByIdentity: pathsByIdentity, generation: generation)
            if loadedLegacy {
                let count = lock.withLock { nativeEntries.count }
                if count > 0 { changed = true }
            }
        }
        guard isCurrent(generation) else { return }

        var toParse: [WorkspaceNode.ScannedPDFEntry] = []
        toParse.reserveCapacity(64)
        var unchangedKeys: [String] = []
        var staleEntryCount = 0
        lock.lock()
        for entry in eligibleEntries {
            if let existing = nativeEntries[entry.path],
               existing.mtime == entry.mtime && existing.fileSize == entry.fileSize {
                unchangedKeys.append(entry.path)
                continue
            }
            toParse.append(entry)
        }
        staleEntryCount = max(0, nativeEntries.count - unchangedKeys.count)
        let shouldCompactUnref = unreferencedNativeDocs > 0 || staleEntryCount > 0
        lock.unlock()

        var usedEngine: WorkspaceIndexingEngine = totalEligible > 0 ? .cached : .none
        var didFail = false

        if !toParse.isEmpty || changed || shouldCompactUnref {
            let mode = Self.resolveIndexerMode(engineMode: effectiveEngineMode)
            let canUseHelper = (mode == "helper" && Self.externalIndexerExecutableURL() != nil)
                || (mode == "auto" && Self.shouldUseExternalIndexer(toParse: toParse))

            updateSnapshot(forceNotify: true) { snap in
                snap.phase = toParse.isEmpty ? .finalizing : .indexing
                snap.workspaceRoot = rootPath
                snap.totalFiles = totalEligible
                snap.processedFiles = unchangedKeys.count
                snap.cachedFiles = unchangedKeys.count
                snap.parsedFiles = 0
                snap.skippedCloudFiles = skippedCloudFiles
                snap.skippedOversizedFiles = skippedOversizedFiles
                snap.engine = toParse.isEmpty ? .cached : (canUseHelper ? .helper : .inProcess)
            }

            var handledByHelper = false
            if canUseHelper,
               runExternalIndexer(
                   cacheURL: cache,
                   toParse: toParse,
                   unchangedPaths: unchangedKeys,
                   rootPath: rootPath,
                   generation: generation,
                   performanceMode: effectivePerfMode
               ) {
                if isCurrent(generation) {
                    updateSnapshot(forceNotify: true) { snap in
                        snap.phase = .finalizing
                        snap.processedFiles = totalEligible
                        snap.parsedFiles = toParse.count
                        snap.currentFileName = nil
                    }
                    if loadNativeCacheFile(cache, pathsByIdentity: pathsByIdentity, generation: generation, replaceExisting: true) {
                        if Self.allowPressureRelief && !Thread.isMainThread {
                            ir_malloc_pressure_relief()
                        }
                        usedEngine = toParse.isEmpty ? .cached : .helper
                        handledByHelper = true
                    }
                }
            }

            if !handledByHelper, isCurrent(generation) {
                updateSnapshot(forceNotify: true) { snap in
                    snap.phase = toParse.isEmpty ? .finalizing : .indexing
                    snap.engine = toParse.isEmpty ? .cached : .inProcess
                    snap.processedFiles = unchangedKeys.count
                    snap.parsedFiles = 0
                }
                // Architecture A: Stream unchanged + freshly extracted PDFs directly into IRIDX1 .tmp file,
                // rename atomically, and swap into zero-copy mmap (dropping heap slab to 0 bytes).
                if streamUpdateAndReloadNative(
                    cacheURL: cache,
                    toParse: toParse,
                    unchangedPaths: unchangedKeys,
                    pathsByIdentity: pathsByIdentity,
                    generation: generation,
                    performanceMode: effectivePerfMode,
                    unchangedCount: unchangedKeys.count
                ) {
                    if Self.allowPressureRelief && !Thread.isMainThread {
                        ir_malloc_pressure_relief()
                    }
                    usedEngine = toParse.isEmpty ? .cached : .inProcess
                } else if !toParse.isEmpty, isCurrent(generation) {
                    let parsedDocs = parsePDFEntriesInParallel(
                        toParse,
                        generation: generation,
                        performanceMode: effectivePerfMode,
                        unchangedCount: unchangedKeys.count
                    )
                    if !parsedDocs.isEmpty, isCurrent(generation) {
                        if mergeNative(parsedDocs, generation: generation) { changed = true }
                    }
                    if changed, isCurrent(generation) {
                        updateSnapshot(forceNotify: true) { snap in
                            snap.phase = .finalizing
                            snap.currentFileName = nil
                        }
                        saveNativeWorkspaceCache(at: cache, generation: generation)
                    }
                    usedEngine = .inProcess
                } else if changed, isCurrent(generation) {
                    updateSnapshot(forceNotify: true) { snap in
                        snap.phase = .finalizing
                        snap.currentFileName = nil
                    }
                    saveNativeWorkspaceCache(at: cache, generation: generation)
                    usedEngine = .cached
                } else if !isCurrent(generation) {
                    return
                } else {
                    didFail = true
                }
            }
        }

        guard isCurrent(generation) else { return }
        let hasUnreferenced = lock.withLock { unreferencedNativeDocs > 0 }
        if eligibleEntries.isEmpty && hasUnreferenced {
            try? FileManager.default.removeItem(at: cache)
        }
        let memStats = currentMemoryStats()
        let disk = Self.cacheDiskUsage(forWorkspaceRoot: rootPath, legacyCache: legacyCache)
        let elapsed = max(0, CFAbsoluteTimeGetCurrent() - startTime)
        updateSnapshot(forceNotify: true) { snap in
            snap.phase = didFail ? .failed : .ready
            snap.workspaceRoot = rootPath
            snap.totalFiles = totalEligible
            snap.processedFiles = totalEligible
            snap.cachedFiles = unchangedKeys.count
            snap.parsedFiles = toParse.count
            snap.skippedCloudFiles = skippedCloudFiles
            snap.skippedOversizedFiles = skippedOversizedFiles
            snap.indexedDocuments = memStats.documents
            snap.indexedPages = memStats.pages
            snap.currentFileName = nil
            snap.engine = usedEngine
            snap.workspaceCacheBytes = disk.workspaceBytes
            snap.totalCacheBytes = disk.totalBytes
            snap.lastCompletedAt = didFail ? snap.lastCompletedAt : Date()
            snap.lastDurationSeconds = elapsed
            snap.errorMessage = didFail ? "Indexing failed to complete." : nil
        }
        #else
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

        var toParse: [WorkspaceNode.ScannedPDFEntry] = []
        toParse.reserveCapacity(64)
        var unchangedCount = 0
        lock.lock()
        for entry in eligibleEntries {
            if let existing = entries[entry.path]?.doc,
               existing.mtime == entry.mtime && existing.fileSize == entry.fileSize {
                unchangedCount += 1
                continue
            }
            toParse.append(entry)
        }
        lock.unlock()

        updateSnapshot(forceNotify: true) { snap in
            snap.phase = toParse.isEmpty ? .finalizing : .indexing
            snap.totalFiles = totalEligible
            snap.processedFiles = unchangedCount
            snap.cachedFiles = unchangedCount
            snap.parsedFiles = 0
            snap.engine = toParse.isEmpty ? .cached : .inProcess
        }

        if !toParse.isEmpty {
            let parsedDocs = parsePDFEntriesInParallel(
                toParse,
                generation: generation,
                performanceMode: effectivePerfMode,
                unchangedCount: unchangedCount
            )
            if !parsedDocs.isEmpty, isCurrent(generation) {
                if merge(parsedDocs, generation: generation) { changed = true }
            }
        }

        if changed, isCurrent(generation) {
            updateSnapshot(forceNotify: true) { snap in
                snap.phase = .finalizing
                snap.currentFileName = nil
            }
            saveWorkspaceCache(at: cache, generation: generation)
        }

        guard isCurrent(generation) else { return }
        let memStats = currentMemoryStats()
        let disk = Self.cacheDiskUsage(forWorkspaceRoot: rootPath, legacyCache: legacyCache)
        let elapsed = max(0, CFAbsoluteTimeGetCurrent() - startTime)
        updateSnapshot(forceNotify: true) { snap in
            snap.phase = .ready
            snap.workspaceRoot = rootPath
            snap.totalFiles = totalEligible
            snap.processedFiles = totalEligible
            snap.cachedFiles = unchangedCount
            snap.parsedFiles = toParse.count
            snap.skippedCloudFiles = skippedCloudFiles
            snap.skippedOversizedFiles = skippedOversizedFiles
            snap.indexedDocuments = memStats.documents
            snap.indexedPages = memStats.pages
            snap.currentFileName = nil
            snap.engine = toParse.isEmpty ? (totalEligible > 0 ? .cached : .none) : .inProcess
            snap.workspaceCacheBytes = disk.workspaceBytes
            snap.totalCacheBytes = disk.totalBytes
            snap.lastCompletedAt = Date()
            snap.lastDurationSeconds = elapsed
            snap.errorMessage = nil
        }
        #endif
    }

    private func parsePDFEntriesInParallel(
        _ toParse: [WorkspaceNode.ScannedPDFEntry],
        generation: UUID,
        performanceMode: Int = 0,
        unchangedCount: Int = 0
    ) -> [IndexedDocument] {
        final class ParallelParseState: @unchecked Sendable {
            let lock = NSLock()
            let items: [WorkspaceNode.ScannedPDFEntry]
            var nextIndex = 0
            var completedCount = 0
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

            func markCompleted() -> Int {
                lock.lock()
                completedCount += 1
                let val = completedCount
                lock.unlock()
                return val
            }

            func append(_ docs: [IndexedDocument]) {
                guard !docs.isEmpty else { return }
                lock.lock()
                parsed.append(contentsOf: docs)
                lock.unlock()
            }
        }

        let state = ParallelParseState(items: toParse)
        let totalBytes = toParse.reduce(into: UInt64(0)) { $0 &+= $1.fileSize }
        let effectiveWorkers = Self.recommendedWorkerCount(
            itemCount: max(1, toParse.count),
            isExternalHelper: false,
            totalBytes: totalBytes,
            performanceMode: performanceMode
        )
        let pauseUs = useconds_t(max(0, min(50, Self.recommendedBatchPauseMs(performanceMode: performanceMode))) * 1000)

        DispatchQueue.concurrentPerform(iterations: max(1, min(effectiveWorkers, toParse.count))) { _ in
            var localParsed: [IndexedDocument] = []
            var localCount = 0
            while self.isCurrent(generation), let item = state.nextItem() {
                localCount += 1
                if pauseUs > 0 && (localCount % 10 == 0) {
                    usleep(pauseUs)
                }
                autoreleasepool {
                    guard let pdf = PDFDocument(url: URL(fileURLWithPath: item.path)), !pdf.isLocked else { return }
                    let pageCount = min(pdf.pageCount, Self.maxPageCount)
                    var pageTexts: [String] = []
                    pageTexts.reserveCapacity(pageCount)
                    for pIdx in 0..<pageCount {
                        if !self.isCurrent(generation) { return }
                        autoreleasepool {
                            let text = pdf.page(at: pIdx)?.string ?? ""
                            if text.utf8.count > Self.maxPageTextLength {
                                pageTexts.append(String(text.prefix(Self.maxPageTextLength / 2)))
                            } else {
                                pageTexts.append(text)
                            }
                        }
                    }
                    localParsed.append(IndexedDocument(path: item.path, mtime: item.mtime, fileSize: item.fileSize, pageTexts: pageTexts))
                }
                if self.isCurrent(generation) {
                    let done = state.markCompleted()
                    let name = UIConstants.fastLastPathComponent(item.path)
                    self.updateSnapshot { snap in
                        guard snap.phase == .indexing else { return }
                        snap.parsedFiles = done
                        snap.processedFiles = min(snap.totalFiles, unchangedCount + done)
                        snap.currentFileName = name
                    }
                }
            }
            state.append(localParsed)
        }
        return state.parsed
    }

    internal static func resolveIndexerMode(engineMode: Int) -> String {
        if let env = ProcessInfo.processInfo.environment["IRIDESCENCE_INDEXER_MODE"], !env.isEmpty {
            return env
        }
        switch engineMode {
        case 1:
            return "helper"
        case 2:
            return "inprocess"
        default:
            return "auto"
        }
    }

    internal static func recommendedBatchPauseMs(performanceMode: Int) -> Int {
        let adaptivePause = AdaptiveResourcePolicy.shared.currentBudgets.indexingBatchPauseMs
        switch performanceMode {
        case 1:
            return max(10, adaptivePause)
        case 2:
            return max(2, adaptivePause)
        case 3:
            return 0
        default:
            return adaptivePause
        }
    }

    internal static func recommendedWorkerCount(
        itemCount: Int,
        isExternalHelper: Bool,
        totalBytes: UInt64,
        performanceMode: Int = 0
    ) -> Int {
        if let env = ProcessInfo.processInfo.environment["IRIDESCENCE_INDEX_WORKERS"],
           let explicit = Int(env), explicit >= 1 {
            return min(8, min(itemCount, explicit))
        }
        switch performanceMode {
        case 1:
            return 1
        case 2:
            let adaptive = AdaptiveResourcePolicy.shared.recommendedIndexingWorkers(
                itemCount: itemCount,
                totalBytes: totalBytes,
                isExternalHelper: isExternalHelper
            )
            return min(itemCount, max(1, min(2, adaptive)))
        case 3:
            let caps = HardwareCapabilities.shared
            if caps.dynamicConditions.memoryPressure == .critical {
                return 1
            }
            return min(itemCount, min(8, max(2, caps.staticProfile.performanceCores)))
        default:
            return AdaptiveResourcePolicy.shared.recommendedIndexingWorkers(
                itemCount: itemCount,
                totalBytes: totalBytes,
                isExternalHelper: isExternalHelper
            )
        }
    }

    #if canImport(IridescenceNativeCore)
    private static func shouldUseExternalIndexer(toParse: [WorkspaceNode.ScannedPDFEntry]) -> Bool {
        let totalBytes = toParse.reduce(into: UInt64(0)) { $0 &+= $1.fileSize }
        return AdaptiveResourcePolicy.shared.shouldUseExternalIndexer(
            itemCount: toParse.count,
            totalBytes: totalBytes
        ) && externalIndexerExecutableURL() != nil
    }

    private static func externalIndexerExecutableURL() -> URL? {
        if let explicit = ProcessInfo.processInfo.environment["IRIDESCENCE_INDEXER_PATH"], !explicit.isEmpty {
            let url = URL(fileURLWithPath: explicit)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        if let execURL = Bundle.main.executableURL {
            let helper = execURL.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Helpers/IridescenceIndexer")
            if FileManager.default.isExecutableFile(atPath: helper.path) { return helper }
            let sibling = execURL.deletingLastPathComponent().appendingPathComponent("IridescenceIndexer")
            if FileManager.default.isExecutableFile(atPath: sibling.path) { return sibling }
        }
        return nil
    }

    private struct IndexerManifest: Codable {
        let existingCachePath: String?
        let outputCachePath: String
        let workers: Int
        let batchPauseMs: Int?
        let reportProgress: Bool?
        let unchangedPaths: [String]
        let toParse: [IndexerEntry]

        struct IndexerEntry: Codable {
            let path: String
            let mtime: UInt64
            let fileSize: UInt64
        }
    }

    private func runExternalIndexer(
        cacheURL: URL,
        toParse: [WorkspaceNode.ScannedPDFEntry],
        unchangedPaths: [String],
        rootPath: String,
        generation: UUID,
        performanceMode: Int
    ) -> Bool {
        _ = rootPath
        guard isCurrent(generation), !Task.isCancelled else { return false }
        guard let helperURL = Self.externalIndexerExecutableURL() else { return false }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return false
        }
        let totalBytes = toParse.reduce(into: UInt64(0)) { $0 &+= $1.fileSize }
        let manifest = IndexerManifest(
            existingCachePath: fm.fileExists(atPath: cacheURL.path) ? cacheURL.path : nil,
            outputCachePath: cacheURL.path,
            workers: Self.recommendedWorkerCount(
                itemCount: max(1, toParse.count),
                isExternalHelper: true,
                totalBytes: totalBytes,
                performanceMode: performanceMode
            ),
            batchPauseMs: Self.recommendedBatchPauseMs(performanceMode: performanceMode),
            reportProgress: true,
            unchangedPaths: unchangedPaths,
            toParse: toParse.map { IndexerManifest.IndexerEntry(path: $0.path, mtime: $0.mtime, fileSize: $0.fileSize) }
        )
        guard let jsonData = try? JSONEncoder().encode(manifest) else { return false }

        let signpost = PerformanceSignposts.begin("WorkspaceIndexHelper")
        defer { PerformanceSignposts.end("WorkspaceIndexHelper", signpost) }

        let proc = Process()
        proc.executableURL = helperURL
        proc.qualityOfService = .utility
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = (ProcessInfo.processInfo.environment["IRIDESCENCE_INDEXER_STATS"] == "1")
            ? FileHandle.standardError
            : FileHandle.nullDevice

        final class StdoutLineState: @unchecked Sendable {
            let lock = NSLock()
            var buffer = Data()
        }
        let lineState = StdoutLineState()
        let readHandle = stdoutPipe.fileHandleForReading
        let unchangedCount = unchangedPaths.count
        readHandle.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            var lines: [String] = []
            lineState.lock.lock()
            lineState.buffer.append(chunk)
            while let nlRange = lineState.buffer.firstRange(of: Data([0x0A])) {
                let lineData = lineState.buffer.subdata(in: lineState.buffer.startIndex..<nlRange.lowerBound)
                lineState.buffer.removeSubrange(lineState.buffer.startIndex...nlRange.lowerBound)
                if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
                    lines.append(line)
                }
            }
            lineState.lock.unlock()
            guard let self, self.isCurrent(generation) else { return }
            for line in lines where line.hasPrefix("PROGRESS\t") {
                let parts = line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false)
                if parts.count >= 5, let done = Int(parts[1]) {
                    let fileName = String(parts[4])
                    self.updateSnapshot { snap in
                        guard snap.phase == .indexing else { return }
                        snap.parsedFiles = done
                        snap.processedFiles = min(snap.totalFiles, unchangedCount + done)
                        snap.currentFileName = fileName.isEmpty ? nil : fileName
                    }
                }
            }
        }
        defer {
            readHandle.readabilityHandler = nil
            try? readHandle.close()
        }

        let doneSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            doneSem.signal()
        }

        let registered: Bool = lock.withLock {
            guard workspaceGeneration == generation, !Task.isCancelled else { return false }
            activeHelperCancelByGen[generation] = { [weak proc] in
                if let proc, proc.isRunning {
                    proc.terminate()
                }
                doneSem.signal()
            }
            return true
        }
        guard registered else { return false }
        defer {
            lock.withLock {
                _ = activeHelperCancelByGen.removeValue(forKey: generation)
            }
        }

        do {
            try proc.run()
        } catch {
            return false
        }
        do {
            try stdinPipe.fileHandleForWriting.write(contentsOf: jsonData)
        } catch {
            if proc.isRunning { proc.terminate() }
            proc.waitUntilExit()
            return false
        }
        try? stdinPipe.fileHandleForWriting.close()

        // Event-driven wait via terminationHandler semaphore (zero polling wakeups)
        while proc.isRunning {
            if !isCurrent(generation) || Task.isCancelled {
                proc.terminate()
                break
            }
            _ = doneSem.wait(timeout: .now() + .seconds(2))
        }
        proc.waitUntilExit()
        return proc.terminationStatus == 0 && isCurrent(generation) && !Task.isCancelled
    }

    private func streamUpdateAndReloadNative(
        cacheURL: URL,
        toParse: [WorkspaceNode.ScannedPDFEntry],
        unchangedPaths: [String],
        pathsByIdentity: [String: String],
        generation: UUID,
        performanceMode: Int,
        unchangedCount: Int
    ) -> Bool {
        guard isCurrent(generation) else { return false }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return false
        }

        let tmpURL = cacheURL.appendingPathExtension(UUID().uuidString + ".tmp")
        guard let writer = tmpURL.path.withCString({ ir_stream_writer_open($0) }) else {
            return false
        }
        var finished = false
        defer {
            if !finished {
                ir_stream_writer_abort(writer)
            }
        }

        // 1. Copy unchanged docs directly from existing mmap/native index into stream (zero String allocs)
        let copyOK: Bool = lock.withLock {
            guard workspaceGeneration == generation, !Task.isCancelled, let idx = nativeIndex else { return false }
            let sortedUnchanged = unchangedPaths.sorted()
            for p in sortedUnchanged {
                guard let entry = nativeEntries[p] else { continue }
                if ir_stream_writer_copy_doc(writer, idx, entry.docIdx) != 0 {
                    return false
                }
            }
            return true
        }
        guard copyOK, isCurrent(generation) else { return false }

        // 2. Parse new/updated PDFs in bounded workers and stream each finished doc directly to disk.
        if !toParse.isEmpty {
            final class StreamParseState: @unchecked Sendable {
                let itemLock = NSLock()
                let writerLock = NSLock()
                let items: [WorkspaceNode.ScannedPDFEntry]
                var nextIndex = 0
                var completedCount = 0
                let writer: OpaquePointer
                var writeFailed = false

                init(items: [WorkspaceNode.ScannedPDFEntry], writer: OpaquePointer) {
                    self.items = items
                    self.writer = writer
                }

                func nextItem() -> WorkspaceNode.ScannedPDFEntry? {
                    itemLock.lock()
                    defer { itemLock.unlock() }
                    guard !writeFailed, nextIndex < items.count else { return nil }
                    let item = items[nextIndex]
                    nextIndex += 1
                    return item
                }

                func markCompleted() -> Int {
                    itemLock.lock()
                    completedCount += 1
                    let val = completedCount
                    itemLock.unlock()
                    return val
                }
            }

            let state = StreamParseState(items: toParse, writer: writer)
            let totalBytes = toParse.reduce(into: UInt64(0)) { $0 &+= $1.fileSize }
            let effectiveWorkers = Self.recommendedWorkerCount(
                itemCount: toParse.count,
                isExternalHelper: false,
                totalBytes: totalBytes,
                performanceMode: performanceMode
            )
            let pauseUs = useconds_t(max(0, min(50, Self.recommendedBatchPauseMs(performanceMode: performanceMode))) * 1000)

            DispatchQueue.concurrentPerform(iterations: effectiveWorkers) { _ in
                var flatScratch: [UInt8] = []
                flatScratch.reserveCapacity(65536)
                var offsetsScratch: [Int] = []
                var lensScratch: [UInt32] = []
                var ptrsScratch: [UnsafePointer<UInt8>?] = []
                var localCount = 0

                while self.isCurrent(generation), let item = state.nextItem() {
                    localCount += 1
                    if pauseUs > 0 && (localCount % 10 == 0) {
                        usleep(pauseUs)
                    }
                    autoreleasepool {
                        guard let pdf = PDFDocument(url: URL(fileURLWithPath: item.path)), !pdf.isLocked else { return }
                        let pageCount = min(pdf.pageCount, Self.maxPageCount)
                        flatScratch.removeAll(keepingCapacity: true)
                        offsetsScratch.removeAll(keepingCapacity: true)
                        lensScratch.removeAll(keepingCapacity: true)
                        ptrsScratch.removeAll(keepingCapacity: true)
                        offsetsScratch.reserveCapacity(pageCount)
                        lensScratch.reserveCapacity(pageCount)
                        ptrsScratch.reserveCapacity(pageCount)

                        for pIdx in 0..<pageCount {
                            if !self.isCurrent(generation) { return }
                            autoreleasepool {
                                let text = pdf.page(at: pIdx)?.string ?? ""
                                let startOff = flatScratch.count
                                offsetsScratch.append(startOff)
                                Self.appendUTF8Safe(text, maxBytes: Self.maxPageTextLength, into: &flatScratch)
                                lensScratch.append(UInt32(flatScratch.count - startOff))
                                ptrsScratch.append(nil)
                            }
                        }

                        guard self.isCurrent(generation) else { return }
                        var pathBytes = Array(item.path.utf8.prefix(Self.maxPathLength))
                        let rc: Int32 = flatScratch.withUnsafeBufferPointer { flatBuf in
                            let base = flatBuf.baseAddress
                            for i in 0..<pageCount {
                                ptrsScratch[i] = (lensScratch[i] > 0) ? base?.advanced(by: offsetsScratch[i]) : nil
                            }
                            return pathBytes.withUnsafeMutableBufferPointer { pBuf in
                                let pPtr = UnsafePointer<CChar>(OpaquePointer(pBuf.baseAddress))
                                return ptrsScratch.withUnsafeBufferPointer { ptrArr in
                                    lensScratch.withUnsafeBufferPointer { lenArr in
                                        state.writerLock.lock()
                                        defer { state.writerLock.unlock() }
                                        return ir_stream_writer_write_doc(
                                            state.writer,
                                            pPtr,
                                            UInt32(pBuf.count),
                                            item.mtime,
                                            item.fileSize,
                                            ptrArr.baseAddress,
                                            lenArr.baseAddress,
                                            UInt32(pageCount)
                                        )
                                    }
                                }
                            }
                        }
                        if rc != 0 {
                            state.itemLock.lock()
                            state.writeFailed = true
                            state.itemLock.unlock()
                        }
                    }
                    if self.isCurrent(generation) {
                        let done = state.markCompleted()
                        let name = UIConstants.fastLastPathComponent(item.path)
                        self.updateSnapshot { snap in
                            guard snap.phase == .indexing else { return }
                            snap.parsedFiles = done
                            snap.processedFiles = min(snap.totalFiles, unchangedCount + done)
                            snap.currentFileName = name
                        }
                    }
                    // Trim worker scratch if a single huge PDF spiked capacity (> 4 MB)
                    if flatScratch.capacity > 4 * 1024 * 1024 {
                        flatScratch = []
                    }
                }
            }
            if state.writeFailed || !isCurrent(generation) {
                return false
            }
        }

        let writtenDocs = ir_stream_writer_doc_count(writer)
        guard writtenDocs > 0 else {
            // Keep existing behavior if all scanned PDFs were locked/unreadable and nothing to cache.
            return true
        }

        updateSnapshot(forceNotify: true) { snap in
            snap.phase = .finalizing
            snap.currentFileName = nil
        }

        var finishInvoked = false
        let finishOK: Int32 = lock.withLock {
            guard workspaceGeneration == generation, !Task.isCancelled else { return -1 }
            // Unmap/clear previous nativeIndex BEFORE replacing cache file cleanly and reloading mmap
            if let old = nativeIndex {
                ir_index_clear(old)
            }
            nativeEntries.removeAll(keepingCapacity: false)
            sortedNativeCache.removeAll(keepingCapacity: false)
            sortedDocIndicesCache.removeAll(keepingCapacity: false)
            entriesByDocIdx.removeAll(keepingCapacity: false)
            unreferencedNativeDocs = 0
            isSortedDirty = false
            finishInvoked = true
            return cacheURL.path.withCString { cFinal in
                ir_stream_writer_finish(writer, cFinal)
            }
        }
        finished = finishInvoked // finish() either succeeded or freed writer + unlinked tmp
        guard finishOK == 0 else { return false }

        return loadNativeCacheFile(cacheURL, pathsByIdentity: pathsByIdentity, generation: generation, replaceExisting: true)
    }

    private func loadNativeCacheFile(_ url: URL, pathsByIdentity: [String: String], generation: UUID, replaceExisting: Bool = false) -> Bool {
        guard isCurrent(generation) else { return false }
        guard let tmpIdx = ir_index_create() else { return false }
        let rc = url.path.withCString { cPath in
            ir_index_load_iridx1_mmap(tmpIdx, cPath)
        }
        guard rc == 0 else {
            ir_index_destroy(tmpIdx)
            return false
        }

        let totalDocs = ir_index_doc_count(tmpIdx)
        var matched: [(srcIdx: UInt32, resolvedPath: String, mtime: UInt64, fileSize: UInt64, pageCount: Int)] = []
        matched.reserveCapacity(min(Int(totalDocs), pathsByIdentity.count))
        for d in 0..<totalDocs {
            guard isCurrent(generation) else {
                ir_index_destroy(tmpIdx)
                return false
            }
            guard let meta = Self.decodeDocPath(native: tmpIdx, docIdx: d) else { continue }
            if let targetPath = pathsByIdentity[UIConstants.fastStandardizedLogicalPath(meta.path)] {
                matched.append((d, targetPath, meta.mtime, meta.fileSize, meta.pageCount))
            }
        }

        return lock.withLock {
            guard !Task.isCancelled, workspaceGeneration == generation else {
                ir_index_destroy(tmpIdx)
                return false
            }
            if nativeEntries.isEmpty || replaceExisting, let oldIdx = nativeIndex {
                // Zero-copy mmap swap!
                ir_index_destroy(oldIdx)
                nativeIndex = tmpIdx
                if replaceExisting {
                    nativeEntries.removeAll(keepingCapacity: false)
                    sortedNativeCache.removeAll(keepingCapacity: false)
                    sortedDocIndicesCache.removeAll(keepingCapacity: false)
                    entriesByDocIdx.removeAll(keepingCapacity: false)
                }
                unreferencedNativeDocs = Int(totalDocs) - matched.count
                for m in matched where nativeEntries.count < Self.maxItemCount || nativeEntries[m.resolvedPath] != nil {
                    nativeEntries[m.resolvedPath] = NativeDocEntry(
                        docIdx: m.srcIdx,
                        path: m.resolvedPath,
                        mtime: m.mtime,
                        fileSize: m.fileSize,
                        pageCount: m.pageCount
                    )
                    isSortedDirty = true
                }
                return true
            } else if let idx = nativeIndex {
                for m in matched where nativeEntries.count < Self.maxItemCount || nativeEntries[m.resolvedPath] != nil {
                    if nativeEntries[m.resolvedPath] != nil { unreferencedNativeDocs += 1 }
                    if let newIdx = appendDocPagesLocked(idx, from: tmpIdx, srcDocIdx: m.srcIdx, resolvedPath: m.resolvedPath, mtime: m.mtime, fileSize: m.fileSize, pageCount: m.pageCount) {
                        nativeEntries[m.resolvedPath] = NativeDocEntry(
                            docIdx: newIdx,
                            path: m.resolvedPath,
                            mtime: m.mtime,
                            fileSize: m.fileSize,
                            pageCount: m.pageCount
                        )
                        isSortedDirty = true
                    }
                }
                ir_index_destroy(tmpIdx)
                return true
            } else {
                ir_index_destroy(tmpIdx)
                return false
            }
        }
    }

    private func mergeNative(_ documents: [IndexedDocument], generation: UUID) -> Bool {
        return lock.withLock {
            guard !Task.isCancelled, workspaceGeneration == generation, let idx = nativeIndex else { return false }
            for doc in documents where nativeEntries.count < Self.maxItemCount || nativeEntries[doc.path] != nil {
                if nativeEntries[doc.path] != nil {
                    unreferencedNativeDocs += 1
                }
                if let docIdx = Self.appendNativeDoc(idx, doc: doc) {
                    nativeEntries[doc.path] = NativeDocEntry(
                        docIdx: docIdx,
                        path: doc.path,
                        mtime: doc.mtime,
                        fileSize: doc.fileSize,
                        pageCount: min(doc.pageTexts.count, Self.maxPageCount)
                    )
                    isSortedDirty = true
                }
            }
            return true
        }
    }

    private func saveNativeWorkspaceCache(at url: URL, generation: UUID) {
        let serialized: Data? = lock.withLock {
            guard workspaceGeneration == generation, !Task.isCancelled, let idx = nativeIndex else { return nil }
            rebuildSortedNativeIfNeededLocked()
            let docIndices = sortedDocIndicesCache
            var outBuf: UnsafeMutablePointer<UInt8>?
            var outLen: Int = 0
            let rc = docIndices.withUnsafeBufferPointer { arr in
                ir_index_serialize_subset_iridx1(idx, arr.baseAddress, UInt32(arr.count), &outBuf, &outLen)
            }
            guard rc == 0, let buf = outBuf else { return nil }
            return Data(bytesNoCopy: buf, count: outLen, deallocator: .custom { ptr, _ in ir_free(ptr) })
        }
        guard let serialized else { return }
        let temporary = url.appendingPathExtension(UUID().uuidString + ".tmp")
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try serialized.write(to: temporary)
            lock.withLock {
                guard workspaceGeneration == generation, !Task.isCancelled else { return }
                _ = rename(temporary.path, url.path)
            }
        } catch {
            // Search remains available from memory when caching is unavailable.
        }
    }
    #endif

    internal static func utf8SafePrefixLength(_ utf8: String.UTF8View, maxBytes: Int) -> Int {
        let total = utf8.count
        guard total > maxBytes else { return total }
        guard maxBytes > 0 else { return 0 }
        if let fastLen = utf8.withContiguousStorageIfAvailable({ buf -> Int in
            var len = maxBytes
            while len > 0 && (buf[len] & 0xC0) == 0x80 {
                len -= 1
            }
            return len
        }) {
            return fastLen
        }
        var cut = utf8.index(utf8.startIndex, offsetBy: maxBytes)
        while cut > utf8.startIndex && (utf8[cut] & 0xC0) == 0x80 {
            cut = utf8.index(before: cut)
        }
        return utf8.distance(from: utf8.startIndex, to: cut)
    }

    @inline(__always)
    private static func appendUTF8Safe(_ s: String, maxBytes: Int, into out: inout [UInt8]) {
        let utf8 = s.utf8
        let total = utf8.count
        if total <= maxBytes {
            out.append(contentsOf: utf8)
            return
        }
        let len = utf8SafePrefixLength(utf8, maxBytes: maxBytes)
        if len > 0 {
            out.append(contentsOf: utf8.prefix(len))
        }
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

    // MARK: - High-Speed Search with Bloom Prefilter, NEON SIMD & Exact Unicode Semantics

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
        // Guard against ICU secondary-weight ligature expansions (e.g. "ﬁ"/"ﬀ"/"ẞ" matching "fé"/"ffa"/"s ")
        // where folded bigram Bloom would miss shorter/variant Foundation ICU matches.
        let queryBloomEligible: Bool = queryIsASCII || (
            trimmed.count >= 2 &&
            trimmed.allSatisfy { ch in
                if let ascii = ch.asciiValue {
                    _ = ascii
                    return true
                }
                let cf = String(ch).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                return cf.unicodeScalars.count == 1 && cf.unicodeScalars.allSatisfy { $0.value < 0x80 }
            }
        )
        let queryBloom: UInt64 = (queryBloomEligible && foldedQuery.utf8.count >= 2) ? Self.computeFoldedBloom64(foldedQuery) : 0
        let canUseFoldedBloom = queryBloomEligible && queryBloom != 0 && foldedQuery.utf8.allSatisfy { $0 < 0x80 }

        #if canImport(IridescenceNativeCore)
        let scopeUTF8: (logicalPrefix: [UInt8], canonicalPrefix: [UInt8])? = scope.map {
            (Array($0.logicalPrefix.utf8), Array($0.canonicalPrefix.utf8))
        }
        let foldedBytes = Array(foldedQuery.utf8)
        let queryBloom256: IrBloom256 = (queryBloomEligible && foldedBytes.count >= 2)
            ? foldedBytes.withUnsafeBufferPointer { buf in
                ir_bloom256_compute(buf.baseAddress, buf.count)
            }
            : IrBloom256()
        let hasQueryBloom256 = queryBloomEligible && foldedBytes.count >= 2 && (queryBloom256.w.0 | queryBloom256.w.1 | queryBloom256.w.2 | queryBloom256.w.3) != 0
        let canUseFoldedBloom256 = hasQueryBloom256 && foldedBytes.allSatisfy { $0 < 0x80 }

        return lock.withLock {
            guard !Task.isCancelled, let idx = nativeIndex else { return [] }
            rebuildSortedNativeIfNeededLocked()

            let activeIndices: [UInt32]
            if let scopeUTF8 {
                var filteredIndices: [UInt32] = []
                filteredIndices.reserveCapacity(sortedNativeCache.count)
                for entry in sortedNativeCache {
                    if !entry.logicalPathTrimmedUTF8.starts(with: scopeUTF8.logicalPrefix) {
                        guard entry.canonicalPathTrimmedUTF8.starts(with: scopeUTF8.canonicalPrefix) else { continue }
                    }
                    filteredIndices.append(entry.docIdx)
                }
                activeIndices = filteredIndices
            } else {
                activeIndices = sortedDocIndicesCache
            }

            guard !activeIndices.isEmpty else { return [] }

            let docCount = UInt32(activeIndices.count)
            let hitCap = max(maxResults * 4, 256)
            var hitBuffer = [IrSearchHit](repeating: IrSearchHit(), count: hitCap)
            var matches: [WorkspaceSearchMatch] = []
            matches.reserveCapacity(min(maxResults, 64))

            var cursorDocPos: UInt32 = 0
            var cursorPagePos: UInt32 = 0
            let needleBytes = queryIsASCII ? queryLowerASCII : foldedBytes

            while cursorDocPos < docCount && matches.count < maxResults {
                if Task.isCancelled { return [] }
                let remainingNeeded = UInt32(maxResults - matches.count)
                var nextDocPos: UInt32 = docCount
                var nextPagePos: UInt32 = 0

                let returnedHits: UInt32 = activeIndices.withUnsafeBufferPointer { docBuf in
                    needleBytes.withUnsafeBufferPointer { nBuf in
                        hitBuffer.withUnsafeMutableBufferPointer { outBuf in
                            ir_index_search_batch(
                                idx,
                                docBuf.baseAddress,
                                docCount,
                                cursorDocPos,
                                cursorPagePos,
                                nBuf.baseAddress,
                                UInt32(nBuf.count),
                                queryBloom256,
                                queryIsASCII,
                                canUseFoldedBloom256 || (queryIsASCII && hasQueryBloom256),
                                remainingNeeded,
                                UInt32(hitCap),
                                outBuf.baseAddress,
                                &nextDocPos,
                                &nextPagePos,
                                nil
                            )
                        }
                    }
                }

                for hIdx in 0..<Int(returnedHits) {
                    if Task.isCancelled { return [] }
                    let hit = hitBuffer[hIdx]
                    let dPos = Int(hit.doc_idx)
                    guard dPos < entriesByDocIdx.count, let entry = entriesByDocIdx[dPos] else { continue }

                    var pagePtr: UnsafePointer<UInt8>?
                    var pageLen: UInt32 = 0
                    var pageFlags: UInt8 = 0
                    guard ir_index_get_page_slice(idx, hit.doc_idx, hit.page_idx, &pagePtr, &pageLen, &pageFlags) == 0,
                          let base = pagePtr else { continue }

                    if hit.needs_icu_verify == 0 {
                        // Confirmed pure-ASCII NEON match: build snippet over small context window without decoding whole page!
                        let totalLen = Int(pageLen)
                        let matchOff = Int(hit.match_offset)
                        let matchLen = Int(hit.match_len)
                        let snippet = Self.buildASCIISliceSnippet(
                            ptr: base,
                            totalLen: totalLen,
                            matchOffset: matchOff,
                            matchLength: matchLen,
                            contextChars: 36
                        )
                        matches.append(WorkspaceSearchMatch(
                            pdfPath: entry.path,
                            fileName: entry.fileName,
                            pageIndex: Int(hit.page_idx),
                            snippet: snippet
                        ))
                        if matches.count >= maxResults { return matches }
                    } else {
                        // Unicode candidate: decode page once, lazily cache folded Bloom256 in C slab, and verify via Foundation ICU.
                        let pageText = String(decoding: UnsafeBufferPointer(start: base, count: Int(pageLen)), as: UTF8.self)
                        if canUseFoldedBloom256 && (pageFlags & UInt8(IR_PAGE_FLAG_BLOOM_VALID)) == 0 {
                            let folded = pageText.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                            let pageBloom = folded.utf8.withContiguousStorageIfAvailable { buf in
                                ir_bloom256_compute(buf.baseAddress, buf.count)
                            } ?? {
                                let arr = Array(folded.utf8)
                                return arr.withUnsafeBufferPointer { ir_bloom256_compute($0.baseAddress, $0.count) }
                            }()
                            ir_index_set_page_bloom256(idx, hit.doc_idx, hit.page_idx, pageBloom)
                            if ((pageBloom.w.0 & queryBloom256.w.0) != queryBloom256.w.0) ||
                               ((pageBloom.w.1 & queryBloom256.w.1) != queryBloom256.w.1) ||
                               ((pageBloom.w.2 & queryBloom256.w.2) != queryBloom256.w.2) ||
                               ((pageBloom.w.3 & queryBloom256.w.3) != queryBloom256.w.3) {
                                continue
                            }
                        }
                        if let range = pageText.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) {
                            let snippet = Self.buildSnippet(in: pageText, matchRange: range)
                            matches.append(WorkspaceSearchMatch(
                                pdfPath: entry.path,
                                fileName: entry.fileName,
                                pageIndex: Int(hit.page_idx),
                                snippet: snippet
                            ))
                            if matches.count >= maxResults { return matches }
                        }
                    }
                }

                if nextDocPos <= cursorDocPos && nextPagePos <= cursorPagePos && returnedHits == 0 {
                    break
                }
                cursorDocPos = nextDocPos
                cursorPagePos = nextPagePos
            }

            return matches
        }
        #else
        let docs = sortedSnapshot()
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
        #endif
    }

    #if canImport(IridescenceNativeCore)
    /// Exact ASCII snippet builder stepping CRLF as 1 grapheme cluster and collapsing whitespace via C `ir_utf8_collapse_ws`.
    private static func buildASCIISliceSnippet(
        ptr: UnsafePointer<UInt8>,
        totalLen: Int,
        matchOffset: Int,
        matchLength: Int,
        contextChars: Int = 36
    ) -> String {
        var startOff = matchOffset
        var rem = contextChars
        while rem > 0 && startOff > 0 {
            if startOff >= 2 && ptr[startOff - 1] == 10 && ptr[startOff - 2] == 13 {
                startOff -= 2
            } else {
                startOff -= 1
            }
            rem -= 1
        }

        var endOff = min(totalLen, matchOffset + matchLength)
        rem = contextChars
        while rem > 0 && endOff < totalLen {
            if endOff + 1 < totalLen && ptr[endOff] == 13 && ptr[endOff + 1] == 10 {
                endOff += 2
            } else {
                endOff += 1
            }
            rem -= 1
        }

        let sliceLen = max(0, endOff - startOff)
        let prefixDots = startOff > 0
        let suffixDots = endOff < totalLen
        if sliceLen == 0 {
            if prefixDots && suffixDots { return "……" }
            if prefixDots || suffixDots { return "…" }
            return ""
        }

        var collapsedLen = 0
        let body: String = withUnsafeTemporaryAllocation(of: UInt8.self, capacity: sliceLen) { tmp in
            collapsedLen = ir_utf8_collapse_ws(ptr.advanced(by: startOff), sliceLen, tmp.baseAddress)
            return String(decoding: UnsafeBufferPointer(start: tmp.baseAddress, count: collapsedLen), as: UTF8.self)
        }
        if prefixDots && suffixDots {
            return "…" + body + "…"
        } else if prefixDots {
            return "…" + body
        } else if suffixDots {
            return body + "…"
        }
        return body
    }
    #endif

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
