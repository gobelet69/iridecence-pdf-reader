import AppKit
import Foundation
import PDFKit

public final class PDFSearchResultItem: NSObject {
    public let selection: PDFSelection?
    public let path: String?
    public let pageIndex: Int
    public let snippet: String
    public let fileName: String?

    public init(selection: PDFSelection, pageIndex: Int, snippet: String) {
        self.selection = selection
        self.path = nil
        self.pageIndex = pageIndex
        self.snippet = snippet
        self.fileName = nil
        super.init()
    }

    public init(match: WorkspaceSearchMatch) {
        self.selection = nil
        self.path = match.pdfPath
        self.pageIndex = match.pageIndex
        self.snippet = match.snippet
        self.fileName = match.fileName
        super.init()
    }
}

/// Right-hand inspector controller for Segment 2 (In-Document Search).
/// Supports synchronous search for documents `<= 500` pages and asynchronous `beginFindString` for `> 500` pages,
/// preventing stale search notifications from previous tabs (BUG-04 fix).
@MainActor
public final class PDFSearchController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate, PDFDocumentDelegate {
    public static let maxResultsCap: Int = 500
    public static let asyncPageThreshold: Int = 500

    public let containerView: NSView
    public let searchField: NSSearchField
    public private(set) var searchScope = 0
    private let scopeMenu = NSMenu(title: "Search Scope")
    public var searchRootProvider: ((Int) -> String?)?
    public var indexingProvider: (() -> Bool)?
    public var onOpenSearchResult: ((String, Int) -> Void)?
    private var searchGeneration = UUID()
    private var workspaceSearchTask: Task<Void, Never>?
    public let statusLabel: NSTextField
    public let outlineView: NSOutlineView
    public let scrollView: NSScrollView
    public let emptyStateView: EmptyStateView

    public weak var pdfView: PDFView?
    public private(set) var results: [PDFSearchResultItem] = []

    private let hoverCoordinator = HoverCoordinator()
    private weak var activeSearchDocument: PDFDocument?
    private static let rowReuseID = NSUserInterfaceItemIdentifier("SearchRowView")
    private static let singleCellID = NSUserInterfaceItemIdentifier("SearchSingleCell")
    private static let workspaceCellID = NSUserInterfaceItemIdentifier("SearchWorkspaceCell")

    public init(pdfView: PDFView?) {
        self.pdfView = pdfView
        self.containerView = NSView(frame: NSRect(x: 0, y: 0, width: 230, height: 660))
        self.searchField = NSSearchField(string: "")
        self.statusLabel = NSTextField(labelWithString: "")
        self.outlineView = NSOutlineView(frame: NSRect(x: 0, y: 0, width: 230, height: 600))
        self.scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 230, height: 600))
        self.emptyStateView = EmptyStateView(
            symbolName: "magnifyingglass",
            title: "Search in this document",
            subtitle: "Type a word or phrase above to find matches"
        )
        super.init()
        setupViews()
    }

    deinit {
        workspaceSearchTask?.cancel()
    }

    private func setupViews() {
        searchField.placeholderString = "Search in document…"
        searchField.delegate = self
        searchField.font = .systemFont(ofSize: 12)
        searchField.setAccessibilityLabel("Search in Document")
        searchField.translatesAutoresizingMaskIntoConstraints = false
        for (index, title) in ["Current PDF", "Current Folder", "Workspace"].enumerated() {
            let item = scopeMenu.addItem(withTitle: title, action: #selector(scopeChanged(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.state = index == searchScope ? .on : .off
        }
        searchField.searchMenuTemplate = scopeMenu

        statusLabel.font = .systemFont(ofSize: 11.0, weight: .medium)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.isHidden = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SearchColumn"))
        col.width = 210.0
        col.resizingMask = .autoresizingMask
        outlineView.addTableColumn(col)
        outlineView.outlineTableColumn = col
        outlineView.headerView = nil
        outlineView.backgroundColor = .clear
        outlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outlineView.rowHeight = 42
        outlineView.style = .sourceList
        outlineView.delegate = self
        outlineView.dataSource = self
        outlineView.target = self
        outlineView.action = #selector(searchResultClicked(_:))

        let trackingArea = NSTrackingArea(
            rect: outlineView.bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        outlineView.addTrackingArea(trackingArea)

        scrollView.hasVerticalScroller = true
        scrollView.documentView = outlineView
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.isHidden = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(searchViewportResized(_:)),
            name: NSView.frameDidChangeNotification,
            object: scrollView.contentView
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollBoundsChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        containerView.addSubview(searchField)
        containerView.addSubview(statusLabel)
        containerView.addSubview(scrollView)
        containerView.addSubview(emptyStateView)

        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: containerView.topAnchor),
            searchField.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -12),

            statusLabel.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 4),
            statusLabel.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 12.0),
            statusLabel.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -12.0),
            statusLabel.heightAnchor.constraint(equalToConstant: 15.0),

            scrollView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 4.0),
            scrollView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),

            emptyStateView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 4.0),
            emptyStateView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            emptyStateView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor)
        ])
    }

    public func cancelAndReset() {
        searchGeneration = UUID()
        workspaceSearchTask?.cancel()
        workspaceSearchTask = nil
        if let doc = activeSearchDocument {
            if doc.isFinding { doc.cancelFindString() }
            if doc.delegate === self { doc.delegate = nil }
        }
        activeSearchDocument = nil
        hoverCoordinator.clear(in: outlineView)
        results.removeAll()
        searchField.stringValue = ""
        pdfView?.highlightedSelections = nil
        outlineView.reloadData()
        statusLabel.stringValue = ""
        statusLabel.isHidden = true
        scrollView.isHidden = true
        emptyStateView.updateContent(
            symbolName: "magnifyingglass",
            title: "Search in this document",
            subtitle: "Type a word or phrase above to find matches"
        )
        emptyStateView.isHidden = false
    }

    public func performSearch(_ query: String) {
        if searchField.stringValue != query {
            searchField.stringValue = query
        }
        executeSearch(query)
    }

    @discardableResult
    public func highlightMatch(_ query: String, onPage pageIndex: Int) -> Bool {
        guard !query.isEmpty, let pdfView, let page = pdfView.document?.page(at: pageIndex),
              let text = page.string else { return false }
        let range = (text as NSString).range(of: query, options: [.caseInsensitive, .diacriticInsensitive])
        guard range.location != NSNotFound, let selection = page.selection(for: range) else { return false }
        selection.color = .systemYellow
        pdfView.highlightedSelections = [selection]
        pdfView.go(to: selection)
        pdfView.setCurrentSelection(selection, animate: true)
        return true
    }

    private func highlightCurrentPage(_ query: String) {
        guard !query.isEmpty, let pdfView, let page = pdfView.currentPage, let text = page.string else { return }
        let value = text as NSString
        var start = 0
        var selections: [PDFSelection] = []
        while start < value.length && selections.count < Self.maxResultsCap {
            let range = value.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: start, length: value.length - start))
            guard range.location != NSNotFound, range.length > 0 else { break }
            if let selection = page.selection(for: range) {
                selection.color = .systemYellow
                selections.append(selection)
            }
            start = range.location + range.length
        }
        pdfView.highlightedSelections = selections
    }

    private func executeSearch(_ rawQuery: String) {
        let generation = UUID()
        searchGeneration = generation
        workspaceSearchTask?.cancel()
        workspaceSearchTask = nil
        if let prevDoc = activeSearchDocument {
            if prevDoc.isFinding { prevDoc.cancelFindString() }
            if prevDoc.delegate === self { prevDoc.delegate = nil }
        }
        activeSearchDocument = nil
        hoverCoordinator.clear(in: outlineView)
        results.removeAll()

        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if searchScope > 0, !trimmed.isEmpty {
            guard SettingsManager.shared.deepWorkspaceSearch else {
                statusLabel.stringValue = "Enable workspace indexing in Settings"
                statusLabel.isHidden = false
                scrollView.isHidden = true
                emptyStateView.isHidden = true
                outlineView.reloadData()
                return
            }
            guard let root = searchRootProvider?(searchScope) else {
                statusLabel.stringValue = "Open a workspace to search here"
                statusLabel.isHidden = false
                outlineView.reloadData()
                return
            }
            pdfView?.highlightedSelections = nil
            statusLabel.stringValue = "Searching indexed PDFs…"
            statusLabel.isHidden = false
            let limit = Self.maxResultsCap
            workspaceSearchTask = Task.detached(priority: .userInitiated) { [weak self] in
                let matches = WorkspaceIndex.shared.search(trimmed, maxResults: limit, within: root)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.searchGeneration == generation else { return }
                    self.results = matches.map(PDFSearchResultItem.init(match:))
                    self.outlineView.reloadData()
                    self.updateVisibilityAfterSearch(isSearchingAsync: false)
                    self.highlightCurrentPage(trimmed)
                }
            }
            return
        }
        guard !trimmed.isEmpty, let pdfView, let doc = pdfView.document else {
            pdfView?.highlightedSelections = nil
            outlineView.reloadData()
            statusLabel.stringValue = ""
            statusLabel.isHidden = true
            scrollView.isHidden = true
            emptyStateView.updateContent(
                symbolName: "magnifyingglass",
                title: "Search in this document",
                subtitle: "Type a word or phrase above to find matches"
            )
            emptyStateView.isHidden = false
            return
        }

        activeSearchDocument = doc
        let pageCount = doc.pageCount

        if pageCount <= Self.asyncPageThreshold {
            let found = doc.findString(trimmed, withOptions: [.caseInsensitive, .diacriticInsensitive])
            var highlighted: [PDFSelection] = []

            for sel in found.prefix(Self.maxResultsCap) {
                sel.color = .systemYellow
                highlighted.append(sel)
                let item = Self.buildResultItem(from: sel, in: doc)
                results.append(item)
            }

            pdfView.highlightedSelections = highlighted
            outlineView.reloadData()
            updateVisibilityAfterSearch(isSearchingAsync: false)
        } else {
            doc.delegate = self
            statusLabel.stringValue = "Searching…"
            statusLabel.isHidden = false
            doc.beginFindString(trimmed, withOptions: [.caseInsensitive, .diacriticInsensitive])
        }
    }

    public static func buildResultItem(from selection: PDFSelection, in doc: PDFDocument) -> PDFSearchResultItem {
        var pageIdx = 0
        if let firstPage = selection.pages.first {
            let idx = doc.index(for: firstPage)
            if idx != NSNotFound && idx >= 0 {
                pageIdx = idx
            }
        }

        let matchText = (selection.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var snippet = matchText
        if let lineSelection = selection.copy() as? PDFSelection {
            lineSelection.extendForLineBoundaries()
            if let lineStr = lineSelection.string?.trimmingCharacters(in: .whitespacesAndNewlines), !lineStr.isEmpty {
                let singleLine = lineStr.components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if !singleLine.isEmpty {
                    snippet = singleLine
                }
            }
        } else if let page = doc.page(at: pageIdx), let pageStr = page.string, !matchText.isEmpty {
            if let range = pageStr.range(of: matchText, options: [.caseInsensitive, .diacriticInsensitive]) {
                snippet = WorkspaceIndex.buildSnippet(in: pageStr, matchRange: range, contextChars: 28)
            }
        }
        if snippet.count > 100 {
            let start = snippet.startIndex
            let end = snippet.index(start, offsetBy: 97)
            snippet = String(snippet[start..<end]) + "…"
        }
        if snippet.isEmpty {
            snippet = "Match on page \(pageIdx + 1)"
        }
        return PDFSearchResultItem(selection: selection, pageIndex: pageIdx, snippet: snippet)
    }

    private func updateVisibilityAfterSearch(isSearchingAsync: Bool) {
        let count = results.count
        if count == 0 {
            scrollView.isHidden = true
            statusLabel.stringValue = isSearchingAsync ? "Searching…" : "0 matches"
            statusLabel.isHidden = false
            emptyStateView.updateContent(
                symbolName: "magnifyingglass",
                title: "No matches found",
                subtitle: "Try a different keyword or check your spelling"
            )
            emptyStateView.isHidden = false
        } else {
            emptyStateView.isHidden = true
            scrollView.isHidden = false
            let suffix = count == 1 ? "match" : "matches"
            statusLabel.stringValue = isSearchingAsync ? "\(count) \(suffix) (searching…)" : "\(count) \(suffix)"
            statusLabel.isHidden = false
        }
        if searchScope > 0, indexingProvider?() == true {
            statusLabel.stringValue += " — indexing…"
        }
    }

    // MARK: - PDFDocumentDelegate (Async Search > 500 pages)

    nonisolated public func didMatchString(_ instance: PDFSelection) {
        nonisolated(unsafe) let matchedSelection = instance
        let handleMatch: @MainActor () -> Void = { [weak self] in
            guard let self, let doc = self.activeSearchDocument, doc === self.pdfView?.document else { return }
            guard self.results.count < Self.maxResultsCap else {
                doc.cancelFindString()
                return
            }
            matchedSelection.color = .systemYellow
            let item = Self.buildResultItem(from: matchedSelection, in: doc)
            self.results.append(item)
            if self.results.count % 20 == 0 {
                self.outlineView.reloadData()
                self.updateVisibilityAfterSearch(isSearchingAsync: true)
            }
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { handleMatch() }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { handleMatch() } }
        }
    }

    nonisolated public func documentDidEndDocumentFind(_ notification: Notification) {
        let handleEnd: @MainActor () -> Void = { [weak self] in
            guard let self, let doc = self.activeSearchDocument, doc === self.pdfView?.document else { return }
            self.pdfView?.highlightedSelections = self.results.compactMap(\.selection)
            self.outlineView.reloadData()
            self.updateVisibilityAfterSearch(isSearchingAsync: false)
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { handleEnd() }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { handleEnd() } }
        }
    }

    // MARK: - NSTextFieldDelegate

    public func controlTextDidChange(_ obj: Notification) {
        executeSearch(searchField.stringValue)
    }

    @objc private func scopeChanged(_ sender: NSMenuItem) {
        searchScope = sender.tag
        for item in scopeMenu.items { item.state = item.tag == searchScope ? .on : .off }
        searchField.searchMenuTemplate = scopeMenu
        switch searchScope {
        case 1: searchField.placeholderString = "Search in folder…"
        case 2: searchField.placeholderString = "Search in workspace…"
        default: searchField.placeholderString = "Search in document…"
        }
        executeSearch(searchField.stringValue)
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            guard !results.isEmpty else { return true }
            let current = outlineView.selectedRow
            let next = (current < 0 || current + 1 >= results.count) ? 0 : (current + 1)
            outlineView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
            outlineView.scrollRowToVisible(next)
            jumpToRow(next)
            return true
        } else if commandSelector == #selector(NSResponder.moveDown(_:)) {
            guard !results.isEmpty else { return true }
            let next = min(outlineView.selectedRow + 1, results.count - 1)
            outlineView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
            outlineView.scrollRowToVisible(next)
            jumpToRow(next)
            return true
        } else if commandSelector == #selector(NSResponder.moveUp(_:)) {
            guard !results.isEmpty else { return true }
            let prev = max(outlineView.selectedRow - 1, 0)
            outlineView.selectRowIndexes(IndexSet(integer: prev), byExtendingSelection: false)
            outlineView.scrollRowToVisible(prev)
            jumpToRow(prev)
            return true
        } else if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelAndReset()
            return true
        }
        return false
    }

    // MARK: - NSOutlineViewDataSource & Delegate

    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        item == nil ? results.count : 0
    }

    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        false
    }

    public func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        (item as? PDFSearchResultItem)?.fileName == nil ? 30 : 44
    }

    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard item == nil, index >= 0, index < results.count else { return NSObject() }
        return results[index]
    }

    public func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rowView: GlassTableRowView
        if let reused = outlineView.makeView(withIdentifier: Self.rowReuseID, owner: self) as? GlassTableRowView {
            rowView = reused
        } else {
            rowView = GlassTableRowView()
            rowView.identifier = Self.rowReuseID
        }
        let idx = outlineView.row(forItem: item)
        rowView.isHovered = (idx >= 0 && idx == hoverCoordinator.currentRow)
        return rowView
    }

    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let res = item as? PDFSearchResultItem else { return nil }
        if let fileName = res.fileName {
            let cell: SearchWorkspaceCellView
            if let reused = outlineView.makeView(withIdentifier: Self.workspaceCellID, owner: self) as? SearchWorkspaceCellView {
                cell = reused
            } else {
                cell = SearchWorkspaceCellView(frame: NSRect(x: 0, y: 0, width: tableColumn?.width ?? outlineView.bounds.width, height: 44))
                cell.identifier = Self.workspaceCellID
            }
            cell.fileLabel.stringValue = fileName
            cell.snippetLabel.stringValue = res.snippet
            cell.pageBadge.stringValue = "p.\(res.pageIndex + 1)"
            return cell
        }

        let cell: SearchSingleCellView
        if let reused = outlineView.makeView(withIdentifier: Self.singleCellID, owner: self) as? SearchSingleCellView {
            cell = reused
        } else {
            cell = SearchSingleCellView(frame: NSRect(x: 0, y: 0, width: tableColumn?.width ?? outlineView.bounds.width, height: 30))
            cell.identifier = Self.singleCellID
        }
        cell.snippetLabel.stringValue = res.snippet
        cell.pageBadge.stringValue = "p.\(res.pageIndex + 1)"
        return cell
    }

    @objc private func searchResultClicked(_ sender: Any?) {
        let row = outlineView.clickedRow >= 0 ? outlineView.clickedRow : outlineView.selectedRow
        jumpToRow(row)
    }

    public func outlineViewSelectionDidChange(_ notification: Notification) {
        jumpToRow(outlineView.selectedRow)
    }

    private func jumpToRow(_ row: Int) {
        guard row >= 0, row < results.count, let pdfView else { return }
        let item = results[row]
        if let path = item.path { onOpenSearchResult?(path, item.pageIndex); return }
        guard let selection = item.selection else { return }
        pdfView.go(to: selection)
        pdfView.setCurrentSelection(selection, animate: true)
    }

    // MARK: - Hover Tracking

    @objc private func searchViewportResized(_ notification: Notification) {
        outlineView.sizeLastColumnToFit()
    }

    @objc private func scrollBoundsChanged(_ notification: Notification) {
        hoverCoordinator.clear(in: outlineView)
    }

    @objc public func mouseMoved(with event: NSEvent) {
        hoverCoordinator.handleMouseMoved(with: event, in: outlineView)
    }

    @objc public func mouseExited(with event: NSEvent) {
        hoverCoordinator.clear(in: outlineView)
    }
}

@MainActor
private final class SearchSingleCellView: NSView {
    let snippetLabel = NSTextField(labelWithString: "")
    let pageBadge = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        snippetLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        snippetLabel.textColor = .labelColor
        snippetLabel.lineBreakMode = .byTruncatingTail
        snippetLabel.maximumNumberOfLines = 1
        snippetLabel.usesSingleLineMode = true
        snippetLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        snippetLabel.translatesAutoresizingMaskIntoConstraints = false

        pageBadge.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        pageBadge.textColor = .secondaryLabelColor
        pageBadge.alignment = .right
        pageBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        pageBadge.setContentHuggingPriority(.required, for: .horizontal)
        pageBadge.translatesAutoresizingMaskIntoConstraints = false

        addSubview(snippetLabel)
        addSubview(pageBadge)

        NSLayoutConstraint.activate([
            snippetLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6.0),
            snippetLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            snippetLabel.trailingAnchor.constraint(lessThanOrEqualTo: pageBadge.leadingAnchor, constant: -6.0),

            pageBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12.0),
            pageBadge.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
private final class SearchWorkspaceCellView: NSView {
    let fileLabel = NSTextField(labelWithString: "")
    let snippetLabel = NSTextField(labelWithString: "")
    let pageBadge = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        fileLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        fileLabel.lineBreakMode = .byTruncatingMiddle
        fileLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fileLabel.translatesAutoresizingMaskIntoConstraints = false

        snippetLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        snippetLabel.textColor = .secondaryLabelColor
        snippetLabel.lineBreakMode = .byTruncatingTail
        snippetLabel.maximumNumberOfLines = 1
        snippetLabel.usesSingleLineMode = true
        snippetLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        snippetLabel.translatesAutoresizingMaskIntoConstraints = false

        pageBadge.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        pageBadge.textColor = .secondaryLabelColor
        pageBadge.alignment = .right
        pageBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        pageBadge.setContentHuggingPriority(.required, for: .horizontal)
        pageBadge.translatesAutoresizingMaskIntoConstraints = false

        addSubview(fileLabel)
        addSubview(snippetLabel)
        addSubview(pageBadge)

        NSLayoutConstraint.activate([
            fileLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            fileLabel.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            fileLabel.trailingAnchor.constraint(lessThanOrEqualTo: pageBadge.leadingAnchor, constant: -6),
            snippetLabel.leadingAnchor.constraint(equalTo: fileLabel.leadingAnchor),
            snippetLabel.topAnchor.constraint(equalTo: fileLabel.bottomAnchor, constant: 1),
            snippetLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            pageBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            pageBadge.topAnchor.constraint(equalTo: topAnchor, constant: 3)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
