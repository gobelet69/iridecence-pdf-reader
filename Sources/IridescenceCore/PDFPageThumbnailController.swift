import AppKit
import Foundation
import PDFKit

/// Thumbnail card with a neutral frame and page marker
/// ONLY for the currently active page, while keeping unselected page numbers clean and unhighlighted.
@MainActor
private final class ThumbnailPageCardView: NSView {
    let imageView = NSImageView()
    let pageLabel = NSTextField(labelWithString: "1")
    var isCurrentPage: Bool = false {
        didSet { needsDisplay = true; updateLabelStyle() }
    }
    var isHovered: Bool = false {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupSubviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupSubviews() {
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.translatesAutoresizingMaskIntoConstraints = false

        pageLabel.font = .monospacedDigitSystemFont(ofSize: 11.0, weight: .semibold)
        pageLabel.alignment = .center
        pageLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(imageView)
        addSubview(pageLabel)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor, constant: 4.0),
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 106.0),
            imageView.heightAnchor.constraint(equalToConstant: 136.0),

            pageLabel.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 6.0),
            pageLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            pageLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 36.0)
        ])
        updateLabelStyle()
    }

    private func updateLabelStyle() {
        if isCurrentPage {
            pageLabel.font = .monospacedDigitSystemFont(ofSize: 11.0, weight: .bold)
            pageLabel.textColor = .white
        } else {
            pageLabel.font = .monospacedDigitSystemFont(ofSize: 11.0, weight: .medium)
            pageLabel.textColor = .secondaryLabelColor
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let b = bounds
        guard b.width > 20, b.height > 20 else { return }

        let thumbRect = imageView.frame
        let frameRect = thumbRect.insetBy(dx: -3.5, dy: -3.5)
        let framePath = NSBezierPath(roundedRect: frameRect, xRadius: 6.0, yRadius: 6.0)

        if isCurrentPage {
            ReaderAppearance.neutralControlFill.setFill()
            framePath.fill()

            ReaderAppearance.thumbnailOutline.setStroke()
            framePath.lineWidth = 2
            framePath.stroke()

            // Active page number pill — ONLY drawn when `isCurrentPage == true`
            let labelFrame = pageLabel.frame
            let pillWidth = max(48.0, labelFrame.width + 16.0)
            let pillRect = NSRect(
                x: b.midX - pillWidth * 0.5,
                y: labelFrame.minY - 2.0,
                width: pillWidth,
                height: labelFrame.height + 4.0
            )
            let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillRect.height * 0.5, yRadius: pillRect.height * 0.5)
            ReaderAppearance.thumbnailBadge.setFill()
            pillPath.fill()
        } else if isHovered {
            NSColor.secondaryLabelColor.withAlphaComponent(0.06).setFill()
            framePath.fill()
            NSColor.secondaryLabelColor.withAlphaComponent(0.35).setStroke()
            framePath.lineWidth = 1.0
            framePath.stroke()
        } else {
            NSColor.separatorColor.withAlphaComponent(0.45).setStroke()
            let innerBorder = NSBezierPath(roundedRect: thumbRect.insetBy(dx: -1.0, dy: -1.0), xRadius: 4.0, yRadius: 4.0)
            innerBorder.lineWidth = 0.75
            innerBorder.stroke()
        }
    }
}

/// Custom table row view for the thumbnail list that suppresses standard row selection highlights
/// so `ThumbnailPageCardView` controls its own crisp page border and active badge.
@MainActor
private final class ThumbnailTableRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        // Handled by ThumbnailPageCardView
    }
    override func layout() {
        super.layout()
        for subview in subviews where subview is NSVisualEffectView {
            subview.isHidden = true
        }
    }
}

/// Replaces `PDFThumbnailView` in the right inspector with a lazy-cached, unambiguous page thumbnail list
/// where only the active page displays a selection ring and highlighted page number pill.
@MainActor
public final class PDFPageThumbnailController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    public let scrollView: NSScrollView
    public let tableView: NSTableView
    public weak var pdfView: PDFView?

    private weak var currentDocument: PDFDocument?
    private var documentIdentityKey: String = ""
    private var documentURL: URL?
    private var documentIsReadable: Bool = false
    private var activePageIndex: Int = 0
    private var hoveredRow: Int = -1
    private var suppressPageChangeFeedback = false
    private var reloadGeneration: UInt64 = 0
    private var needsReloadWhenVisible: Bool = false
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var hwObserverID: UUID?

    nonisolated private static let thumbQueue = DispatchQueue(label: "org.111iridescence.pdfreader.thumbnails", qos: .userInitiated)
    private static let rowReuseID = NSUserInterfaceItemIdentifier("ThumbRowView")

    // Worker-local CGPDFDocument & reusable scratch buffer accessed strictly on `thumbQueue`
    nonisolated(unsafe) private static var workerURL: URL?
    nonisolated(unsafe) private static var workerCGPDF: CGPDFDocument?
    nonisolated(unsafe) private static var workerScratchPtr: UnsafeMutableRawPointer?
    nonisolated(unsafe) private static var workerScratchCapacity: Int = 0
    nonisolated(unsafe) private static var activeRenderGeneration: UInt64 = 0
    nonisolated private static let sharedColorSpace = CGColorSpaceCreateDeviceRGB()

    private let thumbnailCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        let budgets = AdaptiveResourcePolicy.shared.currentBudgets
        cache.countLimit = budgets.thumbnailCacheCountLimit
        cache.totalCostLimit = budgets.thumbnailCacheByteLimit
        return cache
    }()

    public init(pdfView: PDFView) {
        self.pdfView = pdfView
        self.scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 230, height: 640))
        self.tableView = NSTableView(frame: NSRect(x: 0, y: 0, width: 230, height: 640))
        super.init()
        setupViews()
        setupMemoryPressureHandler()
        hwObserverID = HardwareCapabilities.shared.addObserver { [weak self] _ in
            let budgets = AdaptiveResourcePolicy.shared.currentBudgets
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.thumbnailCache.countLimit = budgets.thumbnailCacheCountLimit
                self.thumbnailCache.totalCostLimit = budgets.thumbnailCacheByteLimit
            }
        }
    }

    deinit {
        memoryPressureSource?.cancel()
        if let hwObserverID {
            HardwareCapabilities.shared.removeObserver(hwObserverID)
        }
    }

    private func setupMemoryPressureHandler() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            self?.thumbnailCache.removeAllObjects()
            Self.releaseWorkerResources()
        }
        source.resume()
        memoryPressureSource = source
    }

    nonisolated private static func releaseWorkerResources() {
        thumbQueue.async {
            workerCGPDF = nil
            workerURL = nil
            if let ptr = workerScratchPtr {
                free(ptr)
                workerScratchPtr = nil
                workerScratchCapacity = 0
            }
        }
    }

    public func clearCache() {
        thumbnailCache.removeAllObjects()
    }

    private func setupViews() {
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ThumbnailCol"))
        col.width = 210.0
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.rowHeight = 164.0
        tableView.style = .plain
        tableView.selectionHighlightStyle = .none
        tableView.intercellSpacing = NSSize(width: 0, height: 12)
        tableView.delegate = self
        tableView.dataSource = self
        tableView.target = self
        tableView.action = #selector(rowClicked(_:))

        let trackingArea = NSTrackingArea(
            rect: tableView.bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        tableView.addTrackingArea(trackingArea)

        scrollView.hasVerticalScroller = true
        // An outside scroller would move the thumbnail column off the pane centre.
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
    }

    public func reload(for document: PDFDocument?, documentPath: String = "") {
        currentDocument = document
        documentIdentityKey = documentPath.isEmpty ? "\(ObjectIdentifier(document as AnyObject).hashValue)" : documentPath
        let resolvedURL = documentPath.isEmpty ? document?.documentURL : URL(fileURLWithPath: documentPath)
        documentURL = resolvedURL
        documentIsReadable = resolvedURL.map { access($0.path, R_OK) == 0 } ?? false
        reloadGeneration &+= 1
        let gen = reloadGeneration
        let nextURL = documentURL
        Self.thumbQueue.async {
            Self.activeRenderGeneration = gen
            if Self.workerURL != nextURL {
                Self.workerURL = nextURL
                Self.workerCGPDF = nextURL.flatMap { CGPDFDocument($0 as CFURL) }
                if nextURL == nil, let ptr = Self.workerScratchPtr {
                    free(ptr)
                    Self.workerScratchPtr = nil
                    Self.workerScratchCapacity = 0
                }
            }
        }
        hoveredRow = -1

        if let doc = document, let curPage = pdfView?.currentPage {
            let idx = doc.index(for: curPage)
            activePageIndex = (idx != NSNotFound && idx >= 0) ? idx : 0
        } else {
            activePageIndex = 0
        }

        if scrollView.isHidden {
            needsReloadWhenVisible = true
            return
        }
        needsReloadWhenVisible = false
        tableView.reloadData()
        if let doc = document, doc.pageCount > 0, activePageIndex < doc.pageCount {
            tableView.scrollRowToVisible(activePageIndex)
        }
    }

    public func reloadIfNeeded() {
        guard needsReloadWhenVisible, !scrollView.isHidden else { return }
        needsReloadWhenVisible = false
        tableView.reloadData()
        if let doc = currentDocument, doc.pageCount > 0, activePageIndex < doc.pageCount {
            tableView.scrollRowToVisible(activePageIndex)
        }
    }

    public func updateActivePageIndex(_ newIndex: Int) {
        guard !suppressPageChangeFeedback else { return }
        guard let doc = currentDocument, newIndex >= 0, newIndex < doc.pageCount else { return }
        let oldIndex = activePageIndex
        guard oldIndex != newIndex else { return }
        activePageIndex = newIndex

        if let oldCell = tableView.view(atColumn: 0, row: oldIndex, makeIfNecessary: false) as? ThumbnailPageCardView {
            oldCell.isCurrentPage = false
        }
        if let newCell = tableView.view(atColumn: 0, row: newIndex, makeIfNecessary: false) as? ThumbnailPageCardView {
            newCell.isCurrentPage = true
        }
        tableView.scrollRowToVisible(newIndex)
    }

    // MARK: - NSTableViewDataSource & Delegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        min(currentDocument?.pageCount ?? 0, 25_000)
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if let reused = tableView.makeView(withIdentifier: Self.rowReuseID, owner: self) as? ThumbnailTableRowView {
            return reused
        }
        let rv = ThumbnailTableRowView()
        rv.identifier = Self.rowReuseID
        return rv
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let doc = currentDocument, row >= 0, row < doc.pageCount else { return nil }

        let id = NSUserInterfaceItemIdentifier("ThumbCardCell")
        let card: ThumbnailPageCardView
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? ThumbnailPageCardView {
            card = reused
        } else {
            card = ThumbnailPageCardView(frame: NSRect(x: 0, y: 0, width: 210, height: tableView.rowHeight))
            card.identifier = id
        }

        card.pageLabel.stringValue = "Page \(row + 1)"
        card.isCurrentPage = (row == activePageIndex)
        card.isHovered = (row == hoveredRow)

        let keyString = "\(documentIdentityKey)#\(row)"
        let cacheKey = keyString as NSString
        if let cached = thumbnailCache.object(forKey: cacheKey) {
            card.imageView.image = cached
        } else if documentIsReadable, let url = documentURL {
            card.imageView.image = nil
            let gen = reloadGeneration
            let targetSize = NSSize(width: 212, height: 272)
            let visibleRange = tableView.rows(in: scrollView.contentView.bounds)
            let prefetchPad = max(2, AdaptiveResourcePolicy.shared.currentBudgets.thumbnailPrefetchRadius * 4)
            let minAcceptableRow = max(0, visibleRange.location - prefetchPad)
            let maxAcceptableRow = (visibleRange.length > 0) ? (visibleRange.location + visibleRange.length + prefetchPad) : Int.max
            Self.thumbQueue.async { [weak self, weak card] in
                guard Self.activeRenderGeneration == gen else { return }
                guard row >= minAcceptableRow && row <= maxAcceptableRow else { return }
                guard let rendered = Self.renderCGPDFThumbnail(url: url, pageIndex: row, targetSize: targetSize),
                      Self.activeRenderGeneration == gen else { return }
                let cost = rendered.cgImage.bytesPerRow * rendered.cgImage.height
                Task { @MainActor [weak self, weak card] in
                    guard let self else { return }
                    let img = NSImage(cgImage: rendered.cgImage, size: rendered.pointSize)
                    self.thumbnailCache.setObject(img, forKey: keyString as NSString, cost: cost)
                    if self.reloadGeneration == gen, let card, card.pageLabel.stringValue == "Page \(row + 1)" {
                        card.imageView.image = img
                    }
                }
            }
        } else if let page = doc.page(at: row) {
            let thumb = page.thumbnail(of: NSSize(width: 212, height: 272), for: .cropBox)
            let cost = 212 * 272 * 4
            thumbnailCache.setObject(thumb, forKey: cacheKey, cost: cost)
            card.imageView.image = thumb
        }

        return card
    }

    nonisolated private static func renderCGPDFThumbnail(url: URL, pageIndex: Int, targetSize: NSSize) -> (cgImage: CGImage, pointSize: NSSize)? {
        autoreleasepool {
            if workerURL != url || workerCGPDF == nil {
                workerURL = url
                workerCGPDF = CGPDFDocument(url as CFURL)
            }
            guard let cgDoc = workerCGPDF, let page = cgDoc.page(at: pageIndex + 1) else { return nil }
            var rect = page.getBoxRect(.cropBox)
            if rect.isEmpty { rect = page.getBoxRect(.mediaBox) }
            guard rect.width > 0, rect.height > 0 else { return nil }

            let rot = page.rotationAngle
            let effectiveSize = (rot == 90 || rot == 270) ? NSSize(width: rect.height, height: rect.width) : rect.size
            let scale = min(targetSize.width / effectiveSize.width, targetSize.height / effectiveSize.height)
            let outW = max(1, Int((effectiveSize.width * scale).rounded()))
            let outH = max(1, Int((effectiveSize.height * scale).rounded()))

            let bpr = ((outW * 4) + 63) & ~63
            let needed = bpr * outH
            if workerScratchPtr == nil || workerScratchCapacity < needed {
                if let old = workerScratchPtr { free(old) }
                var newPtr: UnsafeMutableRawPointer?
                if posix_memalign(&newPtr, 64, needed) == 0, let p = newPtr {
                    workerScratchPtr = p
                    workerScratchCapacity = needed
                } else {
                    workerScratchPtr = nil
                    workerScratchCapacity = 0
                }
            }
            guard let ctx = CGContext(
                data: workerScratchPtr,
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bytesPerRow: workerScratchPtr != nil ? bpr : outW * 4,
                space: sharedColorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else { return nil }

            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
            let transform = page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: outW, height: outH), rotate: 0, preserveAspectRatio: true)
            ctx.concatenate(transform)
            ctx.drawPDFPage(page)

            guard let cgImg = ctx.makeImage() else { return nil }
            return (cgImg, NSSize(width: CGFloat(outW) * 0.5, height: CGFloat(outH) * 0.5))
        }
    }

    @objc private func rowClicked(_ sender: Any?) {
        let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        guard let doc = currentDocument, row >= 0, row < doc.pageCount, let page = doc.page(at: row) else { return }

        let oldIndex = activePageIndex
        activePageIndex = row
        if let oldCell = tableView.view(atColumn: 0, row: oldIndex, makeIfNecessary: false) as? ThumbnailPageCardView {
            oldCell.isCurrentPage = false
        }
        if let newCell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ThumbnailPageCardView {
            newCell.isCurrentPage = true
        }

        suppressPageChangeFeedback = true
        pdfView?.navigateCleanly(to: page)
        suppressPageChangeFeedback = false
    }

    @objc public func mouseMoved(with event: NSEvent) {
        let pt = tableView.convert(event.locationInWindow, from: nil)
        let row = tableView.visibleRect.contains(pt) ? tableView.row(at: pt) : -1
        guard row != hoveredRow else { return }
        let old = hoveredRow
        hoveredRow = row
        if old >= 0, let oldCell = tableView.view(atColumn: 0, row: old, makeIfNecessary: false) as? ThumbnailPageCardView {
            oldCell.isHovered = false
        }
        if row >= 0, let newCell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ThumbnailPageCardView {
            newCell.isHovered = true
        }
    }

    @objc public func mouseExited(with event: NSEvent) {
        let old = hoveredRow
        hoveredRow = -1
        if old >= 0, let oldCell = tableView.view(atColumn: 0, row: old, makeIfNecessary: false) as? ThumbnailPageCardView {
            oldCell.isHovered = false
        }
    }
}
