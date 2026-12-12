import AppKit
import Foundation

public enum HomeSidebarItem: Int, CaseIterable {
    case headerLibrary = 0
    case home = 1
    case continueReading = 2
    case recent = 3
    case favorites = 4
    case headerLocations = 5
    case localFiles = 6
    case iCloudDrive = 7
    case workspaces = 8

    public var isHeader: Bool {
        self == .headerLibrary || self == .headerLocations
    }

    public var title: String {
        switch self {
        case .headerLibrary: return "LIBRARY"
        case .home: return "Home"
        case .continueReading: return "Continue Reading"
        case .recent: return "Recent"
        case .favorites: return "Favorites"
        case .headerLocations: return "LOCATIONS"
        case .localFiles: return "Local Files"
        case .iCloudDrive: return "iCloud Drive"
        case .workspaces: return "Workspaces"
        }
    }

    public var symbolName: String {
        switch self {
        case .home: return "house"
        case .continueReading: return "book"
        case .recent: return "clock"
        case .favorites: return "star"
        case .localFiles: return "folder"
        case .iCloudDrive: return "icloud"
        case .workspaces: return "square.grid.2x2"
        default: return ""
        }
    }

    public var iconColor: NSColor { .secondaryLabelColor }

}

public struct HomeDocumentEntry: Sendable, Equatable {
    public let path: String
    public let title: String
    public let subtitle: String
    public let isWorkspaceFolder: Bool
    public let isFavorite: Bool
    public let progressBadge: String
    public let iCloudStatus: ICloudStatus
    public let lastReadTime: Double
}

/// Plain document symbol used in Home Screen rows.
@MainActor
private final class HomeRowIconBadgeView: NSView {
    let imageView = NSImageView()
    var tintColor: NSColor = NSColor.secondaryLabelColor {
        didSet { needsDisplay = true; imageView.contentTintColor = tintColor }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 17.0),
            imageView.heightAnchor.constraint(equalToConstant: 17.0)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }


}

/// Manages the Home / Welcome Screen experience:
/// Native source list and document list with a compact heading,
/// search filter, `Open Folder…` and `Open PDF…` buttons, and rich document/workspace rows.
@MainActor
public final class HomeScreenController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    public let splitViewController: NSSplitViewController
    public let sidebarOutlineView: NSOutlineView
    public let documentTableView: NSTableView
    public let documentScrollView: NSScrollView
    public let sectionTitleLabel: NSTextField
    public let filterField: NSSearchField
    public let emptyStateView: EmptyStateView

    public private(set) var activeCategory: HomeSidebarItem = .home
    public private(set) var displayedEntries: [HomeDocumentEntry] = []

    public var onOpenPDF: (() -> Void)?
    public var onOpenFolder: (() -> Void)?
    public var onSelectFileURL: ((URL) -> Void)?
    public var onSelectWorkspaceURL: ((URL) -> Void)?

    private let sidebarHover = HoverCoordinator()
    private let tableHover = HoverCoordinator()
    private var filterText: String = ""

    public override init() {
        self.splitViewController = NSSplitViewController()
        self.sidebarOutlineView = NSOutlineView(frame: NSRect(x: 0, y: 0, width: 240, height: 560))
        self.documentTableView = NSTableView(frame: NSRect(x: 0, y: 0, width: 660, height: 480))
        self.documentScrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 660, height: 480))
        self.sectionTitleLabel = NSTextField(labelWithString: "")
        self.filterField = NSSearchField()
        self.emptyStateView = EmptyStateView(
            symbolName: "doc.richtext",
            title: "Welcome to Iridescence PDF Reader",
            subtitle: "Click “Open PDF…” or “Open Folder…” above, or drag a PDF or workspace folder into this window"
        )
        super.init()
        setupLayout()
        refreshContent()
    }

    public var viewController: NSViewController {
        splitViewController
    }

    func toggleSidebar() {
        guard let sidebar = splitViewController.splitViewItems.first else { return }
        sidebar.isCollapsed.toggle()
    }

    private func setupLayout() {
        // 1. Native source list
        let sidebarCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("HomeSidebarCol"))
        sidebarCol.width = 240
        sidebarCol.resizingMask = .autoresizingMask
        sidebarOutlineView.addTableColumn(sidebarCol)
        sidebarOutlineView.outlineTableColumn = sidebarCol
        sidebarOutlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        sidebarOutlineView.headerView = nil
        sidebarOutlineView.backgroundColor = .clear
        sidebarOutlineView.rowHeight = UIConstants.rowHeightSidebar
        sidebarOutlineView.style = .sourceList
        sidebarOutlineView.indentationPerLevel = 0.0
        sidebarOutlineView.delegate = self
        sidebarOutlineView.dataSource = self
        sidebarOutlineView.target = self
        sidebarOutlineView.action = #selector(sidebarClicked(_:))

        let sidebarScroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 560))
        sidebarScroll.hasVerticalScroller = false
        sidebarScroll.documentView = sidebarOutlineView
        sidebarScroll.drawsBackground = false
        sidebarScroll.translatesAutoresizingMaskIntoConstraints = false

        let sidebarEffect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
        sidebarEffect.material = .sidebar
        sidebarEffect.blendingMode = .behindWindow
        sidebarEffect.state = .followsWindowActiveState

        ReaderAppearance.applyPanelBackground(to: sidebarEffect, color: ReaderAppearance.panel.withAlphaComponent(0.82))
        sidebarEffect.addSubview(sidebarScroll)

        NSLayoutConstraint.activate([

            sidebarScroll.topAnchor.constraint(equalTo: sidebarEffect.safeAreaLayoutGuide.topAnchor, constant: 8),
            sidebarScroll.leadingAnchor.constraint(equalTo: sidebarEffect.leadingAnchor),
            sidebarScroll.trailingAnchor.constraint(equalTo: sidebarEffect.trailingAnchor),
            sidebarScroll.bottomAnchor.constraint(equalTo: sidebarEffect.bottomAnchor)
        ])

        let sidebarVC = NSViewController()
        sidebarVC.view = sidebarEffect
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.canCollapse = true
        sidebarItem.canCollapseFromWindowResize = true
        sidebarItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        sidebarItem.minimumThickness = UIConstants.homeSidebarWidthMin
        sidebarItem.maximumThickness = UIConstants.homeSidebarWidthMax

        // 2. Document list and compact heading
        let rightEffect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 690, height: 600))
        rightEffect.material = .underWindowBackground
        rightEffect.blendingMode = .behindWindow
        rightEffect.state = .followsWindowActiveState
        ReaderAppearance.applyPanelBackground(to: rightEffect, color: ReaderAppearance.canvas)

        let listHeader = NSView()
        listHeader.translatesAutoresizingMaskIntoConstraints = false
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        sectionTitleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        sectionTitleLabel.textColor = .labelColor
        sectionTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        sectionTitleLabel.lineBreakMode = .byTruncatingTail
        sectionTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        filterField.placeholderString = "Filter documents…"
        filterField.controlSize = .regular
        filterField.font = .systemFont(ofSize: 12.0)
        filterField.delegate = self
        filterField.setAccessibilityLabel("Filter documents")

        let openFolderBtn = NSButton(title: "Open Folder…", target: self, action: #selector(openFolderClicked(_:)))
        openFolderBtn.bezelStyle = .rounded
        openFolderBtn.controlSize = .regular
        openFolderBtn.setAccessibilityIdentifier("home.openFolder")
        openFolderBtn.imagePosition = .imageLeading
        if let fImg = NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: "Open Workspace Folder") {
            openFolderBtn.image = fImg
            openFolderBtn.contentTintColor = NSColor.secondaryLabelColor
        }
        openFolderBtn.translatesAutoresizingMaskIntoConstraints = false

        let openPDFBtn = NSButton(title: "Open PDF…", target: self, action: #selector(openPDFClicked(_:)))
        openPDFBtn.bezelStyle = .rounded
        openPDFBtn.controlSize = .regular
        openPDFBtn.bezelColor = ReaderAppearance.neutralControlFill
        openPDFBtn.setAccessibilityIdentifier("home.openPDF")
        openPDFBtn.keyEquivalent = "\r"
        openPDFBtn.imagePosition = .imageLeading
        if let pImg = NSImage(systemSymbolName: "doc.badge.plus", accessibilityDescription: "Open PDF Document") {
            openPDFBtn.image = pImg
        }
        openPDFBtn.translatesAutoresizingMaskIntoConstraints = false

        let docCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("HomeDocCol"))
        docCol.width = 640.0
        docCol.resizingMask = .autoresizingMask
        documentTableView.addTableColumn(docCol)
        documentTableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        documentTableView.headerView = nil
        documentTableView.backgroundColor = .clear
        documentTableView.rowHeight = 52
        documentTableView.style = .plain
        documentTableView.intercellSpacing = .zero
        documentTableView.delegate = self
        documentTableView.dataSource = self
        documentTableView.target = self
        documentTableView.action = #selector(documentRowClicked(_:))
        documentTableView.doubleAction = #selector(documentRowDoubleClicked(_:))

        let menu = NSMenu(title: "HomeContext")
        menu.delegate = self
        documentTableView.menu = menu

        let trackingArea = NSTrackingArea(
            rect: documentTableView.bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        documentTableView.addTrackingArea(trackingArea)

        documentScrollView.hasVerticalScroller = true
        documentScrollView.documentView = documentTableView
        documentScrollView.drawsBackground = false
        documentScrollView.translatesAutoresizingMaskIntoConstraints = false
        documentScrollView.contentView.postsBoundsChangedNotifications = true

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollBoundsChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: documentScrollView.contentView
        )

        for view in [sectionTitleLabel, openPDFBtn, openFolderBtn] {
            listHeader.addSubview(view)
        }
        for view in [listHeader, separator, documentScrollView, emptyStateView] {
            rightEffect.addSubview(view)
        }

        NSLayoutConstraint.activate([
            listHeader.topAnchor.constraint(equalTo: rightEffect.safeAreaLayoutGuide.topAnchor, constant: 12),
            listHeader.leadingAnchor.constraint(equalTo: rightEffect.leadingAnchor, constant: 32),
            listHeader.trailingAnchor.constraint(equalTo: rightEffect.trailingAnchor, constant: -32),
            listHeader.heightAnchor.constraint(equalToConstant: 32),

            sectionTitleLabel.centerYAnchor.constraint(equalTo: listHeader.centerYAnchor),
            sectionTitleLabel.leadingAnchor.constraint(equalTo: listHeader.leadingAnchor),
            sectionTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: openPDFBtn.leadingAnchor, constant: -16),

            openFolderBtn.centerYAnchor.constraint(equalTo: listHeader.centerYAnchor),
            openFolderBtn.trailingAnchor.constraint(equalTo: listHeader.trailingAnchor),
            openPDFBtn.centerYAnchor.constraint(equalTo: openFolderBtn.centerYAnchor),
            openPDFBtn.trailingAnchor.constraint(equalTo: openFolderBtn.leadingAnchor, constant: -8),

            separator.topAnchor.constraint(equalTo: listHeader.bottomAnchor, constant: 8),
            separator.leadingAnchor.constraint(equalTo: listHeader.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: listHeader.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),

            documentScrollView.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 8),
            documentScrollView.leadingAnchor.constraint(equalTo: listHeader.leadingAnchor),
            documentScrollView.trailingAnchor.constraint(equalTo: listHeader.trailingAnchor),
            documentScrollView.bottomAnchor.constraint(equalTo: rightEffect.bottomAnchor, constant: -12),

            emptyStateView.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 8),
            emptyStateView.leadingAnchor.constraint(equalTo: listHeader.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: listHeader.trailingAnchor),
            emptyStateView.bottomAnchor.constraint(equalTo: rightEffect.bottomAnchor, constant: -24)
        ])

        let rightVC = NSViewController()
        rightVC.view = rightEffect
        let rightItem = NSSplitViewItem(viewController: rightVC)
        rightItem.minimumThickness = 500.0

        splitViewController.addSplitViewItem(sidebarItem)
        splitViewController.addSplitViewItem(rightItem)

        sidebarOutlineView.reloadData()
        sidebarOutlineView.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    }

    // MARK: - Data Loading & Filtering

    public func refreshContent() {
        tableHover.clear(in: documentTableView)
        sectionTitleLabel.stringValue = activeCategory == .home ? "Recent Activity" : activeCategory.title

        // Keep active sidebar category selected visually
        if let activeRow = HomeSidebarItem.allCases.firstIndex(of: activeCategory) {
            if sidebarOutlineView.selectedRow != activeRow {
                sidebarOutlineView.selectRowIndexes(IndexSet(integer: activeRow), byExtendingSelection: false)
            }
        }

        let defaults = UserDefaults.standard
        let recentFiles = defaults.stringArray(forKey: SettingsKeys.recentFiles)
            ?? defaults.stringArray(forKey: SettingsKeys.recentItems)
            ?? []
        let recentWorkspaces = defaults.stringArray(forKey: SettingsKeys.recentWorkspaces) ?? []
        let favoriteList = defaults.stringArray(forKey: SettingsKeys.favoriteFiles) ?? []
        let favoriteSet = Set(favoriteList.map(UIConstants.canonicalPath))

        var entries: [HomeDocumentEntry] = []

        func makeFileEntry(_ rawPath: String) -> HomeDocumentEntry {
            let rawURL = URL(fileURLWithPath: rawPath)
            let logicalURL = ICloudCoordinator.logicalURL(for: rawURL)
            let title = logicalURL.deletingPathExtension().lastPathComponent
            let normPath = UIConstants.canonicalPath(logicalURL.path)
            let isFav = favoriteSet.contains(normPath)
            let cloudStatus = ICloudDownloadManager.shared.effectiveStatus(for: rawURL)

            var sizeDesc = ""
            if let attrs = try? FileManager.default.attributesOfItem(atPath: logicalURL.path),
               let bytes = attrs[.size] as? UInt64 {
                sizeDesc = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            }

            let folderSubtitle = CommandPaletteController.formatPathSubtitle(logicalURL.path)
            let subtitle = sizeDesc.isEmpty ? folderSubtitle : "\(folderSubtitle) · \(sizeDesc)"

            var progressBadge = ""
            var lastRead: Double = 0
            let posKey = "PDFPos_\(normPath)"
            if let dict = defaults.dictionary(forKey: posKey) {
                let pageIdx = (dict["PageIndex"] as? Int) ?? 0
                let totalPages = (dict["TotalPages"] as? Int) ?? 0
                lastRead = (dict["LastReadTime"] as? Double) ?? 0
                if totalPages > 0 {
                    let pct = Int(((Double(pageIdx + 1) / Double(totalPages)) * 100.0).rounded())
                    progressBadge = "p.\(pageIdx + 1)/\(totalPages) · \(min(100, max(1, pct)))%"
                } else if pageIdx > 0 {
                    progressBadge = "Page \(pageIdx + 1)"
                }
            }
            if !cloudStatus.isReadyToOpen {
                progressBadge = cloudStatus.badgeText
            } else if progressBadge.isEmpty {
                progressBadge = "PDF"
            }

            return HomeDocumentEntry(
                path: rawPath,
                title: title.isEmpty ? rawPath : title,
                subtitle: subtitle,
                isWorkspaceFolder: false,
                isFavorite: isFav,
                progressBadge: progressBadge,
                iCloudStatus: cloudStatus,
                lastReadTime: lastRead
            )
        }

        func makeWorkspaceEntry(_ rawPath: String) -> HomeDocumentEntry {
            let url = URL(fileURLWithPath: rawPath)
            let title = url.lastPathComponent
            return HomeDocumentEntry(
                path: rawPath,
                title: title.isEmpty ? rawPath : title,
                subtitle: CommandPaletteController.formatPathSubtitle(rawPath),
                isWorkspaceFolder: true,
                isFavorite: false,
                progressBadge: "Workspace",
                iCloudStatus: .local,
                lastReadTime: 0
            )
        }

        switch activeCategory {
        case .home:
            for ws in recentWorkspaces.prefix(4) {
                entries.append(makeWorkspaceEntry(ws))
            }
            for f in recentFiles {
                entries.append(makeFileEntry(f))
            }

        case .continueReading:
            let allEntries = recentFiles.map(makeFileEntry).filter { $0.lastReadTime > 0 }
            entries = allEntries.sorted { $0.lastReadTime > $1.lastReadTime }
            if entries.isEmpty {
                entries = recentFiles.prefix(8).map(makeFileEntry)
            }

        case .recent:
            entries = recentFiles.map(makeFileEntry)

        case .favorites:
            entries = favoriteList.map(makeFileEntry)

        case .localFiles:
            entries = recentFiles.filter { !$0.contains("Mobile Documents") && !$0.contains("iCloud") }.map(makeFileEntry)

        case .iCloudDrive:
            entries = recentFiles.filter { $0.contains("Mobile Documents") || $0.contains("iCloud") || $0.hasSuffix(".icloud") }.map(makeFileEntry)

        case .workspaces:
            entries = recentWorkspaces.map(makeWorkspaceEntry)

        default:
            break
        }

        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            entries = entries.filter {
                $0.title.localizedCaseInsensitiveContains(query) || $0.subtitle.localizedCaseInsensitiveContains(query)
            }
        }

        displayedEntries = entries
        documentTableView.reloadData()

        let isEmpty = displayedEntries.isEmpty
        documentScrollView.isHidden = isEmpty
        emptyStateView.isHidden = !isEmpty
        if isEmpty {
            switch activeCategory {
            case .favorites:
                emptyStateView.updateContent(
                    symbolName: "star.circle",
                    title: "No favorite documents yet",
                    subtitle: "Click the star icon next to any recent PDF to pin it to Favorites"
                )
            case .iCloudDrive:
                emptyStateView.updateContent(
                    symbolName: "icloud.and.arrow.down",
                    title: "No iCloud Drive PDFs in recent list",
                    subtitle: "Open a PDF or workspace stored in iCloud Drive to see it here"
                )
            case .workspaces:
                emptyStateView.updateContent(
                    symbolName: "square.grid.2x2",
                    title: "No workspaces opened yet",
                    subtitle: "Click “Open Folder…” above to mount a project directory"
                )
            default:
                emptyStateView.updateContent(
                    symbolName: "doc.richtext",
                    title: query.isEmpty ? "Ready to Read" : "No matching documents",
                    subtitle: query.isEmpty
                        ? "Click “Open PDF…” or “Open Folder…” above, or drag a PDF or folder into this window"
                        : "Try clearing the filter text above"
                )
            }
        }
    }

    // MARK: - Sidebar NSOutlineViewDataSource & Delegate

    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        item == nil ? HomeSidebarItem.allCases.count : 0
    }

    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        false
    }

    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        let all = HomeSidebarItem.allCases
        guard index >= 0, index < all.count else { return NSNumber(value: 1) }
        return NSNumber(value: all[index].rawValue)
    }

    public func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let num = item as? NSNumber, let cat = HomeSidebarItem(rawValue: num.intValue) else { return false }
        return !cat.isHeader
    }

    public func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let num = item as? NSNumber, let cat = HomeSidebarItem(rawValue: num.intValue) else {
            return UIConstants.rowHeightSidebar
        }
        return cat.isHeader ? 26.0 : UIConstants.rowHeightSidebar
    }

    public func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let row = GlassTableRowView()
        row.usesNeutralSelection = true
        return row
    }

    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let num = item as? NSNumber, let cat = HomeSidebarItem(rawValue: num.intValue) else { return nil }

        if cat.isHeader {
            let headerCell = NSView(frame: NSRect(x: 0, y: 0, width: 190, height: 26))
            let label = NSTextField(labelWithString: cat.title)
            label.font = .systemFont(ofSize: 10.0, weight: .bold)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            headerCell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: headerCell.leadingAnchor, constant: 10.0),
                label.bottomAnchor.constraint(equalTo: headerCell.bottomAnchor, constant: -3.0)
            ])
            return headerCell
        }

        let cell = NSView(frame: NSRect(x: 0, y: 0, width: 190, height: 32))
        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        if let img = NSImage(systemSymbolName: cat.symbolName, accessibilityDescription: cat.title) {
            img.isTemplate = true
            iconView.image = img
            iconView.contentTintColor = cat.iconColor
        }

        let isSelected = (cat == activeCategory)
        let titleField = NSTextField(labelWithString: cat.title)
        titleField.font = .systemFont(ofSize: 13.0, weight: isSelected ? .semibold : .medium)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingTail
        titleField.toolTip = cat.title
        titleField.translatesAutoresizingMaskIntoConstraints = false

        cell.addSubview(iconView)
        cell.addSubview(titleField)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10.0),
            iconView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16.0),
            iconView.heightAnchor.constraint(equalToConstant: 16.0),

            titleField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8.0),
            titleField.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -8.0)
        ])

        return cell
    }

    @objc private func sidebarClicked(_ sender: Any?) {
        let row = sidebarOutlineView.clickedRow >= 0 ? sidebarOutlineView.clickedRow : sidebarOutlineView.selectedRow
        guard row >= 0,
              let num = sidebarOutlineView.item(atRow: row) as? NSNumber,
              let cat = HomeSidebarItem(rawValue: num.intValue),
              !cat.isHeader else { return }
        activeCategory = cat
        sidebarOutlineView.reloadData()
        sidebarOutlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        refreshContent()
    }

    public func outlineViewSelectionDidChange(_ notification: Notification) {
        let row = sidebarOutlineView.selectedRow
        guard row >= 0,
              let num = sidebarOutlineView.item(atRow: row) as? NSNumber,
              let cat = HomeSidebarItem(rawValue: num.intValue),
              !cat.isHeader else { return }
        if activeCategory != cat {
            activeCategory = cat
            sidebarOutlineView.reloadData()
            sidebarOutlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            refreshContent()
        }
    }

    // MARK: - Document Table NSTableViewDataSource & Delegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        displayedEntries.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = GlassTableRowView()
        if row == tableHover.currentRow {
            rowView.isHovered = true
        }
        return rowView
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < displayedEntries.count else { return nil }
        let entry = displayedEntries[row]

        let cell = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 52))

        let iconBadge = HomeRowIconBadgeView(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        let sym: String
        let tint: NSColor
        if entry.isWorkspaceFolder {
            sym = "folder"
            tint = NSColor.secondaryLabelColor
        } else if !entry.iCloudStatus.isReadyToOpen {
            sym = "icloud.and.arrow.down"
            tint = NSColor.secondaryLabelColor
        } else {
            sym = "doc.richtext"
            tint = NSColor.secondaryLabelColor
        }
        iconBadge.tintColor = tint
        if let img = NSImage(systemSymbolName: sym, accessibilityDescription: nil) {
            img.isTemplate = true
            iconBadge.imageView.image = img
        }

        let titleField = NSTextField(labelWithString: entry.title)
        titleField.font = .systemFont(ofSize: 13, weight: .semibold)
        titleField.textColor = .labelColor
        titleField.toolTip = entry.title
        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 1
        titleField.usesSingleLineMode = true
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleField.translatesAutoresizingMaskIntoConstraints = false

        let subtitleField = NSTextField(labelWithString: entry.subtitle)
        subtitleField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        subtitleField.textColor = .secondaryLabelColor
        subtitleField.toolTip = entry.subtitle
        subtitleField.lineBreakMode = .byTruncatingMiddle
        subtitleField.maximumNumberOfLines = 1
        subtitleField.usesSingleLineMode = true
        subtitleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleField.translatesAutoresizingMaskIntoConstraints = false

        let badgeStyle: MetadataBadge.Style = entry.iCloudStatus == .failed ? .error : .neutral
        let pillBadge = MetadataBadge(text: entry.progressBadge, style: badgeStyle)

        let favBtn = NSButton(title: "", target: self, action: #selector(toggleFavoriteClicked(_:)))
        favBtn.tag = row
        favBtn.isBordered = false
        favBtn.toolTip = entry.isWorkspaceFolder ? "Open Workspace" : (entry.isFavorite ? "Remove from Favorites" : "Add to Favorites")
        favBtn.translatesAutoresizingMaskIntoConstraints = false
        if entry.isWorkspaceFolder {
            favBtn.isHidden = false
            if let chevImg = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Open Workspace") {
                favBtn.image = chevImg
                favBtn.contentTintColor = .tertiaryLabelColor
            }
        } else {
            favBtn.isHidden = false
            let starName = entry.isFavorite ? "star.fill" : "star"
            if let starImg = NSImage(systemSymbolName: starName, accessibilityDescription: "Toggle Favorite") {
                favBtn.image = starImg
                favBtn.contentTintColor = entry.isFavorite ? .labelColor : .secondaryLabelColor
            }
        }

        let rowSeparator = NSBox()
        rowSeparator.boxType = .custom
        rowSeparator.borderWidth = 0
        rowSeparator.fillColor = ReaderAppearance.hairline
        rowSeparator.translatesAutoresizingMaskIntoConstraints = false
        for view in [rowSeparator, iconBadge, titleField, subtitleField, pillBadge, favBtn] {
            cell.addSubview(view)
        }

        NSLayoutConstraint.activate([
            rowSeparator.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            rowSeparator.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            rowSeparator.bottomAnchor.constraint(equalTo: cell.bottomAnchor),
            rowSeparator.heightAnchor.constraint(equalToConstant: 1),
            iconBadge.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 12.0),
            iconBadge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            iconBadge.widthAnchor.constraint(equalToConstant: 32.0),
            iconBadge.heightAnchor.constraint(equalToConstant: 32.0),

            titleField.leadingAnchor.constraint(equalTo: iconBadge.trailingAnchor, constant: 12.0),
            titleField.topAnchor.constraint(equalTo: cell.topAnchor, constant: 8),
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: pillBadge.leadingAnchor, constant: -12.0),

            subtitleField.leadingAnchor.constraint(equalTo: titleField.leadingAnchor),
            subtitleField.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 1.0),
            subtitleField.trailingAnchor.constraint(lessThanOrEqualTo: pillBadge.leadingAnchor, constant: -12.0),

            pillBadge.trailingAnchor.constraint(equalTo: favBtn.leadingAnchor, constant: -10.0),
            pillBadge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            favBtn.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12.0),
            favBtn.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            favBtn.widthAnchor.constraint(equalToConstant: 20.0),
            favBtn.heightAnchor.constraint(equalToConstant: 20.0)
        ])

        return cell
    }

    // MARK: - Actions & Context Menu

    @objc private func openFolderClicked(_ sender: Any?) {
        onOpenFolder?()
    }

    @objc private func openPDFClicked(_ sender: Any?) {
        onOpenPDF?()
    }

    @objc private func documentRowClicked(_ sender: Any?) {
        let row = documentTableView.clickedRow >= 0 ? documentTableView.clickedRow : documentTableView.selectedRow
        openEntryAtRow(row)
    }

    @objc private func documentRowDoubleClicked(_ sender: Any?) {
        let row = documentTableView.clickedRow >= 0 ? documentTableView.clickedRow : documentTableView.selectedRow
        openEntryAtRow(row)
    }

    private func openEntryAtRow(_ row: Int) {
        guard row >= 0, row < displayedEntries.count else { return }
        let entry = displayedEntries[row]
        let url = URL(fileURLWithPath: entry.path)
        if entry.isWorkspaceFolder {
            onSelectWorkspaceURL?(url)
        } else {
            onSelectFileURL?(url)
        }
    }

    @objc private func toggleFavoriteClicked(_ sender: NSButton) {
        let row = sender.tag
        guard row >= 0, row < displayedEntries.count else { return }
        let entry = displayedEntries[row]
        if entry.isWorkspaceFolder {
            onSelectWorkspaceURL?(URL(fileURLWithPath: entry.path))
        } else {
            toggleFavorite(forPath: entry.path)
        }
    }

    public func toggleFavorite(forPath rawPath: String) {
        let normTarget = UIConstants.canonicalPath(rawPath)
        let defaults = UserDefaults.standard
        var favs = defaults.stringArray(forKey: SettingsKeys.favoriteFiles) ?? []
        if let idx = favs.firstIndex(where: { UIConstants.canonicalPath($0) == normTarget }) {
            favs.remove(at: idx)
        } else {
            favs.insert(rawPath, at: 0)
        }
        defaults.set(favs, forKey: SettingsKeys.favoriteFiles)
        refreshContent()
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = documentTableView.clickedRow >= 0 ? documentTableView.clickedRow : documentTableView.selectedRow
        guard row >= 0, row < displayedEntries.count else { return }
        let entry = displayedEntries[row]

        let openItem = NSMenuItem(title: entry.isWorkspaceFolder ? "Open Workspace" : "Open PDF", action: #selector(ctxOpen(_:)), keyEquivalent: "")
        openItem.target = self
        openItem.tag = row
        menu.addItem(openItem)

        if !entry.isWorkspaceFolder {
            let favTitle = entry.isFavorite ? "Remove from Favorites" : "Add to Favorites"
            let favItem = NSMenuItem(title: favTitle, action: #selector(ctxToggleFavorite(_:)), keyEquivalent: "")
            favItem.target = self
            favItem.tag = row
            menu.addItem(favItem)
        }

        menu.addItem(.separator())

        let revealItem = NSMenuItem(title: "Reveal in Finder", action: #selector(ctxRevealInFinder(_:)), keyEquivalent: "")
        revealItem.target = self
        revealItem.tag = row
        menu.addItem(revealItem)

        let copyItem = NSMenuItem(title: "Copy Path", action: #selector(ctxCopyPath(_:)), keyEquivalent: "")
        copyItem.target = self
        copyItem.tag = row
        menu.addItem(copyItem)

        menu.addItem(.separator())

        let removeItem = NSMenuItem(title: "Remove from Recent", action: #selector(ctxRemoveRecent(_:)), keyEquivalent: "")
        removeItem.target = self
        removeItem.tag = row
        menu.addItem(removeItem)
    }

    @objc private func ctxOpen(_ sender: NSMenuItem) {
        openEntryAtRow(sender.tag)
    }

    @objc private func ctxToggleFavorite(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < displayedEntries.count else { return }
        toggleFavorite(forPath: displayedEntries[sender.tag].path)
    }

    @objc private func ctxRevealInFinder(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < displayedEntries.count else { return }
        let url = URL(fileURLWithPath: displayedEntries[sender.tag].path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func ctxCopyPath(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < displayedEntries.count else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(displayedEntries[sender.tag].path, forType: .string)
    }

    @objc private func ctxRemoveRecent(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < displayedEntries.count else { return }
        let entry = displayedEntries[sender.tag]
        let norm = UIConstants.canonicalPath(entry.path)
        let defaults = UserDefaults.standard
        if entry.isWorkspaceFolder {
            var ws = defaults.stringArray(forKey: SettingsKeys.recentWorkspaces) ?? []
            ws.removeAll { UIConstants.canonicalPath($0) == norm }
            defaults.set(ws, forKey: SettingsKeys.recentWorkspaces)
        } else {
            var rf = defaults.stringArray(forKey: SettingsKeys.recentFiles) ?? []
            rf.removeAll { UIConstants.canonicalPath($0) == norm }
            defaults.set(rf, forKey: SettingsKeys.recentFiles)
            defaults.set(rf, forKey: SettingsKeys.recentItems)
        }
        refreshContent()
    }

    // MARK: - NSTextFieldDelegate & Hover Tracking

    public func controlTextDidChange(_ obj: Notification) {
        filterText = filterField.stringValue
        refreshContent()
    }

    @objc private func scrollBoundsChanged(_ notification: Notification) {
        tableHover.clear(in: documentTableView)
    }

    @objc public func mouseMoved(with event: NSEvent) {
        tableHover.handleMouseMoved(with: event, in: documentTableView)
    }

    @objc public func mouseExited(with event: NSEvent) {
        tableHover.clear(in: documentTableView)
    }
}
