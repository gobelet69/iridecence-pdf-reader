import AppKit
import Foundation
@preconcurrency import Dispatch

/// Keep the decorative subviews inside the button's single hit target.
private final class WorkspaceHeaderButton: ReaderChromeButton {
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
}

@MainActor
public final class WorkspaceOutlineController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    public let outlineView: NSOutlineView
    public let scrollView: NSScrollView
    public let containerView: NSVisualEffectView
    public let headerLabel: NSTextField
    public var onChooseWorkspace: (() -> Void)?
    var onToggleWorkspaceFavorite: ((String) -> Void)?
    public let emptyStateView: EmptyStateView

    public private(set) var rootNode: WorkspaceNode?
    public var onSelectPDF: ((URL) -> Void)?
    public var onOpenFolderAsWorkspace: ((URL) -> Void)?
    public var onRequestICloudDownload: ((URL) -> Void)?

    private let workspaceHeader = WorkspaceHeaderButton()
    private var activeDocumentKey: String?
    private let hoverCoordinator = HoverCoordinator()
    private var suppressSelectionCallback = false
    private var directoryWatchSource: DispatchSourceFileSystemObject?
    private var directoryFileDescriptor: Int32 = -1
    private var debounceReloadWorkItem: DispatchWorkItem?
    private static let rowReuseID = NSUserInterfaceItemIdentifier("WorkspaceRowView")
    private static let cellLocalID = NSUserInterfaceItemIdentifier("WorkspaceCellLocal")
    private static let cellBadgeID = NSUserInterfaceItemIdentifier("WorkspaceCellBadge")
    private static let cellSpinnerID = NSUserInterfaceItemIdentifier("WorkspaceCellSpinner")
    private static var symbolCache: [String: NSImage] = [:]

    private static func cachedSymbol(_ name: String) -> NSImage? {
        if let img = symbolCache[name] { return img }
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        img.isTemplate = true
        symbolCache[name] = img
        return img
    }

    public override init() {
        self.outlineView = NSOutlineView(frame: NSRect(x: 0, y: 0, width: 230, height: 680))
        self.scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 230, height: 680))
        self.containerView = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 230, height: 740))
        self.headerLabel = NSTextField(labelWithString: "WORKSPACE")
        self.emptyStateView = EmptyStateView(
            symbolName: "folder.badge.questionmark",
            title: "No PDFs in Workspace",
            subtitle: "Add PDF files to this folder in Finder to browse them here"
        )
        super.init()
        setupViews()
    }

    deinit {
        directoryWatchSource?.cancel()
    }

    private func setupViews() {

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("WorkspaceColumn"))
        col.width = 210.0
        col.resizingMask = .autoresizingMask
        outlineView.addTableColumn(col)
        outlineView.outlineTableColumn = col
        outlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outlineView.headerView = nil
        outlineView.backgroundColor = .clear
        outlineView.rowHeight = UIConstants.rowHeightCompact
        outlineView.indentationPerLevel = 12
        outlineView.style = .sourceList
        outlineView.delegate = self
        outlineView.dataSource = self
        outlineView.target = self
        outlineView.action = #selector(workspaceClicked(_:))
        outlineView.doubleAction = #selector(workspaceDoubleClicked(_:))

        let menu = NSMenu(title: "WorkspaceContext")
        menu.delegate = self
        outlineView.menu = menu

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
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(workspaceViewportDidResize(_:)),
            name: NSView.frameDidChangeNotification,
            object: scrollView.contentView
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollBoundsChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        let header = workspaceHeader
        header.title = ""
        header.bezelStyle = .toolbar
        header.isBordered = false
        header.target = self
        header.action = #selector(showWorkspaces(_:))
        header.toolTip = "Switch Workspace"
        header.setAccessibilityElement(true)
        header.setAccessibilityRole(.button)
        header.setAccessibilityLabel("Switch Workspace")
        header.setAccessibilityValue(headerLabel.stringValue)
        header.translatesAutoresizingMaskIntoConstraints = false

        let workspaceIcon = NSImageView(image: NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil)
                                        ?? NSImage())
        workspaceIcon.contentTintColor = .secondaryLabelColor
        workspaceIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)

        headerLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        headerLabel.lineBreakMode = .byTruncatingTail
        headerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let chooser = NSImageView(image: NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)
                                  ?? NSImage())
        chooser.contentTintColor = .secondaryLabelColor
        chooser.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .medium)

        for view in [workspaceIcon, headerLabel, chooser] {
            view.setAccessibilityElement(false)
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
        }

        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(header)
        let separator = ReaderHairline(vertical: false)
        emptyStateView.isHidden = true

        containerView.material = .sidebar
        containerView.blendingMode = .behindWindow
        containerView.state = .followsWindowActiveState
        containerView.autoresizingMask = [.width, .height]

        let browser = NSView()
        browser.translatesAutoresizingMaskIntoConstraints = false
        ReaderAppearance.applyPanelBackground(to: browser, color: ReaderAppearance.panel)
        containerView.addSubview(browser)
        [headerRow, separator, scrollView, emptyStateView].forEach { browser.addSubview($0) }

        NSLayoutConstraint.activate([
            browser.topAnchor.constraint(equalTo: containerView.topAnchor),
            browser.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            browser.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            browser.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),

            headerRow.topAnchor.constraint(equalTo: browser.topAnchor),
            headerRow.leadingAnchor.constraint(equalTo: browser.leadingAnchor),
            headerRow.trailingAnchor.constraint(equalTo: browser.trailingAnchor),
            headerRow.heightAnchor.constraint(equalToConstant: ReaderAppearance.paneHeaderHeight),
            header.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            header.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: ReaderAppearance.paneControlHeight),

            workspaceIcon.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 10),
            workspaceIcon.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            workspaceIcon.widthAnchor.constraint(equalToConstant: 20),
            workspaceIcon.heightAnchor.constraint(equalToConstant: 20),
            headerLabel.leadingAnchor.constraint(equalTo: workspaceIcon.trailingAnchor, constant: 4),
            headerLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            chooser.leadingAnchor.constraint(equalTo: headerLabel.trailingAnchor, constant: 2),
            chooser.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            chooser.widthAnchor.constraint(equalToConstant: 18),
            chooser.heightAnchor.constraint(equalToConstant: 18),
            chooser.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -12),

            separator.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: browser.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: browser.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: browser.bottomAnchor),

            emptyStateView.topAnchor.constraint(equalTo: separator.bottomAnchor),
            emptyStateView.leadingAnchor.constraint(equalTo: browser.leadingAnchor, constant: 8),
            emptyStateView.trailingAnchor.constraint(equalTo: browser.trailingAnchor, constant: -8),
            emptyStateView.bottomAnchor.constraint(equalTo: browser.bottomAnchor, constant: -8)
        ])
    }

    @objc private func showWorkspaces(_ sender: NSButton) {
        let recent = UserDefaults.standard.stringArray(forKey: SettingsKeys.recentWorkspaces) ?? []
        workspaceMenu(recent: recent).popUp(positioning: nil, at: NSPoint(x: 10, y: sender.bounds.minY), in: sender)
    }

    func workspaceMenu(recent: [String]) -> NSMenu {
        let menu = NSMenu(title: "Workspaces")
        let currentPath = rootNode?.path
        let currentKey = currentPath.map(UIConstants.canonicalPath)
        let otherPaths = recent.filter { UIConstants.canonicalPath($0) != currentKey }
        let paths = (currentPath.map { [$0] } ?? []) + otherPaths
        for path in paths {
            let isCurrent = path == currentPath
            let name = isCurrent ? headerLabel.stringValue : URL(fileURLWithPath: path).lastPathComponent
            let item = menu.addItem(withTitle: name,
                                    action: #selector(openRecentWorkspace(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = path
            item.toolTip = path
            item.state = isCurrent ? .on : .off
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        if let currentPath, onToggleWorkspaceFavorite != nil {
            let isPinned = HomeFavorite.load().contains { $0.isWorkspace && $0.key == currentKey }
            let title = isPinned ? "Remove Workspace from Favorites" : "Add Workspace to Favorites"
            let item = menu.addItem(withTitle: title, action: #selector(toggleWorkspaceFavorite(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = currentPath
        }
        menu.addItem(withTitle: "Open Workspace…", action: #selector(chooseWorkspace(_:)), keyEquivalent: "").target = self
        return menu
    }

    @objc private func openRecentWorkspace(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        guard UIConstants.canonicalPath(path) != rootNode.map({ UIConstants.canonicalPath($0.path) }) else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            chooseWorkspace(sender)
            return
        }
        onOpenFolderAsWorkspace?(URL(fileURLWithPath: path, isDirectory: true))
    }

    @objc private func toggleWorkspaceFavorite(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        onToggleWorkspaceFavorite?(path)
    }

    @objc private func chooseWorkspace(_ sender: Any?) {
        onChooseWorkspace?()
    }

    public func loadWorkspace(rootURL: URL) {
        activeDocumentKey = nil
        hoverCoordinator.clear(in: outlineView)
        let folderName = rootURL.lastPathComponent.isEmpty ? "WORKSPACE" : rootURL.lastPathComponent
        headerLabel.stringValue = folderName
        workspaceHeader.setAccessibilityValue(folderName)

        let root = WorkspaceNode(
            name: rootURL.lastPathComponent,
            path: rootURL.path,
            isDirectory: true
        )
        root.loadChildrenSynchronously()
        applyActiveDownloadStates(in: root)
        self.rootNode = root
        outlineView.reloadData()

        let isEmpty = root.children.isEmpty
        scrollView.isHidden = isEmpty
        emptyStateView.isHidden = !isEmpty

        startDirectoryWatcher(for: rootURL.path)
        AppLogger.shared.log(.workspace, "Loaded workspace tree at \(rootURL.path) (\(root.children.count) top-level items)")
    }

    public func reloadCurrentWorkspace() {
        guard let root = rootNode else { return }
        let expandedPaths = collectExpandedDirectoryPaths()
        let selectedKey = (outlineView.item(atRow: outlineView.selectedRow) as? WorkspaceNode).map {
            ICloudCoordinator.canonicalLogicalKey(for: URL(fileURLWithPath: $0.path))
        }

        root.loadChildrenSynchronously()
        applyActiveDownloadStates(in: root)
        outlineView.reloadData()

        let isEmpty = root.children.isEmpty
        scrollView.isHidden = isEmpty
        emptyStateView.isHidden = !isEmpty

        suppressSelectionCallback = true
        defer { suppressSelectionCallback = false }

        restoreExpandedDirectories(expandedPaths, in: root)
        if let key = selectedKey {
            selectNodeWithLogicalKey(key)
        }
    }

    /// Synchronizes any active or completed `ICloudDownloadManager` sessions into a newly scanned `WorkspaceNode` tree.
    private func applyActiveDownloadStates(in parent: WorkspaceNode) {
        guard !ICloudDownloadManager.shared.sessions.isEmpty else { return }
        for child in parent.children {
            let key = ICloudCoordinator.canonicalLogicalKey(for: URL(fileURLWithPath: child.path))
            if let session = ICloudDownloadManager.shared.sessions[key] {
                // A previously downloaded item may have been evicted by iCloud.
                // Keep the freshly scanned cloud-only state in that case.
                if session.status != .downloadedVerified || child.iCloudStatus != .cloudOnly {
                    child.iCloudStatus = session.status
                }
                if session.status == .downloadedVerified && child.iCloudStatus != .cloudOnly {
                    child.path = session.logicalURL.path
                }
            }
            if child.isDirectory && child.isLoaded {
                applyActiveDownloadStates(in: child)
            }
        }
    }

    /// Updates matching workspace nodes in-place when `ICloudDownloadManager` reports a state transition.
    public func updateNode(for session: ICloudDownloadSession) {
        guard let root = rootNode else { return }

        func updateInTree(_ parent: WorkspaceNode) -> Bool {
            var found = false
            for child in parent.children {
                let childKey = ICloudCoordinator.canonicalLogicalKey(for: URL(fileURLWithPath: child.path))
                if childKey == session.canonicalKey {
                    child.iCloudStatus = session.status
                    if session.status == .downloadedVerified || session.status == .local {
                        child.path = session.logicalURL.path
                    }
                    outlineView.reloadItem(child)
                    found = true
                }
                if child.isDirectory && child.isLoaded {
                    if updateInTree(child) {
                        found = true
                    }
                }
            }
            return found
        }

        _ = updateInTree(root)
    }

    // MARK: - External File-System Synchronization (`DispatchSourceFileSystemObject`)

    private func startDirectoryWatcher(for dirPath: String) {
        directoryWatchSource?.cancel()
        directoryWatchSource = nil

        let fd = open(dirPath, O_EVTONLY)
        guard fd >= 0 else { return }
        directoryFileDescriptor = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .attrib, .extend],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleDebouncedReload()
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        directoryWatchSource = source
    }

    private func scheduleDebouncedReload() {
        debounceReloadWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.reloadCurrentWorkspace()
            }
        }
        debounceReloadWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: item)
    }

    private func collectExpandedDirectoryPaths() -> Set<String> {
        var expanded: Set<String> = []
        let rowCount = outlineView.numberOfRows
        for r in 0..<rowCount {
            if let node = outlineView.item(atRow: r) as? WorkspaceNode,
               node.isDirectory,
               outlineView.isItemExpanded(node) {
                expanded.insert(UIConstants.canonicalPath(node.path))
            }
        }
        return expanded
    }

    private func restoreExpandedDirectories(_ expandedPaths: Set<String>, in parent: WorkspaceNode) {
        for child in parent.children where child.isDirectory {
            let canon = UIConstants.canonicalPath(child.path)
            if expandedPaths.contains(canon) {
                if !child.isLoaded {
                    child.loadChildrenSynchronously()
                    applyActiveDownloadStates(in: child)
                }
                outlineView.expandItem(child)
                restoreExpandedDirectories(expandedPaths, in: child)
            }
        }
    }

    private func selectNodeWithLogicalKey(_ targetKey: String) {
        let rowCount = outlineView.numberOfRows
        for r in 0..<rowCount {
            if let node = outlineView.item(atRow: r) as? WorkspaceNode {
                let key = ICloudCoordinator.canonicalLogicalKey(for: URL(fileURLWithPath: node.path))
                if key == targetKey {
                    outlineView.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
                    return
                }
            }
        }
    }

    func markActiveDocument(atPath path: String?) {
        let key = path.map { UIConstants.canonicalPath($0) }
        guard key != activeDocumentKey else { return }
        activeDocumentKey = key
        outlineView.enumerateAvailableRowViews { row, index in
            guard let row = row as? GlassTableRowView else { return }
            row.marksActiveDocument = isActiveDocument(outlineView.item(atRow: index))
        }
    }

    private func isActiveDocument(_ item: Any?) -> Bool {
        guard let activeDocumentKey, let node = item as? WorkspaceNode, !node.isDirectory else { return false }
        if UIConstants.fastStandardizedLogicalPath(node.path) == activeDocumentKey {
            return true
        }
        return UIConstants.canonicalPath(node.path) == activeDocumentKey
    }

    /// Expands parent folders and highlights the row corresponding to `filePath` in the workspace tree.
    public func revealFile(atPath filePath: String) {
        guard let root = rootNode else { return }
        let targetCanon = ICloudCoordinator.canonicalLogicalKey(for: URL(fileURLWithPath: filePath))
        guard !targetCanon.isEmpty else { return }

        func findChain(in current: WorkspaceNode, depth: Int) -> [WorkspaceNode]? {
            guard depth <= WorkspaceNode.maxRecursionDepth else { return nil }
            if !current.isLoaded && current.isDirectory {
                current.loadChildrenSynchronously()
                applyActiveDownloadStates(in: current)
            }
            for child in current.children {
                let childCanon = ICloudCoordinator.canonicalLogicalKey(for: URL(fileURLWithPath: child.path))
                if childCanon == targetCanon {
                    return [child]
                }
                if child.isDirectory && targetCanon.hasPrefix(childCanon + "/") {
                    if let subChain = findChain(in: child, depth: depth + 1) {
                        return [child] + subChain
                    }
                }
            }
            return nil
        }

        guard let chain = findChain(in: root, depth: 0), !chain.isEmpty else { return }
        outlineView.reloadData()

        suppressSelectionCallback = true
        defer { suppressSelectionCallback = false }

        for i in 0..<(chain.count - 1) {
            outlineView.expandItem(chain[i], expandChildren: false)
        }
        outlineView.layoutSubtreeIfNeeded()
        if let leaf = chain.last {
            let row = outlineView.row(forItem: leaf)
            if row >= 0 {
                outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                outlineView.scrollRowToVisible(row)
            }
        }
    }

    // MARK: - NSOutlineViewDataSource & Delegate

    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil {
            return rootNode?.children.count ?? 0
        }
        guard let node = item as? WorkspaceNode, node.isDirectory else { return 0 }
        if !node.isLoaded {
            node.loadChildrenSynchronously()
            applyActiveDownloadStates(in: node)
        }
        return node.children.count
    }

    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? WorkspaceNode else { return false }
        return node.isDirectory
    }

    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil {
            guard let children = rootNode?.children, index >= 0, index < children.count else {
                return NSObject()
            }
            return children[index]
        }
        guard let node = item as? WorkspaceNode else { return NSObject() }
        if !node.isLoaded && node.isDirectory {
            node.loadChildrenSynchronously()
            applyActiveDownloadStates(in: node)
        }
        guard index >= 0, index < node.children.count else { return NSObject() }
        return node.children[index]
    }

    public func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rowView: GlassTableRowView
        if let reused = outlineView.makeView(withIdentifier: Self.rowReuseID, owner: self) as? GlassTableRowView {
            rowView = reused
        } else {
            rowView = GlassTableRowView()
            rowView.identifier = Self.rowReuseID
        }
        rowView.marksActiveDocument = isActiveDocument(item)
        let idx = outlineView.row(forItem: item)
        rowView.isHovered = (idx >= 0 && idx == hoverCoordinator.currentRow)
        return rowView
    }

    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? WorkspaceNode else { return nil }

        let needsSpinner = node.iCloudStatus.isInFlight
        let needsBadge = !needsSpinner && node.iCloudStatus.isBadgeVisible
        let reuseID = needsSpinner ? Self.cellSpinnerID : (needsBadge ? Self.cellBadgeID : Self.cellLocalID)

        let cell: WorkspaceOutlineCellView
        if let reused = outlineView.makeView(withIdentifier: reuseID, owner: self) as? WorkspaceOutlineCellView {
            cell = reused
        } else {
            cell = WorkspaceOutlineCellView(hasSpinner: needsSpinner, hasBadge: needsBadge)
            cell.identifier = reuseID
        }

        let symbolName = node.isDirectory ? "folder" : "doc.richtext"
        cell.iconView.image = Self.cachedSymbol(symbolName)
        if node.isDirectory || node.iCloudStatus == .cloudOnly {
            cell.iconView.contentTintColor = .secondaryLabelColor
        } else if node.iCloudStatus == .failed || node.iCloudStatus == .unavailable {
            cell.iconView.contentTintColor = .systemRed
        } else {
            cell.iconView.contentTintColor = .labelColor
        }

        let displayName = node.isDirectory ? node.name : UIConstants.fastFileStem(node.name)
        cell.label.stringValue = displayName.isEmpty ? node.name : displayName
        cell.label.textColor = (node.iCloudStatus == .cloudOnly) ? .secondaryLabelColor : .labelColor
        cell.label.toolTip = node.name

        if needsSpinner, let spinner = cell.spinner {
            spinner.startAnimation(nil)
            spinner.toolTip = "Downloading “\(node.name)” from iCloud Drive…"
        } else if needsBadge, let statusIcon = cell.statusIcon {
            let (cloudSymbol, tint, tip): (String, NSColor, String) = {
                switch node.iCloudStatus {
                case .cloudOnly:
                    return ("icloud.and.arrow.down", NSColor.secondaryLabelColor, "Stored in iCloud Drive — Click to download and open")
                case .failed:
                    return ("exclamationmark.icloud.fill", .systemRed, "iCloud download failed — Click to retry")
                case .unavailable:
                    return ("xmark.icloud.fill", .secondaryLabelColor, "File unavailable")
                default:
                    return ("icloud", .secondaryLabelColor, "")
                }
            }()
            statusIcon.image = Self.cachedSymbol(cloudSymbol)
            statusIcon.contentTintColor = tint
            statusIcon.toolTip = tip
        }

        return cell
    }

    // MARK: - Click, Selection & iCloud Auto-Open Handling

    @objc private func workspaceClicked(_ sender: Any?) {
        let row = outlineView.clickedRow >= 0 ? outlineView.clickedRow : outlineView.selectedRow
        activateRow(row, toggleFolders: true)
    }

    @objc private func workspaceDoubleClicked(_ sender: Any?) {
        let row = outlineView.clickedRow >= 0 ? outlineView.clickedRow : outlineView.selectedRow
        activateRow(row, toggleFolders: true)
    }

    public func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !suppressSelectionCallback else { return }
        activateRow(outlineView.selectedRow, toggleFolders: false)
    }

    private func activateRow(_ row: Int, toggleFolders: Bool) {
        guard row >= 0, let node = outlineView.item(atRow: row) as? WorkspaceNode else { return }
        if node.isDirectory {
            if toggleFolders {
                if outlineView.isItemExpanded(node) {
                    outlineView.collapseItem(node)
                } else {
                    outlineView.expandItem(node)
                }
            }
            return
        }

        let url = URL(fileURLWithPath: node.path)
        if !node.iCloudStatus.isReadyToOpen {
            // Initiate or retry iCloud download with automatic opening upon completion
            let session = ICloudDownloadManager.shared.requestDownload(for: url, autoOpenWhenReady: true)
            node.iCloudStatus = session.status
            if session.status.isReadyToOpen {
                node.path = session.logicalURL.path
                outlineView.reloadItem(node)
                onSelectPDF?(session.logicalURL)
            } else {
                outlineView.reloadItem(node)
                onRequestICloudDownload?(url)
            }
            return
        }

        let targetURL = ICloudCoordinator.logicalURL(for: url)
        ICloudDownloadManager.shared.userDidNavigateToDocument(at: targetURL)
        onSelectPDF?(targetURL)
    }

    // MARK: - Context Menu

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outlineView.clickedRow >= 0 ? outlineView.clickedRow : outlineView.selectedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? WorkspaceNode else { return }

        if node.isDirectory {
            let openWorkspace = NSMenuItem(title: "Open Folder as Workspace", action: #selector(ctxOpenFolderAsWorkspace(_:)), keyEquivalent: "")
            openWorkspace.target = self
            openWorkspace.representedObject = node.path
            menu.addItem(openWorkspace)
            menu.addItem(.separator())
        } else {
            if node.iCloudStatus.isReadyToOpen {
                let openItem = NSMenuItem(title: "Open PDF", action: #selector(ctxOpenPDF(_:)), keyEquivalent: "")
                openItem.target = self
                openItem.tag = row
                menu.addItem(openItem)
            } else {
                let dlTitle = (node.iCloudStatus == .failed) ? "Retry iCloud Download" : "Download & Open from iCloud"
                let dlItem = NSMenuItem(title: dlTitle, action: #selector(ctxDownloadICloud(_:)), keyEquivalent: "")
                dlItem.target = self
                dlItem.tag = row
                menu.addItem(dlItem)
            }
            menu.addItem(.separator())
        }

        let revealItem = NSMenuItem(title: "Reveal in Finder", action: #selector(ctxRevealInFinder(_:)), keyEquivalent: "")
        revealItem.target = self
        revealItem.tag = row
        menu.addItem(revealItem)

        let copyItem = NSMenuItem(title: "Copy Path", action: #selector(ctxCopyPath(_:)), keyEquivalent: "")
        copyItem.target = self
        copyItem.tag = row
        menu.addItem(copyItem)
    }

    @objc private func ctxOpenPDF(_ sender: NSMenuItem) {
        activateRow(sender.tag, toggleFolders: false)
    }

    @objc private func ctxOpenFolderAsWorkspace(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        onOpenFolderAsWorkspace?(URL(fileURLWithPath: path, isDirectory: true))
    }

    @objc private func ctxDownloadICloud(_ sender: NSMenuItem) {
        activateRow(sender.tag, toggleFolders: false)
    }

    @objc private func ctxRevealInFinder(_ sender: NSMenuItem) {
        guard sender.tag >= 0, let node = outlineView.item(atRow: sender.tag) as? WorkspaceNode else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: node.path)])
    }

    @objc private func ctxCopyPath(_ sender: NSMenuItem) {
        guard sender.tag >= 0, let node = outlineView.item(atRow: sender.tag) as? WorkspaceNode else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(node.logicalPath, forType: .string)
    }

    // MARK: - Hover Tracking

    @objc private func scrollBoundsChanged(_ notification: Notification) {
        hoverCoordinator.clear(in: outlineView)
    }

    @objc private func workspaceViewportDidResize(_ notification: Notification) {
        // NSScrollView stretches its document view, but NSOutlineView may keep
        // the old column width. Refit the column, not the window or indentation.
        outlineView.sizeLastColumnToFit()
    }

    @objc public func mouseMoved(with event: NSEvent) {
        hoverCoordinator.handleMouseMoved(with: event, in: outlineView)
    }

    @objc public func mouseExited(with event: NSEvent) {
        hoverCoordinator.clear(in: outlineView)
    }
}

@MainActor
private final class WorkspaceOutlineCellView: NSView {
    let iconView = NSImageView()
    let label = NSTextField(labelWithString: "")
    let spinner: NSProgressIndicator?
    let statusIcon: NSImageView?

    init(hasSpinner: Bool, hasBadge: Bool) {
        if hasSpinner {
            let sp = NSProgressIndicator()
            sp.style = .spinning
            sp.controlSize = .small
            sp.isIndeterminate = true
            sp.translatesAutoresizingMaskIntoConstraints = false
            self.spinner = sp
            self.statusIcon = nil
        } else if hasBadge {
            let st = NSImageView()
            st.translatesAutoresizingMaskIntoConstraints = false
            self.spinner = nil
            self.statusIcon = st
        } else {
            self.spinner = nil
            self.statusIcon = nil
        }
        super.init(frame: NSRect(x: 0, y: 0, width: 210, height: 28))
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        iconView.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 13, weight: .regular)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.usesSingleLineMode = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(label)

        var trailingConstraint = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8.0)
        if let spinner {
            addSubview(spinner)
            trailingConstraint = label.trailingAnchor.constraint(equalTo: spinner.leadingAnchor, constant: -6.0)
            NSLayoutConstraint.activate([
                spinner.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8.0),
                spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
                spinner.widthAnchor.constraint(equalToConstant: 14.0),
                spinner.heightAnchor.constraint(equalToConstant: 14.0)
            ])
        } else if let statusIcon {
            addSubview(statusIcon)
            trailingConstraint = label.trailingAnchor.constraint(equalTo: statusIcon.leadingAnchor, constant: -6.0)
            NSLayoutConstraint.activate([
                statusIcon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8.0),
                statusIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
                statusIcon.widthAnchor.constraint(equalToConstant: 15.0),
                statusIcon.heightAnchor.constraint(equalToConstant: 15.0)
            ])
        }

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4.0),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 15.0),
            iconView.heightAnchor.constraint(equalToConstant: 15.0),

            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6.0),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailingConstraint
        ])
    }
}
