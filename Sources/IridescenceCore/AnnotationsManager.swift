import AppKit
import Foundation
import PDFKit
import UniformTypeIdentifiers

public enum AnnotationType: Sendable, Equatable {
    case highlight
    case underline
    case strikeout
    case textNote
}

public struct AnnotationSummary: Sendable, Equatable {
    public let pageIndex: Int
    public let subtype: String
    public let textPreview: String
    public let bounds: NSRect

    public init(pageIndex: Int, subtype: String, textPreview: String, bounds: NSRect) {
        self.pageIndex = pageIndex
        self.subtype = subtype
        self.textPreview = textPreview
        self.bounds = bounds
    }
}

public enum AnnotationSaveError: LocalizedError, Equatable {
    case masterDirectoryProtected
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .masterDirectoryProtected:
            return "Protected directory: Saving directly into /Documents/MASTER is strictly forbidden. Please use 'Save As…' to save a copy to another folder."
        case .writeFailed(let detail):
            return detail
        }
    }
}

/// A disk revision captured when opening or successfully saving a tab.
struct PDFFileRevision: Equatable, Sendable {
    let modifiedAt: Date
    let size: UInt64
    let fileNumber: UInt64

    static func read(at url: URL) -> Self? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modifiedAt = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? UInt64,
              let fileNumber = attributes[.systemFileNumber] as? UInt64 else { return nil }
        return Self(modifiedAt: modifiedAt, size: size, fileNumber: fileNumber)
    }
}

/// Manages PDFKit annotations (Highlight, Underline, Strikeout, TextNote) with multi-line
/// `quadrilateralPoints` support and atomic safe saving with strict `/Documents/MASTER` protection.
public enum AnnotationsManager {
    /// Enforces Rule 2.1: Never touch, modify, write to, or delete files in `/Users/theodeville/Documents/MASTER`.
    public static func isMasterProtectedPath(_ filePath: String) -> Bool {
        let rawLower = filePath.lowercased()
        let canonical = UIConstants.canonicalPath(filePath).lowercased()
        let rawCheck = rawLower.contains("/documents/master/") || rawLower.hasSuffix("/documents/master")
        let canonCheck = canonical.contains("/documents/master/") || canonical.hasSuffix("/documents/master")
        return rawCheck || canonCheck
    }

    @MainActor
    @discardableResult
    public static func addAnnotationToSelection(
        in pdfView: PDFView,
        type: AnnotationType,
        noteText: String? = nil,
        settings: SettingsManager = .shared
    ) -> Bool {
        guard let selection = pdfView.currentSelection else {
            AppLogger.shared.log(.pdf, "Cannot add annotation: No text currently selected")
            return false
        }

        let pages = selection.pages
        guard !pages.isEmpty else { return false }

        let lineSelections = selection.selectionsByLine()
        var addedCount = 0

        for page in pages {
            let unionBounds = selection.bounds(for: page)
            guard unionBounds.width > 0.0, unionBounds.height > 0.0 else { continue }

            let (subtype, color): (PDFAnnotationSubtype, NSColor) = {
                switch type {
                case .highlight:
                    return (.highlight, settings.configuredHighlightColor())
                case .underline:
                    return (.underline, NSColor(srgbRed: 0.15, green: 0.65, blue: 0.95, alpha: 0.85))
                case .strikeout:
                    return (.strikeOut, NSColor(srgbRed: 0.95, green: 0.30, blue: 0.30, alpha: 0.85))
                case .textNote:
                    return (.text, NSColor(srgbRed: 1.0, green: 0.80, blue: 0.20, alpha: 0.95))
                }
            }()

            let targetBounds: NSRect
            if type == .textNote {
                targetBounds = NSRect(
                    x: max(12.0, unionBounds.origin.x - 22.0),
                    y: unionBounds.origin.y + max(0.0, unionBounds.height - 20.0),
                    width: 20.0,
                    height: 20.0
                )
            } else {
                targetBounds = unionBounds
            }

            let annotation = PDFAnnotation(bounds: targetBounds, forType: subtype, withProperties: nil)
            annotation.color = color

            if type != .textNote && !lineSelections.isEmpty {
                var quadPoints: [NSValue] = []
                for lineSel in lineSelections {
                    let linePages = lineSel.pages
                    guard linePages.contains(where: { $0 === page }) else { continue }
                    let lb = lineSel.bounds(for: page)
                    guard lb.width > 0.0, lb.height > 0.0 else { continue }

                    let xMin = lb.origin.x - unionBounds.origin.x
                    let yMin = lb.origin.y - unionBounds.origin.y
                    let xMax = xMin + lb.width
                    let yMax = yMin + lb.height

                    // PDFKit quadrilateral point order: top-left, top-right, bottom-left, bottom-right
                    quadPoints.append(NSValue(point: NSPoint(x: xMin, y: yMax)))
                    quadPoints.append(NSValue(point: NSPoint(x: xMax, y: yMax)))
                    quadPoints.append(NSValue(point: NSPoint(x: xMin, y: yMin)))
                    quadPoints.append(NSValue(point: NSPoint(x: xMax, y: yMin)))
                }
                if quadPoints.count >= 4 {
                    annotation.quadrilateralPoints = quadPoints
                }
            }

            let selectedSnippet = (selection.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let note = noteText, !note.isEmpty {
                annotation.contents = note
            } else if type == .textNote, !selectedSnippet.isEmpty {
                let preview = String(selectedSnippet.prefix(120))
                annotation.contents = preview
            }

            page.addAnnotation(annotation)
            addedCount += 1
        }

        if addedCount > 0 {
            pdfView.clearSelection()
            pdfView.needsDisplay = true
            AppLogger.shared.log(.pdf, "Added \(addedCount) annotation(s) (\(type))")
            return true
        }
        return false
    }

    public static func getDocumentAnnotations(in doc: PDFDocument, fullText: Bool = false) -> [AnnotationSummary] {
        var results: [AnnotationSummary] = []
        let pageCount = min(doc.pageCount, 25_000)

        for pageIdx in 0..<pageCount {
            guard let page = doc.page(at: pageIdx) else { continue }
            for ann in page.annotations {
                let subtype = ann.type ?? ""
                guard subtype == "Highlight"
                    || subtype == "Underline"
                    || subtype == "StrikeOut"
                    || subtype == "Text"
                    || subtype == "FreeText"
                else {
                    continue
                }

                let bounds = ann.bounds
                var preview = (ann.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if preview.isEmpty, let sel = page.selection(for: bounds), let str = sel.string {
                    preview = str.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if !fullText {
                    preview = preview.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
                    if preview.count > 80 {
                        preview = String(preview.prefix(80)) + "…"
                    }
                }

                results.append(AnnotationSummary(
                    pageIndex: pageIdx,
                    subtype: subtype,
                    textPreview: preview,
                    bounds: bounds
                ))
            }
        }
        return results
    }

    @MainActor
    @discardableResult
    public static func removeAnnotation(
        in doc: PDFDocument,
        pageIndex: Int,
        targetBounds: NSRect,
        targetSubtype: String
    ) -> Bool {
        guard let page = doc.page(at: pageIndex) else { return false }
        for ann in page.annotations {
            let subtype = ann.type ?? ""
            let b = ann.bounds
            let dx = abs(b.origin.x - targetBounds.origin.x)
            let dy = abs(b.origin.y - targetBounds.origin.y)
            if subtype == targetSubtype && dx < 1.5 && dy < 1.5 {
                page.removeAnnotation(ann)
                return true
            }
        }
        return false
    }

    /// Replaces the destination only after PDFKit has written a valid temporary file.
    public static func saveDocumentSafely(_ doc: PDFDocument, to filePath: String) throws {
        try replacePDF(at: filePath) { temporary in
            guard doc.write(to: temporary) else {
                throw AnnotationSaveError.writeFailed("PDFKit could not write the PDF.")
            }
        }
    }

    /// The PDFKit snapshot is taken on the main actor. Only the bytes cross to the worker.
    static func saveOriginalPDF(_ data: Data, at filePath: String,
                                matching revision: PDFFileRevision?) throws -> PDFFileRevision? {
        try replacePDF(at: filePath, beforeReplace: { target in
            guard let revision, PDFFileRevision.read(at: target) == revision else {
                throw AnnotationSaveError.writeFailed("The original PDF changed on disk. Use Save As… to keep your edits in a separate file.")
            }
        }) { temporary in
            try data.write(to: temporary)
        }
        let target = URL(fileURLWithPath: filePath).resolvingSymlinksInPath()
        return PDFFileRevision.read(at: target)
    }

    private static func replacePDF(at filePath: String, beforeReplace: ((URL) throws -> Void)? = nil,
                                   write: (URL) throws -> Void) throws {
        let requested = URL(fileURLWithPath: filePath)
        let parent = requested.deletingLastPathComponent().resolvingSymlinksInPath()
        let target = parent.appendingPathComponent(requested.lastPathComponent).resolvingSymlinksInPath()
        guard !isMasterProtectedPath(filePath), !isMasterProtectedPath(target.path) else {
            throw AnnotationSaveError.masterDirectoryProtected
        }
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".iridescence-\(UUID()).pdf")
        let manager = FileManager.default
        defer { try? manager.removeItem(at: temporary) }

        try write(temporary)
        guard let size = try? temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size >= 64, PDFDocument(url: temporary) != nil else {
            throw AnnotationSaveError.writeFailed("The temporary PDF is empty or invalid.")
        }

        try beforeReplace?(target)
        if beforeReplace != nil || manager.fileExists(atPath: target.path) {
            _ = try manager.replaceItemAt(target, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: target)
        }
        AppLogger.shared.log(.pdf, "Safely saved PDF document (\(size) bytes)")
    }

    @MainActor
    public static func runSavePanel(defaultFilename: String, sourceIsReadOnly: Bool = false) -> String? {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = defaultFilename
        panel.allowedContentTypes = [.pdf]
        if sourceIsReadOnly {
            panel.title = "Save a Copy"
            panel.message = "This PDF is in Documents/MASTER, which is read-only. Save an editable copy outside MASTER."
            panel.prompt = "Save Copy"
            panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        }
        let response = panel.runModal()
        guard response == .OK, let url = panel.url else { return nil }
        return url.path
    }
}
