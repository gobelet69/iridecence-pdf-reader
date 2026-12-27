import AppKit
import PDFKit

/// Snapshot the logical name separately from the identity on disk. A renamed,
/// replaced or evicted file must never silently become another attachment.
struct ReaderFile: Sendable {
    let source: URL
    let url: URL
    let directory: Bool
    let revision: PDFFileRevision?

    init(_ path: String, directory: Bool = false) {
        source = URL(fileURLWithPath: path, isDirectory: directory)
        self.directory = directory
        url = directory ? source : ICloudCoordinator.logicalURL(for: source)
        revision = directory ? nil : PDFFileRevision.read(at: url.resolvingSymlinksInPath())
    }

    init(tab: TabSession) {
        source = URL(fileURLWithPath: tab.path, isDirectory: false)
        url = source
        directory = false
        revision = tab.isEdited ? nil : tab.fileRevision
    }

    var name: String { url.lastPathComponent }
    var stem: String { url.deletingPathExtension().lastPathComponent }

    func available(using provider: any ICloudProviderBackend, inspectPDF: Bool = true) -> Bool {
        guard !directory, url.pathExtension.lowercased() == "pdf", let revision,
              provider.inspectStatus(for: url).status.isReadyToOpen,
              (try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({
                  $0.isRegularFile == true && $0.isSymbolicLink != true
              }) == true,
              PDFFileRevision.read(at: url.resolvingSymlinksInPath()) == revision else { return false }
        if !inspectPDF { return true }
        guard let pdf = CGPDFDocument(url as CFURL) else { return false }
        return pdf.isEncrypted || pdf.numberOfPages > 0
    }
}

@MainActor
final class FileActions: NSObject {
    static let shared = FileActions()
    static var clipboard: NSPasteboard {
        if VisualQAHarness.isProbe, let name = ProcessInfo.processInfo.environment["READER_QA_BOARD"] {
            return NSPasteboard(name: NSPasteboard.Name(name))
        }
        return .general
    }
    enum Kind: Int { case file, name, stem, path }

    func append(to menu: NSMenu, files: [ReaderFile], pathTitle: String = "Copy Path") {
        guard !files.isEmpty else { return }
        let many = files.count > 1
        func add(_ title: String, _ kind: Kind) {
            let item = menu.addItem(withTitle: title, action: #selector(copyItems(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = files
            item.tag = kind.rawValue
        }
        if !files.contains(where: \.directory) {
            add(many ? "Copy Files" : "Copy File", .file)
            add(many ? "Copy File Names" : "Copy File Name", .name)
            add(many ? "Copy File Names Without Extensions" : "Copy File Name Without Extension", .stem)
        }
        add(many ? "Copy Paths" : pathTitle, .path)
    }

    @objc private func copyItems(_ sender: NSMenuItem) {
        guard let files = sender.representedObject as? [ReaderFile], let kind = Kind(rawValue: sender.tag) else { return }
        if kind == .file {
            let board = Self.clipboard
            let count = board.changeCount
            let provider = ICloudDownloadManager.shared.backend
            Task {
                let failures = await Task.detached(priority: .userInitiated) {
                    files.filter { !$0.available(using: provider) }.count
                }.value
                guard count == board.changeCount else {
                    report("Clipboard changed. Copy again.")
                    return
                }
                guard failures == 0 else { unavailable(failures, total: files.count); return }
                transfer(files, to: board, validated: true)
            }
            return
        }
        let values = files.map { file in
            switch kind {
            case .name: return file.name
            case .stem: return file.stem
            default: return file.url.path
            }
        }
        guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0.source.path)
            || FileManager.default.fileExists(atPath: $0.url.path) }) else {
            report("The selection changed on disk. Select the files again.")
            return
        }
        Self.put(values.joined(separator: "\n"))
    }

    static func put(_ text: String, on board: NSPasteboard = FileActions.clipboard) {
        board.clearContents()
        if !board.setString(text, forType: .string) { shared.report("Could not write to the clipboard.") }
    }

    private func unavailable(_ rejected: Int, total: Int) {
        report("\(rejected) of \(total) items unavailable. Nothing transferred. Save changes and select unchanged regular PDFs only. Download iCloud files first, then retry.")
    }

    /// Validate the complete batch before starting a drag or replacing the clipboard.
    func validateTransfer(_ files: [ReaderFile], notify: Bool = true, validated: Bool = false) -> Bool {
        guard !files.isEmpty else { return false }
        let provider = ICloudDownloadManager.shared.backend
        let rejected = files.filter { !$0.available(using: provider, inspectPDF: !validated) }
        guard rejected.isEmpty else {
            if notify { unavailable(rejected.count, total: files.count) }
            return false
        }
        return true
    }

    @discardableResult
    func transfer(_ files: [ReaderFile], to board: NSPasteboard, notify: Bool = true, validated: Bool = false) -> Bool {
        guard validateTransfer(files, notify: notify, validated: validated) else { return false }
        board.clearContents()
        let success = board.writeObjects(files.map { $0.url as NSURL })
        if !success && notify { report("Could not transfer the selected PDFs.") }
        return success
    }

    private func report(_ message: String) {
        DispatchQueue.main.async {
            UtilityWindows.shared.showError(title: "Copy PDF", message: message)
        }
    }
}
