import AppKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers

enum PDFCopy {
    static func reference(_ selection: PDFSelection, in document: PDFDocument, path: String) -> String? {
        guard document.allowsCopying, let text = selection.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let first = selection.pages.first, let last = selection.pages.last,
              first.document === document, last.document === document else { return nil }
        func pageNumber(_ page: PDFPage) -> String {
            let number = String(document.index(for: page) + 1)
            guard let label = page.label, !label.isEmpty, label != number else { return number }
            return "\(number) (\(label))"
        }
        let pages = first === last ? "p. \(pageNumber(first))" : "pp. \(pageNumber(first))–\(pageNumber(last))"
        return "\(text)\n\n— \(URL(fileURLWithPath: path).lastPathComponent), \(pages)"
    }

    // PDFView converts to unrotated PDF coordinates. Draw only the selected
    // rectangle into a bounded bitmap, then orient it like the displayed page.
    static func png(page: PDFPage, region: CGRect) -> Data? {
        guard page.document?.allowsCopying == true, let source = page.pageRef else { return nil }
        let rect = region.standardized.intersection(page.bounds(for: .cropBox))
        return png(source: source, rect: rect, rotation: page.rotation)
    }

    static func png(source: CGPDFPage, rect: CGRect, rotation: Int) -> Data? {
        guard !rect.isEmpty, !rect.isInfinite,
              [rect.minX, rect.minY, rect.maxX, rect.maxY].allSatisfy(\.isFinite) else { return nil }
        let angle = ((rotation % 360) + 360) % 360
        let rotated = angle == 90 || angle == 270
        let w = rotated ? rect.height : rect.width
        let h = rotated ? rect.width : rect.height
        let scale = min(3, 4096 / max(w, h), sqrt(8_000_000 / (w * h)))
        guard scale.isFinite, scale > 0, w * scale >= 1, h * scale >= 1 else { return nil }
        let width = Int(floor(w * scale)), height = Int(floor(h * scale))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        ctx.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        ctx.scaleBy(x: scale, y: scale)
        ctx.rotate(by: -CGFloat(angle) * .pi / 180)
        ctx.translateBy(x: -rect.midX, y: -rect.midY)
        ctx.clip(to: rect)
        ctx.drawPDFPage(source)
        let data = NSMutableData()
        guard let image = ctx.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

@MainActor
final class ReaderPDFView: PDFView {
    weak var actions: AppDelegate?

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard let actions, document?.allowsCopying == true else { return menu }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        if currentSelection != nil {
            menu.addItem(withTitle: "Copy with Reference", action: #selector(AppDelegate.copyReference(_:)), keyEquivalent: "").target = actions
        }
        menu.addItem(withTitle: "Copy Region as Image", action: #selector(AppDelegate.copyRegion(_:)), keyEquivalent: "").target = actions
        return menu
    }
}

@MainActor
final class RegionPicker: NSView {
    private static let renderer = DispatchQueue(label: "reader.region", qos: .userInitiated)
    private var cancelled = false
    private weak var view: PDFView?
    private weak var priorResponder: NSResponder?
    private weak var page: PDFPage?
    private var start = NSPoint.zero
    private var selection = NSRect.zero
    override var acceptsFirstResponder: Bool { true }

    init(view: PDFView) {
        self.view = view
        priorResponder = view.window?.firstResponder
        super.init(frame: view.bounds)
        autoresizingMask = [.width, .height]
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Drag on one PDF page to copy an image. Escape cancels.")
        view.addSubview(self)
        view.window?.makeFirstResponder(self)
        view.window?.invalidateCursorRects(for: self)
    }

    required init?(coder: NSCoder) { nil }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cancelOperation(_ sender: Any?) { dismiss() }
    override func rightMouseDown(with event: NSEvent) { dismiss() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { dismiss() } else { super.keyDown(with: event) }
    }

    func dismiss() {
        cancelled = true
        detach()
    }

    private func detach() {
        guard superview != nil else { return }
        let owner = window
        removeFromSuperview()
        owner?.makeFirstResponder(priorResponder ?? view)
    }

    override func mouseDown(with event: NSEvent) {
        guard let view else { return }
        start = view.convert(event.locationInWindow, from: nil)
        page = view.page(for: start, nearest: false)
        selection = .zero
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let view, let page else { return }
        let point = view.convert(event.locationInWindow, from: nil)
        let rect = NSRect(x: start.x, y: start.y, width: point.x - start.x, height: point.y - start.y).standardized
        selection = rect.intersection(view.convert(page.bounds(for: .cropBox), from: page)).intersection(view.visibleRect)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !selection.isEmpty else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
        selection.fill()
        NSColor.controlAccentColor.setStroke()
        NSBezierPath(rect: selection).stroke()
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        guard let view, let page, page.document === view.document,
              !selection.isNull, selection.width >= 2, selection.height >= 2 else {
            NSSound.beep()
            return
        }
        let region = view.convert(selection, to: page).intersection(page.bounds(for: .cropBox))
        detach()
        let board = FileActions.clipboard
        let count = board.changeCount
        guard let document = page.document, document.allowsCopying else { return }
        let index = document.index(for: page)
        guard index != NSNotFound else { return }
        guard !document.isEncrypted, let active = (view as? ReaderPDFView)?.actions?.tabManager.activeTab,
              active.document === document, let revision = active.fileRevision else {
            // An unlocked encrypted page is available only through the live document.
            finish(PDFCopy.png(page: page, region: region), changeCount: count)
            return
        }
        let url = URL(fileURLWithPath: active.path, isDirectory: false)
        let rotation = page.rotation
        // Never share PDFKit's live document with a concurrent renderer.
        Self.renderer.async { [weak self] in
            let data: Data? = autoreleasepool {
                guard PDFFileRevision.read(at: url.resolvingSymlinksInPath()) == revision,
                      let source = CGPDFDocument(url as CFURL), source.allowsCopying,
                      let sourcePage = source.page(at: index + 1) else { return nil }
                return PDFCopy.png(source: sourcePage, rect: region, rotation: rotation)
            }
            DispatchQueue.main.async { [weak self] in self?.finish(data, changeCount: count) }
        }
    }

    private func finish(_ bytes: Data?, changeCount: Int) {
        guard !cancelled else { return }
        let board = FileActions.clipboard
        guard board.changeCount == changeCount else { return }
        guard let data = bytes else {
            UtilityWindows.shared.showError(title: "Cannot Copy Region", message: "Check that the PDF is unchanged and select a readable area on one page.")
            return
        }
        board.clearContents()
        if !board.setData(data, forType: .png) {
            UtilityWindows.shared.showError(title: "Cannot Copy Region", message: "Could not write the image to the clipboard.")
        }
    }
}
