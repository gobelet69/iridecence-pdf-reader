import AppKit
import UniformTypeIdentifiers
import Foundation
@preconcurrency import Dispatch

/// Keep the decorative subviews inside the button's single hit target.
private final class WorkspaceHeaderButton: ReaderChromeButton {
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
}

/// Plain clicks open on mouse-up. A drag keeps the original group intact
/// and hands one native file URL per PDF to the window server.
final class WorkspaceOutlineView: NSOutlineView {
    private var rangeAnchor: String?
    private var press: (node: WorkspaceNode, event: NSEvent)?
    private var choosing = false
    var choosingFiles: Bool { numberOfSelectedRows > 1 || (choosing && numberOfSelectedRows == 1) }
    var selectionModeChanged: (() -> Void)?
    var openPDF: ((WorkspaceNode) -> Void)?
    var makeMenu: (([WorkspaceNode]) -> NSMenu)?
    var startDrag: (NSView, [NSDraggingItem], NSEvent, NSDraggingSource) -> Void = { view, items, event, source in
        let session = view.beginDraggingSession(with: items, event: event, source: source)
        session.draggingFormation = .stack
        session.animatesToStartingPositionsOnCancelOrFail = true
    }
    private let fileSource = FileSource()

    private final class FileSource: NSObject, NSDraggingSource {
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? .copy : []
        }
    }

    private func hitRow(_ event: NSEvent) -> Int {
        row(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        press = nil
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        let index = hitRow(event)
        guard index >= 0, let node = item(atRow: index) as? WorkspaceNode, !node.isDirectory else {
            choosing = !event.modifierFlags.intersection([.command, .shift]).isEmpty
            super.mouseDown(with: event)
            return
        }
        window?.makeFirstResponder(self)
        press = (node, event)
    }

    override func mouseUp(with event: NSEvent) {
        guard let press else { return }
        self.press = nil
        let index = hitRow(event)
        guard index >= 0, item(atRow: index) as? WorkspaceNode === press.node else { return }
        let flags = press.event.modifierFlags
        let previous = selectedRowIndexes
        let extending = choosingFiles
        choosing = !flags.intersection([.command, .shift]).isEmpty
        if flags.contains(.shift) {
            let anchor = selectedRowIndexes.first { (item(atRow: $0) as? WorkspaceNode)?.logicalPath == rangeAnchor }
            let start = anchor ?? (selectedRow >= 0 ? selectedRow : index)
            rangeAnchor = (item(atRow: start) as? WorkspaceNode)?.logicalPath
            selectRowIndexes(IndexSet(integersIn: min(start, index)...max(start, index)),
                             byExtendingSelection: extending && flags.contains(.command))
        } else if choosing && extending && isRowSelected(index) {
            deselectRow(index)
            if rangeAnchor == press.node.logicalPath { rangeAnchor = nil }
        } else {
            rangeAnchor = press.node.logicalPath
            selectRowIndexes(IndexSet(integer: index), byExtendingSelection: choosing && extending)
        }
        // A Command-click on the open PDF changes mode without changing rows.
        if previous == selectedRowIndexes { selectionModeChanged?() }
        if !choosing { openPDF?(press.node) }
        if numberOfSelectedRows == 0 { choosing = false }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let start = press.event.locationInWindow
        let point = event.locationInWindow
        guard hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
        self.press = nil
        let row = row(forItem: press.node)
        guard row >= 0 else { return }
        let nodes = targets(for: row)
        let files = nodes.map { ReaderFile($0.path, directory: $0.isDirectory) }
        guard FileActions.shared.validateTransfer(files) else { return }
        let origin = convert(start, from: nil)
        let frame = NSRect(x: origin.x - 16, y: origin.y - 16, width: 32, height: 32)
        let icon = NSWorkspace.shared.icon(for: .pdf)
        let items = files.map { file in
            let item = NSDraggingItem(pasteboardWriter: file.url as NSURL)
            item.setDraggingFrame(frame, contents: icon)
            return item
        }
        startDrag(self, items, press.event, fileSource)
    }

    private func targets(for row: Int) -> [WorkspaceNode] {
        guard row >= 0, let node = item(atRow: row) as? WorkspaceNode else { return [] }
        if choosingFiles && isRowSelected(row) {
            return selectedRowIndexes.compactMap { item(atRow: $0) as? WorkspaceNode }
        }
        return [node]
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let nodes = targets(for: event.type == .keyDown ? selectedRow : hitRow(event))
        return nodes.isEmpty ? nil : makeMenu?(nodes)
    }

    override func rightMouseDown(with event: NSEvent) {
        press = nil
        // Avoid NSTableView's additional contextual highlight around each row.
        menu(for: event)?.popUp(positioning: nil, at: convert(event.locationInWindow, from: nil), in: self)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 && choosingFiles {
            choosing = false
            deselectAll(nil)
            return
        }
        if [125, 126].contains(event.keyCode) {
            choosing = event.modifierFlags.contains(.shift)
        }
        super.keyDown(with: event)
    }

    func resetChoice() {
        choosing = false
        rangeAnchor = nil
        press = nil
    }
}

@MainActor
public final class WorkspaceOutlineController: NSObject, @MainActor NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    let workspaceList: WorkspaceOutlineView
    public var outlineView: NSOutlineView { workspaceList }
    public let scrollView: NSScrollView
    public let containerView: NSVisualEffectView
    public let headerLabel: NSTextField
    public var onChooseWorkspace: (() -> Void)?
    var onToggleWorkspaceFavorite: ((String) -> Void)?
    public let emptyStateView: EmptyStateView

    public private(set) var rootNode: WorkspaceNode?
    public var onRequestICloudDownload: ((URL) -> Void)?
    public var onSelectPDF: ((URL) -> Void)?
    public var onOpenFolderAsWorkspace: ((URL) -> Void)?

    private let workspaceHeader = WorkspaceHeaderButton()
    private let selectionCount = NSTextField(labelWithString: "")
    private var activeDocumentKey: String?
    private let hoverCoordinator = HoverCoordinator()
    private var suppressSelectionCallback = false
    private var directoryWatchSource: DispatchSourceFileSystemObject?
    private var debounceReloadWorkItem: DispatchWorkItem?
    private static let rowReuseID = NSUserInterfaceItemIdentifier("WorkspaceRowView")
    private static let cellLocalID = NSUserInterfaceItemIdentifier("WorkspaceCellLocal")
    private static let cellBadgeID = NSUserInterfaceItemIdentifier("WorkspaceCellBadge")
    private static let cellSpinnerID = NSUserInterfaceItemIdentifier("WorkspaceCellSpinner")

    public override init() {
        self.workspaceList = WorkspaceOutlineView(frame: NSRect(x: 0, y: 0, width: 230, height: 680))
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
        outlineView.allowsMultipleSelection = true
        outlineView.allowsEmptySelection = true
        outlineView.setAccessibilityLabel("Workspace files")
        workspaceList.selectionModeChanged = { [weak self] in self?.refreshSelection() }
        workspaceList.openPDF = { [weak self] node in self?.activate(node, toggleFolders: false) }
        workspaceList.makeMenu = { [weak self] nodes in
            let menu = NSMenu(title: "WorkspaceContext")
            self?.populate(menu, nodes: nodes)
            return menu
        }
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

        selectionCount.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        selectionCount.textColor = .labelColor
        selectionCount.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [workspaceIcon, headerLabel, chooser, selectionCount] {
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
            chooser.trailingAnchor.constraint(lessThanOrEqualTo: selectionCount.leadingAnchor, constant: -4),
            selectionCount.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            selectionCount.centerYAnchor.constraint(equalTo: header.centerYAnchor),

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
        workspaceList.resetChoice()
        outlineView.deselectAll(nil)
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
        let paths = Set(selectedNodes.map(\.logicalPath))
        suppressSelectionCallback = true
        defer { suppressSelectionCallback = false }

        root.loadChildrenSynchronously()
        applyActiveDownloadStates(in: root)
        outlineView.reloadData()

        let isEmpty = root.children.isEmpty
        scrollView.isHidden = isEmpty
        emptyStateView.isHidden = !isEmpty

        restoreExpandedDirectories(expandedPaths, in: root)
        let rows = IndexSet((0..<outlineView.numberOfRows).filter { row in
            guard let node = outlineView.item(atRow: row) as? WorkspaceNode else { return false }
            return paths.contains(node.logicalPath)
        })
        outlineView.selectRowIndexes(rows, byExtendingSelection: false)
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
        // An automatic reveal must not consume a batch or reset the Shift anchor.
        guard !workspaceList.choosingFiles, let root = rootNode else { return }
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
        suppressSelectionCallback = true
        defer { suppressSelectionCallback = false }

        for i in 0..<(chain.count - 1) {
            outlineView.expandItem(chain[i], expandChildren: false)
        }
        outlineView.layoutSubtreeIfNeeded()
        if let leaf = chain.last {
            let row = outlineView.row(forItem: leaf)
            if row >= 0 {
                if !outlineView.isRowSelected(row) {
                    outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                }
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
        rowView.usesWorkspaceSelection = true
        rowView.showsFileChoice = workspaceList.choosingFiles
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
        cell.iconView.image = ReaderAppearance.cachedTemplateSymbol(symbolName)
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
            statusIcon.image = ReaderAppearance.cachedTemplateSymbol(cloudSymbol)
            statusIcon.contentTintColor = tint
            statusIcon.toolTip = tip
        }

        return cell
    }

    // MARK: - Click, Selection & iCloud Auto-Open Handling

    private var selectedNodes: [WorkspaceNode] {
        outlineView.selectedRowIndexes.compactMap { outlineView.item(atRow: $0) as? WorkspaceNode }
    }

    @objc private func workspaceClicked(_ sender: Any?) {
        guard outlineView.numberOfSelectedRows == 1,
              NSApp.currentEvent?.modifierFlags.intersection([.command, .shift, .control]).isEmpty != false,
              NSApp.currentEvent?.type != .rightMouseDown else { return }
        let row = outlineView.clickedRow >= 0 ? outlineView.clickedRow : outlineView.selectedRow
        guard let node = outlineView.item(atRow: row) as? WorkspaceNode else { return }
        activate(node, toggleFolders: true)
    }

    @objc private func workspaceDoubleClicked(_ sender: Any?) {
        workspaceClicked(sender)
    }

    private func refreshSelection() {
        let picking = workspaceList.choosingFiles
        let count = outlineView.numberOfSelectedRows
        selectionCount.stringValue = count > 1 ? "\(count) selected" : ""
        workspaceHeader.setAccessibilityValue(count > 1 ? "\(headerLabel.stringValue), \(count) selected" : headerLabel.stringValue)
        outlineView.enumerateAvailableRowViews { row, index in
            guard index >= 0 else { return }
            (row as? GlassTableRowView)?.showsFileChoice = picking
            row.needsDisplay = true
        }
    }

    public func outlineViewSelectionDidChange(_ notification: Notification) {
        refreshSelection()
        // Mouse selection happens before AppKit knows whether this is a drag.
        guard !suppressSelectionCallback, NSApp.currentEvent?.type == .keyDown,
              NSApp.currentEvent?.modifierFlags.intersection([.command, .shift, .control]).isEmpty == true,
              outlineView.numberOfSelectedRows == 1, let node = selectedNodes.first else { return }
        activate(node, toggleFolders: false)
    }

    private func activate(_ node: WorkspaceNode, toggleFolders: Bool) {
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
                // The manager already dispatched onAutoOpenReady.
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
        populate(menu, nodes: selectedNodes)
    }

    private func populate(_ menu: NSMenu, nodes: [WorkspaceNode]) {
        menu.removeAllItems()
        guard let node = nodes.first else { return }
        let files = nodes.map { ReaderFile($0.path, directory: $0.isDirectory) }
        func add(_ title: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = nodes
        }
        if nodes.count == 1 {
            add(node.isDirectory ? "Open Folder as Workspace" :
                node.iCloudStatus.isReadyToOpen ? "Open PDF" : "Download & Open from iCloud", #selector(openItem(_:)))
        }
        if nodes.contains(where: { !$0.isDirectory && !$0.iCloudStatus.isReadyToOpen && !$0.iCloudStatus.isInFlight }) {
            add("Download from iCloud", #selector(download(_:)))
        }
        if nodes.contains(where: { $0.iCloudStatus.isInFlight }) {
            add("Stop Waiting for Download", #selector(stopWaiting(_:)))
        }
        add("Reveal in Finder", #selector(reveal(_:)))
        menu.addItem(.separator())
        FileActions.shared.append(to: menu, files: files)
    }

    @objc private func openItem(_ sender: NSMenuItem) {
        guard let node = (sender.representedObject as? [WorkspaceNode])?.first else { return }
        if node.isDirectory { onOpenFolderAsWorkspace?(URL(fileURLWithPath: node.path)) }
        else { activate(node, toggleFolders: false) }
    }

    @objc private func download(_ sender: NSMenuItem) {
        guard let nodes = sender.representedObject as? [WorkspaceNode] else { return }
        for node in nodes where !node.isDirectory && !node.iCloudStatus.isReadyToOpen {
            ICloudDownloadManager.shared.requestDownload(for: URL(fileURLWithPath: node.path), autoOpenWhenReady: false)
        }
    }

    @objc private func stopWaiting(_ sender: NSMenuItem) {
        guard let nodes = sender.representedObject as? [WorkspaceNode] else { return }
        for node in nodes where node.iCloudStatus.isInFlight {
            ICloudDownloadManager.shared.cancelDownloadMonitoring(for: URL(fileURLWithPath: node.path))
        }
        reloadCurrentWorkspace()
    }

    @objc private func reveal(_ sender: NSMenuItem) {
        guard let nodes = sender.representedObject as? [WorkspaceNode] else { return }
        NSWorkspace.shared.activateFileViewerSelecting(nodes.map { URL(fileURLWithPath: $0.path) })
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
