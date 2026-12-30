import Darwin
import Foundation
import PDFKit
#if canImport(IridescenceNativeCore)
import IridescenceNativeCore
#endif

/// Explicit 7-state iCloud & file availability model (Section 5.2).
public enum ICloudStatus: UInt8, Sendable, Equatable {
    case local = 0
    case cloudOnly = 1
    case downloadRequested = 3
    case downloading = 2
    case downloadedVerified = 5
    case failed = 4
    case unavailable = 6

    public var isReadyToOpen: Bool {
        self == .local || self == .downloadedVerified
    }

    public var isInFlight: Bool {
        self == .downloadRequested || self == .downloading
    }

    public var isBadgeVisible: Bool {
        self != .local && self != .downloadedVerified
    }

    public var badgeText: String {
        switch self {
        case .local: return ""
        case .cloudOnly: return "iCloud"
        case .downloadRequested: return "Requested…"
        case .downloading: return "Downloading…"
        case .downloadedVerified: return "Downloaded"
        case .failed: return "Retry"
        case .unavailable: return "Unavailable"
        }
    }
}

/// Pluggable backend protocol for iCloud file status inspection and download initiation,
/// allowing both real macOS `FileManager` ubiquity operations and deterministic unit/Visual-QA testing.
public protocol ICloudProviderBackend: Sendable {
    func inspectStatus(for url: URL) -> (status: ICloudStatus, progress: Double?, errorMessage: String?)
    func startUbiquitousDownload(for url: URL) throws
}

public struct SystemICloudProviderBackend: ICloudProviderBackend, Sendable {
    public init() {}

    public static func inspectSystemStatus(for url: URL) -> (status: ICloudStatus, progress: Double?, errorMessage: String?) {
        let rawName = url.lastPathComponent
        let isPlaceholder = rawName.hasPrefix(".") && rawName.lowercased().hasSuffix(".icloud")
        let logicalURL = ICloudCoordinator.logicalURL(for: url)
        let placeholderURL = ICloudCoordinator.placeholderURL(for: logicalURL)

        var st = stat()
        let logicalExists = stat(logicalURL.path, &st) == 0
        var phSt = stat()
        let placeholderExists = lstat(placeholderURL.path, &phSt) == 0

        if !logicalExists && !placeholderExists {
            var urlSt = stat()
            if lstat(url.path, &urlSt) != 0 {
                return (.unavailable, nil, "File is no longer available at \(logicalURL.lastPathComponent).")
            }
        }

        let targetInspectionURL = placeholderExists ? placeholderURL : (logicalExists ? logicalURL : url)
        let keys: Set<URLResourceKey> = [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
            .ubiquitousItemIsDownloadingKey,
            .ubiquitousItemDownloadingErrorKey
        ]

        if let values = try? targetInspectionURL.resourceValues(forKeys: keys) {
            if let err = values.ubiquitousItemDownloadingError {
                return (.failed, nil, err.localizedDescription)
            }
            if values.ubiquitousItemIsDownloading == true {
                return (.downloading, nil, nil)
            }
            if let dlStatus = values.ubiquitousItemDownloadingStatus {
                if dlStatus == .notDownloaded {
                    return (.cloudOnly, nil, nil)
                }
                if (dlStatus == .current || dlStatus == .downloaded) && logicalExists {
                    return (values.isUbiquitousItem == true ? .downloadedVerified : .local, 1.0, nil)
                }
            }
            if values.isUbiquitousItem == true && logicalExists {
                return (.downloadedVerified, 1.0, nil)
            }
        }

        if isPlaceholder || (placeholderExists && !logicalExists) {
            return (.cloudOnly, nil, nil)
        }

        if logicalExists && access(logicalURL.path, R_OK) != 0 {
            return (.unavailable, nil, "Access denied for “\(logicalURL.lastPathComponent)”.")
        }

        return (.local, 1.0, nil)
    }

    public func inspectStatus(for url: URL) -> (status: ICloudStatus, progress: Double?, errorMessage: String?) {
        Self.inspectSystemStatus(for: url)
    }

    public func startUbiquitousDownload(for url: URL) throws {
        let fm = FileManager.default
        let logical = ICloudCoordinator.logicalURL(for: url)
        let placeholder = ICloudCoordinator.placeholderURL(for: logical)

        if fm.fileExists(atPath: placeholder.path) {
            try fm.startDownloadingUbiquitousItem(at: placeholder)
        } else {
            try fm.startDownloadingUbiquitousItem(at: url)
        }
    }
}

@MainActor
public enum ICloudCoordinator {
    /// Returns true if `name` matches the `.Filename.icloud` placeholder pattern.
    nonisolated public static func isPlaceholderFilename(_ name: String) -> Bool {
        let utf8 = name.utf8
        guard utf8.first == UInt8(ascii: "."), utf8.count > 7 else { return false }
        return name.lowercased().hasSuffix(".icloud")
    }

    /// Strips leading `.` and trailing `.icloud` from a placeholder filename when non-empty.
    nonisolated public static func logicalFilename(for name: String) -> String {
        guard isPlaceholderFilename(name) else { return name }
        let stripped = String(name.dropFirst().dropLast(".icloud".count))
        return stripped.isEmpty ? name : stripped
    }

    /// Converts a `.Filename.pdf.icloud` placeholder URL into its logical materialized `Filename.pdf` URL.
    nonisolated public static func logicalURL(for url: URL) -> URL {
        let name = url.lastPathComponent
        if isPlaceholderFilename(name) {
            let stripped = logicalFilename(for: name)
            if stripped != name {
                return url.deletingLastPathComponent().appendingPathComponent(stripped)
            }
        }
        return url
    }

    /// Returns the `.Filename.pdf.icloud` placeholder URL corresponding to a logical `Filename.pdf` URL.
    nonisolated public static func placeholderURL(for url: URL) -> URL {
        let logical = logicalURL(for: url)
        let name = logical.lastPathComponent
        return logical.deletingLastPathComponent().appendingPathComponent(".\(name).icloud")
    }

    /// Canonical key used to deduplicate and track an item across `.icloud` placeholder -> `.pdf` materialization transitions.
    nonisolated public static func canonicalLogicalKey(for url: URL) -> String {
        UIConstants.canonicalPath(logicalURL(for: url).path)
    }

    public static func status(for url: URL) -> ICloudStatus {
        ICloudDownloadManager.shared.effectiveStatus(for: url)
    }

    /// Verifies that a materialized PDF exists on disk, is non-empty, and can be parsed by `PDFDocument`.
    public static func verifyDownloadedPDF(at url: URL) -> URL? {
        let logical = logicalURL(for: url)
        guard FileManager.default.fileExists(atPath: logical.path),
              FileManager.default.isReadableFile(atPath: logical.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: logical.path),
              let size = attrs[.size] as? UInt64,
              size >= 32,
              PDFDocument(url: logical) != nil else {
            return nil
        }
        return logical
    }
}

/// Active download record managed by `ICloudDownloadManager`.
public struct ICloudDownloadSession: Sendable, Equatable {
    public let canonicalKey: String
    public let requestedURL: URL
    public let logicalURL: URL
    public var status: ICloudStatus
    public var progress: Double?
    public var errorMessage: String?
    public let requestedAt: Date
}

/// Coordinates iCloud PDF downloads, deduplication, verification, external file-system observation,
/// and automatic opening upon download completion without clobbering newer user navigation.
@MainActor
public final class ICloudDownloadManager {
    public static let shared = ICloudDownloadManager()

    public var backend: ICloudProviderBackend = SystemICloudProviderBackend()
    public private(set) var sessions: [String: ICloudDownloadSession] = [:]

    /// The canonical logical key of the file the user most recently clicked to auto-open once downloaded.
    /// Cleared or updated when the user intentionally opens another document in the meantime.
    public private(set) var pendingAutoOpenKey: String?

    /// Callbacks for UI synchronization
    public var onStateChanged: ((ICloudDownloadSession) -> Void)?
    public var onAutoOpenReady: ((URL) -> Void)?
    public var onBackgroundDownloadReady: ((URL) -> Void)?

    private var monitorTasks: [String: Task<Void, Never>] = [:]
    public var pollIntervalNanoseconds: UInt64 = 250_000_000 // 250ms while a download is actively in flight
    public var maxWaitLoops: Int = 120 // 30 seconds before surfacing a retryable timeout state

    public init() {}

    /// Notifies the download manager that the user intentionally opened a different document,
    /// preventing any older in-flight download from unexpectedly replacing the active document on completion.
    func cancelPendingOpen() { pendingAutoOpenKey = nil }

    public func userDidNavigateToDocument(at url: URL) {
        let navKey = ICloudCoordinator.canonicalLogicalKey(for: url)
        if let pending = pendingAutoOpenKey, pending != navKey {
            AppLogger.shared.log(.icloud, "Cleared auto-open target \(pending) because user navigated to \(navKey)")
            pendingAutoOpenKey = nil
        }
    }

    public func effectiveStatus(for url: URL) -> ICloudStatus {
        let key = ICloudCoordinator.canonicalLogicalKey(for: url)
        if let active = sessions[key] {
            if active.status == .downloadedVerified {
                let logical = ICloudCoordinator.logicalURL(for: url)
                let placeholder = ICloudCoordinator.placeholderURL(for: logical)
                if !FileManager.default.fileExists(atPath: logical.path),
                   FileManager.default.fileExists(atPath: placeholder.path) {
                    return .cloudOnly
                }
            }
            return active.status
        }
        return backend.inspectStatus(for: url).status
    }

    /// Initiates or resumes an iCloud download for `url`.
    /// Deduplicates in-flight requests and automatically opens the PDF when verified if `autoOpenWhenReady` is true.
    @discardableResult
    public func requestDownload(for url: URL, autoOpenWhenReady: Bool = true) -> ICloudDownloadSession {
        let logical = ICloudCoordinator.logicalURL(for: url)
        let key = ICloudCoordinator.canonicalLogicalKey(for: logical)

        if autoOpenWhenReady {
            pendingAutoOpenKey = key
        } else if pendingAutoOpenKey == key {
            pendingAutoOpenKey = nil
        }

        // Deduplicate if already in flight
        if let existing = sessions[key], existing.status.isInFlight {
            AppLogger.shared.log(.icloud, "Deduplicated iCloud download request for \(logical.lastPathComponent)")
            onStateChanged?(existing)
            return existing
        }

        // Fast-path: check if the file was already downloaded externally (e.g. by Finder)
        if let verifiedURL = ICloudCoordinator.verifyDownloadedPDF(at: logical) {
            let completed = ICloudDownloadSession(
                canonicalKey: key,
                requestedURL: url,
                logicalURL: verifiedURL,
                status: .downloadedVerified,
                progress: 1.0,
                errorMessage: nil,
                requestedAt: Date()
            )
            sessions[key] = completed
            onStateChanged?(completed)
            if pendingAutoOpenKey == key {
                pendingAutoOpenKey = nil
                onAutoOpenReady?(verifiedURL)
            }
            return completed
        }

        var session = ICloudDownloadSession(
            canonicalKey: key,
            requestedURL: url,
            logicalURL: logical,
            status: .downloadRequested,
            progress: nil,
            errorMessage: nil,
            requestedAt: Date()
        )
        sessions[key] = session
        onStateChanged?(session)

        do {
            try backend.startUbiquitousDownload(for: url)
            session.status = .downloading
            sessions[key] = session
            onStateChanged?(session)
            AppLogger.shared.log(.icloud, "Started iCloud download for \(logical.lastPathComponent)")
        } catch {
            if pendingAutoOpenKey == key { pendingAutoOpenKey = nil }
            session.status = .failed
            session.errorMessage = error.localizedDescription
            sessions[key] = session
            onStateChanged?(session)
            AppLogger.shared.log(.error, "iCloud download request failed for \(logical.lastPathComponent): \(error.localizedDescription)")
            return session
        }

        startMonitoringDownload(forKey: key, initialURL: url, logicalURL: logical)
        return session
    }

    public func cancelDownloadMonitoring(for url: URL) {
        let key = ICloudCoordinator.canonicalLogicalKey(for: url)
        monitorTasks[key]?.cancel()
        monitorTasks.removeValue(forKey: key)
        sessions.removeValue(forKey: key)
        if pendingAutoOpenKey == key {
            pendingAutoOpenKey = nil
        }
    }

    public func isTargetStillActive(for url: URL) -> Bool {
        let key = ICloudCoordinator.canonicalLogicalKey(for: url)
        return pendingAutoOpenKey == key
    }

    public func notifyFileSystemChanged(for url: URL) {
        let logical = ICloudCoordinator.logicalURL(for: url)
        let key = ICloudCoordinator.canonicalLogicalKey(for: logical)
        if let verified = ICloudCoordinator.verifyDownloadedPDF(at: logical) {
            completeDownloadSession(forKey: key, verifiedURL: verified)
        }
    }

    private func startMonitoringDownload(forKey key: String, initialURL: URL, logicalURL: URL) {
        monitorTasks[key]?.cancel()
        let interval = pollIntervalNanoseconds
        let maxLoops = maxWaitLoops

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            for _ in 0..<maxLoops {
                if Task.isCancelled { return }

                // Check if materialized & verified
                if let verifiedURL = ICloudCoordinator.verifyDownloadedPDF(at: logicalURL) {
                    self.completeDownloadSession(forKey: key, verifiedURL: verifiedURL)
                    return
                }

                let inspected = self.backend.inspectStatus(for: initialURL)
                if inspected.status == .failed || inspected.status == .unavailable {
                    if self.pendingAutoOpenKey == key { self.pendingAutoOpenKey = nil }
                    if var current = self.sessions[key] {
                        current.status = inspected.status
                        current.errorMessage = inspected.errorMessage ?? "Unable to download from iCloud Drive."
                        self.sessions[key] = current
                        self.onStateChanged?(current)
                    }
                    self.monitorTasks.removeValue(forKey: key)
                    return
                } else if inspected.status == .local {
                    if let verifiedURL = ICloudCoordinator.verifyDownloadedPDF(at: logicalURL) {
                        self.completeDownloadSession(forKey: key, verifiedURL: verifiedURL)
                        return
                    }
                } else if var current = self.sessions[key] {
                    if current.status != .downloading || current.progress != inspected.progress {
                        current.status = .downloading
                        current.progress = inspected.progress
                        self.sessions[key] = current
                        self.onStateChanged?(current)
                    }
                }

                try? await Task.sleep(nanoseconds: interval)
            }

            if Task.isCancelled { return }
            if var timedOut = self.sessions[key], timedOut.status.isInFlight {
                if self.pendingAutoOpenKey == key { self.pendingAutoOpenKey = nil }
                timedOut.status = .failed
                timedOut.errorMessage = "iCloud download timed out for “\(logicalURL.lastPathComponent)”. Check your network connection and click Retry."
                self.sessions[key] = timedOut
                self.onStateChanged?(timedOut)
                AppLogger.shared.log(.error, "iCloud download timed out for \(logicalURL.lastPathComponent)")
            }
            self.monitorTasks.removeValue(forKey: key)
        }

        monitorTasks[key] = task
    }

    private func completeDownloadSession(forKey key: String, verifiedURL: URL) {
        monitorTasks[key]?.cancel()
        monitorTasks.removeValue(forKey: key)

        guard var current = sessions[key] else { return }
        current.status = .downloadedVerified
        current.progress = 1.0
        current.errorMessage = nil
        sessions[key] = current
        onStateChanged?(current)

        AppLogger.shared.log(.icloud, "Verified downloaded iCloud PDF at \(verifiedURL.path)")

        if pendingAutoOpenKey == key {
            pendingAutoOpenKey = nil
            onAutoOpenReady?(verifiedURL)
        } else {
            onBackgroundDownloadReady?(verifiedURL)
        }
    }
}

public final class WorkspaceNode: NSObject {
    public let name: String
    public var path: String
    public let isDirectory: Bool
    public var iCloudStatus: ICloudStatus
    public var children: [WorkspaceNode]
    public var isLoaded: Bool

    public static let maxRecursionDepth: Int = 25
    public static let maxTotalItems: Int = 50_000

    public init(
        name: String,
        path: String,
        isDirectory: Bool,
        iCloudStatus: ICloudStatus = .local,
        children: [WorkspaceNode] = [],
        isLoaded: Bool = false
    ) {
        self.name = ICloudCoordinator.logicalFilename(for: name)
        self.path = path
        self.isDirectory = isDirectory
        self.iCloudStatus = iCloudStatus
        self.children = children
        self.isLoaded = isLoaded
        super.init()
    }

    /// Logical path resolving `.filename.pdf.icloud` to `filename.pdf`.
    public var logicalPath: String {
        ICloudCoordinator.logicalURL(for: URL(fileURLWithPath: path)).path
    }

    /// Synchronously enumerates immediate children of a directory, deduplicating `.icloud` placeholders
    /// when a materialized file of the same logical name already exists.
    public static func scanImmediateChildren(
        at dirPath: String,
        showHiddenFiles: Bool = SettingsManager.shared.showHiddenFiles
    ) -> [WorkspaceNode] {
        guard let dir = opendir(dirPath) else { return [] }
        defer { closedir(dir) }
        let dfd = dirfd(dir)

        let basePath = dirPath.hasSuffix("/") ? String(dirPath.dropLast()) : dirPath
        var nodesByLogicalKey: [String: WorkspaceNode] = [:]
        var count = 0

        while let entry = readdir(dir) {
            if Task.isCancelled { return [] }
            let rawName = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if rawName == "." || rawName == ".." { continue }

            let isICloudPlaceholder = isICloudPlaceholderName(rawName)
            if !showHiddenFiles && rawName.hasPrefix(".") && !isICloudPlaceholder {
                continue
            }

            var isDir = false
            if entry.pointee.d_type == DT_DIR {
                isDir = true
            } else if entry.pointee.d_type == DT_REG {
                isDir = false
            } else {
                var st = stat()
                if fstatat(dfd, rawName, &st, 0) == 0 {
                    isDir = (st.st_mode & S_IFMT) == S_IFDIR
                }
            }

            if !isDir && !isPDFOrPlaceholderName(rawName) {
                continue
            }

            let fullPath = basePath + "/" + rawName
            let cloudState: ICloudStatus = isICloudPlaceholder
                ? .cloudOnly
                : SystemICloudProviderBackend.inspectSystemStatus(for: URL(fileURLWithPath: fullPath)).status

            let logicalNameLower = isICloudPlaceholder
                ? ICloudCoordinator.logicalFilename(for: rawName).lowercased()
                : rawName.lowercased()

            if let existing = nodesByLogicalKey[logicalNameLower] {
                if existing.path.lowercased().hasSuffix(".icloud") && !isICloudPlaceholder {
                    nodesByLogicalKey[logicalNameLower] = WorkspaceNode(
                        name: rawName,
                        path: fullPath,
                        isDirectory: isDir,
                        iCloudStatus: cloudState
                    )
                }
            } else {
                nodesByLogicalKey[logicalNameLower] = WorkspaceNode(
                    name: rawName,
                    path: fullPath,
                    isDirectory: isDir,
                    iCloudStatus: cloudState
                )
                count += 1
            }

            if count >= maxTotalItems { break }
        }

        var nodes = Array(nodesByLogicalKey.values)
        nodes.sort { a, b in
            if a.isDirectory != b.isDirectory {
                return a.isDirectory && !b.isDirectory
            }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return nodes
    }

    @inline(__always)
    private static func isICloudPlaceholderName(_ name: String) -> Bool {
        ICloudCoordinator.isPlaceholderFilename(name)
    }

    @inline(__always)
    private static func isPDFOrPlaceholderName(_ name: String) -> Bool {
        let u = name.utf8
        let c = u.count
        if c >= 4 {
            let i = u.index(u.endIndex, offsetBy: -4)
            let b0 = u[i], b1 = u[u.index(after: i)], b2 = u[u.index(i, offsetBy: 2)], b3 = u[u.index(i, offsetBy: 3)]
            if b0 == 46 && (b1 | 32) == 112 && (b2 | 32) == 100 && (b3 | 32) == 102 { // ".pdf"
                return true
            }
        }
        if c >= 11 {
            let lower = name.lowercased()
            return lower.hasSuffix(".pdf.icloud")
        }
        return false
    }

    static func neighbor(of path: String, offset: Int, showHidden: Bool) async -> URL? {
        let scan = Task.detached(priority: .userInitiated) { () -> URL? in
            let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
            let siblings = scanImmediateChildren(at: parent.path, showHiddenFiles: showHidden).filter { !$0.isDirectory }
            guard offset == 1 || offset == -1,
                  let index = siblings.firstIndex(where: { $0.logicalPath == path }),
                  siblings.indices.contains(index + offset) else { return nil }
            return URL(fileURLWithPath: siblings[index + offset].path)
        }
        return await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
    }

    public func loadChildrenSynchronously(showHiddenFiles: Bool = SettingsManager.shared.showHiddenFiles) {
        guard isDirectory else { return }
        children = Self.scanImmediateChildren(at: path, showHiddenFiles: showHiddenFiles)
        isLoaded = true
    }

    public struct ScannedPDFEntry: Sendable {
        public let path: String
        public let mtime: UInt64
        public let fileSize: UInt64
        public let isPlaceholder: Bool
    }

    private struct DirIdentity: Hashable {
        let dev: dev_t
        let ino: ino_t
    }

    /// Recursively collects all PDF file entries in a workspace directory using POSIX `opendir`/`readdir`/`fstatat`
    /// with `dev+ino` symlink cycle detection and depth/item caps.
    public static func collectAllPDFEntries(
        in rootPath: String,
        showHiddenFiles: Bool = SettingsManager.shared.showHiddenFiles,
        onlyLocallyAvailable: Bool = false,
        maxItems: Int = maxTotalItems
    ) -> [ScannedPDFEntry] {
        guard !Task.isCancelled else { return [] }
        #if canImport(IridescenceNativeCore)
        var nativeResult = IrScanResult()
        let rc = rootPath.withCString { cRoot in
            ir_fs_scan_pdfs(
                cRoot,
                showHiddenFiles,
                !onlyLocallyAvailable,
                UInt32(max(1, min(maxItems, maxTotalItems))),
                Int32(maxRecursionDepth),
                &nativeResult,
                nil
            )
        }
        if rc == 0 {
            defer { ir_fs_scan_free(&nativeResult) }
            let count = Int(nativeResult.count)
            guard count > 0, let items = nativeResult.items else { return [] }
            var results: [ScannedPDFEntry] = []
            results.reserveCapacity(count)
            for i in 0..<count {
                if Task.isCancelled { return [] }
                let item = items[i]
                guard let pathPtr = item.path else { continue }
                let buf = UnsafeBufferPointer(
                    start: UnsafeRawPointer(pathPtr).assumingMemoryBound(to: UInt8.self),
                    count: Int(item.path_len)
                )
                let pathStr = String(decoding: buf, as: UTF8.self)
                let isPh = item.is_placeholder != 0
                if onlyLocallyAvailable {
                    if isPh { continue }
                    let st = SystemICloudProviderBackend.inspectSystemStatus(for: URL(fileURLWithPath: pathStr)).status
                    if !st.isReadyToOpen { continue }
                }
                results.append(ScannedPDFEntry(
                    path: pathStr,
                    mtime: item.mtime,
                    fileSize: item.file_size,
                    isPlaceholder: isPh
                ))
            }
            return results
        }
        #endif
        var results: [ScannedPDFEntry] = []
        results.reserveCapacity(min(maxItems, 256))
        var visitedDirs: Set<DirIdentity> = []

        func walk(_ currentDir: String, depth: Int) {
            guard !Task.isCancelled, depth <= maxRecursionDepth, results.count < maxItems else { return }

            var dirSt = stat()
            guard stat(currentDir, &dirSt) == 0, (dirSt.st_mode & S_IFMT) == S_IFDIR else { return }
            let identity = DirIdentity(dev: dirSt.st_dev, ino: dirSt.st_ino)
            guard visitedDirs.insert(identity).inserted else { return }

            guard let dir = opendir(currentDir) else { return }
            defer { closedir(dir) }
            let dfd = dirfd(dir)
            let basePath = currentDir.hasSuffix("/") ? String(currentDir.dropLast()) : currentDir

            var subdirs: [String] = []
            // Track logical names in this directory to deduplicate `.file.pdf.icloud` vs `file.pdf`
            var materializedSet: Set<String> = []
            var localFiles: [(rawName: String, path: String, mtime: UInt64, size: UInt64, isPlaceholder: Bool)] = []

            while let entry = readdir(dir) {
                if Task.isCancelled { break }
                let rawName = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                }
                if rawName == "." || rawName == ".." { continue }

                let isPlaceholder = isICloudPlaceholderName(rawName)
                if !showHiddenFiles && rawName.hasPrefix(".") && !isPlaceholder { continue }

                var st = stat()
                let dtype = entry.pointee.d_type
                let isDir: Bool
                if dtype == DT_DIR {
                    isDir = true
                } else if dtype == DT_REG {
                    guard isPDFOrPlaceholderName(rawName) else { continue }
                    guard fstatat(dfd, rawName, &st, 0) == 0 else { continue }
                    isDir = false
                } else {
                    guard fstatat(dfd, rawName, &st, 0) == 0 else { continue }
                    isDir = (st.st_mode & S_IFMT) == S_IFDIR
                    if !isDir && !isPDFOrPlaceholderName(rawName) { continue }
                }

                let fullPath = basePath + "/" + rawName
                if isDir {
                    subdirs.append(fullPath)
                } else {
                    if isPlaceholder {
                        if onlyLocallyAvailable { continue }
                        let logicalLower = ICloudCoordinator.logicalFilename(for: rawName).lowercased()
                        localFiles.append((logicalLower, fullPath, 0, 0, true))
                    } else {
                        if fstatat(dfd, rawName, &st, 0) != 0 { continue }
                        let mtimeSec = st.st_mtimespec.tv_sec
                        let mtime = UInt64(bitPattern: Int64(mtimeSec))
                        let size = UInt64(max(0, st.st_size))
                        let lower = rawName.lowercased()
                        materializedSet.insert(lower)
                        localFiles.append((lower, fullPath, mtime, size, false))
                    }
                }
            }

            // Sort files deterministically & filter shadowed placeholders
            localFiles.sort { $0.rawName < $1.rawName }
            for item in localFiles {
                if Task.isCancelled || results.count >= maxItems { break }
                if item.isPlaceholder && materializedSet.contains(item.rawName) { continue }
                if onlyLocallyAvailable {
                    let st = SystemICloudProviderBackend.inspectSystemStatus(for: URL(fileURLWithPath: item.path)).status
                    if !st.isReadyToOpen { continue }
                }
                results.append(ScannedPDFEntry(path: item.path, mtime: item.mtime, fileSize: item.size, isPlaceholder: item.isPlaceholder))
            }

            if !subdirs.isEmpty && results.count < maxItems {
                subdirs.sort()
                for sub in subdirs {
                    if Task.isCancelled || results.count >= maxItems { break }
                    walk(sub, depth: depth + 1)
                }
            }
        }

        walk(rootPath, depth: 0)
        return results
    }

    /// Recursively collects all PDF file paths in a workspace directory with symlink cycle detection and depth/item caps.
    /// When `onlyLocallyAvailable` is true, skips `.cloudOnly` / `.icloud` placeholder files so opening a workspace
    /// never triggers an unwanted cloud download error on mount.
    public static func collectAllPDFPaths(
        in rootPath: String,
        showHiddenFiles: Bool = SettingsManager.shared.showHiddenFiles,
        onlyLocallyAvailable: Bool = false,
        maxItems: Int = maxTotalItems
    ) -> [String] {
        collectAllPDFEntries(
            in: rootPath,
            showHiddenFiles: showHiddenFiles,
            onlyLocallyAvailable: onlyLocallyAvailable,
            maxItems: maxItems
        ).map(\.path)
    }
}
