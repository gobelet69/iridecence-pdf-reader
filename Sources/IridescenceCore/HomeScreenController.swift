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

struct HomeFavorite: Codable, Equatable {
    let path: String
    let isWorkspace: Bool

    var key: String {
        UIConstants.canonicalPath(isWorkspace ? path : ICloudCoordinator.logicalURL(for: URL(fileURLWithPath: path)).path)
    }

    @MainActor
    static func load() -> [Self] {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: SettingsKeys.homeFavorites),
           let items = try? PropertyListDecoder().decode([Self].self, from: data) {
            return items
        }
        let legacy = defaults.stringArray(forKey: SettingsKeys.favoriteFiles) ?? []
        var seen = Set<String>()
        return legacy.map { Self(path: $0, isWorkspace: false) }.filter { seen.insert($0.key).inserted }
    }

    @MainActor
    static func save(_ items: [Self]) {
        guard let data = try? PropertyListEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: SettingsKeys.homeFavorites)
    }
}

@MainActor
private final class HomeFavoritesLayout: NSCollectionViewFlowLayout {
    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.width != collectionView?.bounds.width || super.shouldInvalidateLayout(forBoundsChange: newBounds)
    }
}

@MainActor
private final class FavoriteTileView: NSView {
    var onOpen: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        ReaderAppearance.drawActiveControl(in: bounds, radius: 6, pixel: 1 / (window?.backingScaleFactor ?? 1))
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onOpen else { return false }
        onOpen()
        return true
    }
}

@MainActor
private final class FavoriteTileItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("HomeFavoriteTile")

    override func loadView() {
        let tile = FavoriteTileView()
        tile.setAccessibilityElement(true)
        tile.setAccessibilityRole(.button)
        tile.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(openTile(_:))))

        let icon = NSImageView()
        icon.contentTintColor = .secondaryLabelColor
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        icon.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(icon)
        tile.addSubview(label)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: tile.centerYAnchor)
        ])
        view = tile
        imageView = icon
        textField = label
    }

    func configure(for entry: HomeDocumentEntry, open: @escaping () -> Void) {
        let tile = view as? FavoriteTileView
        tile?.onOpen = open
        tile?.toolTip = entry.title
        tile?.setAccessibilityLabel(entry.title)
        tile?.setAccessibilityHelp(entry.isWorkspaceFolder ? "Open workspace" : "Open PDF")
        textField?.stringValue = entry.title
        imageView?.image = NSImage(systemSymbolName: entry.isWorkspaceFolder ? "folder" : "doc.richtext",
                                   accessibilityDescription: nil)
    }

    @objc private func openTile(_ sender: Any?) {
        _ = view.accessibilityPerformPress()
    }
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
public final class HomeScreenController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate,
                                         NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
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

    private static let favoriteLimit = 9
    private static let favoriteTileHeight: CGFloat = 34
    private static let favoriteSpacing: CGFloat = 6
    private static let favoriteDragType = NSPasteboard.PasteboardType("org.111iridescence.favorite-order")
    let favoriteGrid = NSCollectionView()
    private let favoritesSection = NSStackView()
    private let seeMoreFavorites = ReaderChromeButton()
    private var favoriteGridHeight: NSLayoutConstraint?
    private var favoriteSectionGap: NSLayoutConstraint?
    private var favoritePreview: [HomeDocumentEntry] = []

    private let sidebarHover = HoverCoordinator()
    private let tableHover = HoverCoordinator()
    private var filterText: String = ""
    private var cachedCategoryEntries: [HomeDocumentEntry] = []
    private var cachedFavoriteEntries: [HomeDocumentEntry] = []
    private static let rowReuseID = NSUserInterfaceItemIdentifier("HomeDocRowView")
    private static let docCellReuseID = NSUserInterfaceItemIdentifier("HomeDocCellView")
    private static var symbolCache: [String: NSImage] = [:]

    private static func cachedSymbol(_ name: String) -> NSImage? {
        if let cached = symbolCache[name] { return cached }
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        img.isTemplate = true
        symbolCache[name] = img
        return img
    }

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
            subtitle: "Click “Open PDF…” or “Open Folder…” in the sidebar, or drag a PDF or workspace folder into this window"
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
        let view = splitViewController.view
        let frame = view.window?.frame
        sidebar.isCollapsed.toggle()
        if let frame, let window = view.window, window.frame != frame {
            window.setFrame(frame, display: false)
        }
        view.layoutSubtreeIfNeeded()
        favoriteGrid.collectionViewLayout?.invalidateLayout()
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
        sidebarScroll.hasVerticalScroller = true
        sidebarScroll.autohidesScrollers = true
        sidebarScroll.documentView = sidebarOutlineView
        sidebarScroll.drawsBackground = false
        sidebarScroll.translatesAutoresizingMaskIntoConstraints = false

        let sidebarEffect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
        sidebarEffect.material = .sidebar
        sidebarEffect.blendingMode = .behindWindow
        sidebarEffect.state = .followsWindowActiveState

        ReaderAppearance.applyPanelBackground(to: sidebarEffect, color: ReaderAppearance.panel)
        sidebarEffect.addSubview(sidebarScroll)

        let openFolderBtn = libraryButton("Open Folder…", symbol: "folder.badge.plus", action: #selector(openFolderClicked(_:)))
        openFolderBtn.setAccessibilityIdentifier("home.openFolder")
        let openPDFBtn = libraryButton("Open PDF…", symbol: "doc.badge.plus", action: #selector(openPDFClicked(_:)))
        openPDFBtn.setAccessibilityIdentifier("home.openPDF")
        openPDFBtn.keyEquivalent = "\r"

        let sidebarActions = NSStackView(views: [openPDFBtn, openFolderBtn])
        sidebarActions.orientation = .vertical
        sidebarActions.alignment = .leading
        sidebarActions.spacing = 6
        sidebarActions.translatesAutoresizingMaskIntoConstraints = false
        sidebarEffect.addSubview(sidebarActions)

        NSLayoutConstraint.activate([
            sidebarScroll.topAnchor.constraint(equalTo: sidebarEffect.topAnchor, constant: 8),
            sidebarScroll.leadingAnchor.constraint(equalTo: sidebarEffect.leadingAnchor),
            sidebarScroll.trailingAnchor.constraint(equalTo: sidebarEffect.trailingAnchor),
            sidebarScroll.bottomAnchor.constraint(equalTo: sidebarActions.topAnchor, constant: -12),
            sidebarActions.leadingAnchor.constraint(equalTo: sidebarEffect.leadingAnchor, constant: 12),
            sidebarActions.trailingAnchor.constraint(equalTo: sidebarEffect.trailingAnchor, constant: -12),
            sidebarActions.bottomAnchor.constraint(equalTo: sidebarEffect.bottomAnchor, constant: -12),
            openPDFBtn.widthAnchor.constraint(equalTo: sidebarActions.widthAnchor),
            openFolderBtn.widthAnchor.constraint(equalTo: sidebarActions.widthAnchor)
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
        let separator = ReaderHairline(vertical: false)

        sectionTitleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        sectionTitleLabel.textColor = .labelColor
        sectionTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        sectionTitleLabel.lineBreakMode = .byTruncatingTail
        sectionTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        filterField.placeholderString = "Filter library…"
        filterField.controlSize = .regular
        filterField.font = .systemFont(ofSize: 12.0)
        filterField.delegate = self
        filterField.setAccessibilityLabel("Filter documents")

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
        documentTableView.registerForDraggedTypes([Self.favoriteDragType])
        documentTableView.setDraggingSourceOperationMask(.move, forLocal: true)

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
        documentScrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(documentViewportResized(_:)),
            name: NSView.frameDidChangeNotification,
            object: documentScrollView.contentView
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollBoundsChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: documentScrollView.contentView
        )

        listHeader.addSubview(sectionTitleLabel)
        configureFavoritesSection()
        let favoritesGap = listHeader.topAnchor.constraint(equalTo: favoritesSection.bottomAnchor)
        favoriteSectionGap = favoritesGap
        for view in [favoritesSection, listHeader, separator, documentScrollView, emptyStateView] {
            rightEffect.addSubview(view)
        }

        NSLayoutConstraint.activate([
            favoritesSection.topAnchor.constraint(equalTo: rightEffect.topAnchor, constant: 12),
            favoritesSection.leadingAnchor.constraint(equalTo: listHeader.leadingAnchor),
            favoritesSection.trailingAnchor.constraint(equalTo: listHeader.trailingAnchor),
            favoritesGap,
            listHeader.leadingAnchor.constraint(equalTo: rightEffect.leadingAnchor, constant: 32),
            listHeader.trailingAnchor.constraint(equalTo: rightEffect.trailingAnchor, constant: -32),
            listHeader.heightAnchor.constraint(equalToConstant: 32),

            sectionTitleLabel.centerYAnchor.constraint(equalTo: listHeader.centerYAnchor),
            sectionTitleLabel.leadingAnchor.constraint(equalTo: listHeader.leadingAnchor),
            sectionTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: listHeader.trailingAnchor),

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
    }

    private func libraryButton(_ title: String, symbol: String, action: Selector) -> ReaderChromeButton {
        let button = ReaderChromeButton()
        button.title = title
        button.target = self
        button.action = action
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: ReaderAppearance.paneControlHeight).isActive = true
        button.isActive = true
        return button
    }

    private func configureFavoritesSection() {
        favoritesSection.orientation = .vertical
        favoritesSection.alignment = .leading
        favoritesSection.detachesHiddenViews = true
        favoritesSection.spacing = 6
        favoritesSection.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: "Favorites")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        seeMoreFavorites.title = "See More"
        seeMoreFavorites.font = .systemFont(ofSize: 12, weight: .medium)
        seeMoreFavorites.target = self
        seeMoreFavorites.action = #selector(showFavoriteLibrary(_:))
        seeMoreFavorites.setAccessibilityIdentifier("home.favorites.more")
        let heading = NSStackView(views: [title, NSView(), seeMoreFavorites])
        heading.alignment = .centerY
        heading.heightAnchor.constraint(equalToConstant: 28).isActive = true
        title.setContentHuggingPriority(.required, for: .horizontal)
        seeMoreFavorites.setContentHuggingPriority(.required, for: .horizontal)
        favoritesSection.addArrangedSubview(heading)
        heading.widthAnchor.constraint(equalTo: favoritesSection.widthAnchor).isActive = true

        let layout = HomeFavoritesLayout()
        layout.minimumInteritemSpacing = Self.favoriteSpacing
        layout.minimumLineSpacing = Self.favoriteSpacing
        favoriteGrid.collectionViewLayout = layout
        favoriteGrid.backgroundColors = [.clear]
        favoriteGrid.autoresizingMask = [.width]
        favoriteGrid.isSelectable = true
        favoriteGrid.dataSource = self
        favoriteGrid.delegate = self
        favoriteGrid.register(FavoriteTileItem.self, forItemWithIdentifier: FavoriteTileItem.identifier)
        favoriteGrid.registerForDraggedTypes([Self.favoriteDragType])
        favoriteGrid.setDraggingSourceOperationMask(.move, forLocal: true)
        favoriteGrid.setAccessibilityLabel("Pinned favorites")
        let container = NSScrollView()
        container.drawsBackground = false
        container.documentView = favoriteGrid
        container.hasVerticalScroller = false
        container.hasHorizontalScroller = false
        favoritesSection.addArrangedSubview(container)
        container.widthAnchor.constraint(equalTo: favoritesSection.widthAnchor).isActive = true
        let height = container.heightAnchor.constraint(equalToConstant: 0)
        favoriteGridHeight = height
        height.isActive = true
    }

    @objc private func showFavoriteLibrary(_ sender: Any?) {
        activateCategory(.favorites)
    }

    private func activateCategory(_ category: HomeSidebarItem) {
        guard activeCategory != category else { return }
        activeCategory = category
        sidebarOutlineView.reloadData()
        refreshContent()
    }

    private func updateFavoritePreview(_ entries: [HomeDocumentEntry]) {
        let show = activeCategory == .home && !entries.isEmpty
        favoritePreview = show ? Array(entries.prefix(Self.favoriteLimit)) : []
        let rows = (favoritePreview.count + 2) / 3
        favoriteGridHeight?.constant = CGFloat(rows) * Self.favoriteTileHeight + CGFloat(max(0, rows - 1)) * Self.favoriteSpacing
        favoriteSectionGap?.constant = show ? 14 : 0
        seeMoreFavorites.isHidden = entries.count <= Self.favoriteLimit
        for subview in favoritesSection.arrangedSubviews { subview.isHidden = !show }
        favoriteGrid.reloadData()
    }

    // MARK: - Data Loading & Filtering

    public func refreshContent() {
        tableHover.clear(in: documentTableView)
        sectionTitleLabel.stringValue = activeCategory == .home ? "Recent Activity" : activeCategory.title

        // Keep active sidebar category selected visually
        if let activeRow = HomeSidebarItem.allCases.firstIndex(of: activeCategory) {
            if activeRow < sidebarOutlineView.numberOfRows && sidebarOutlineView.selectedRow != activeRow {
                sidebarOutlineView.selectRowIndexes(IndexSet(integer: activeRow), byExtendingSelection: false)
            }
        }

        let defaults = UserDefaults.standard
        let recentFiles = defaults.stringArray(forKey: SettingsKeys.recentFiles)
            ?? defaults.stringArray(forKey: SettingsKeys.recentItems)
            ?? []
        let recentWorkspaces = defaults.stringArray(forKey: SettingsKeys.recentWorkspaces) ?? []
        let favorites = HomeFavorite.load()
        let favoriteSet = Set(favorites.map(\.key))

        var entries: [HomeDocumentEntry] = []

        func makeFileEntry(_ rawPath: String) -> HomeDocumentEntry {
            let rawURL = URL(fileURLWithPath: rawPath)
            let logicalURL = ICloudCoordinator.logicalURL(for: rawURL)
            let title = logicalURL.deletingPathExtension().lastPathComponent
            let normPath = UIConstants.canonicalPath(logicalURL.path)
            let isFav = favoriteSet.contains(normPath)
            let cloudStatus = ICloudDownloadManager.shared.effectiveStatus(for: rawURL)

            var sizeDesc = ""
            var st = stat()
            if stat(logicalURL.path, &st) == 0 {
                sizeDesc = ByteCountFormatter.string(fromByteCount: Int64(max(0, st.st_size)), countStyle: .file)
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
                isFavorite: favoriteSet.contains(UIConstants.canonicalPath(rawPath)),
                progressBadge: "Workspace",
                iCloudStatus: .local,
                lastReadTime: 0
            )
        }

        let favoriteEntriesAll = (activeCategory == .home || activeCategory == .favorites)
            ? favorites.map { $0.isWorkspace ? makeWorkspaceEntry($0.path) : makeFileEntry($0.path) }
            : []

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
            entries = favoriteEntriesAll

        case .localFiles:
            entries = recentFiles.filter { !$0.contains("Mobile Documents") && !$0.contains("iCloud") }.map(makeFileEntry)

        case .iCloudDrive:
            entries = recentFiles.filter { $0.contains("Mobile Documents") || $0.contains("iCloud") || $0.hasSuffix(".icloud") }.map(makeFileEntry)

        case .workspaces:
            entries = recentWorkspaces.map(makeWorkspaceEntry)

        default:
            break
        }

        cachedCategoryEntries = entries
        cachedFavoriteEntries = favoriteEntriesAll
        applyFilterToCachedEntries()
    }

    private func applyFilterToCachedEntries() {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        func matchesQuery(_ entry: HomeDocumentEntry) -> Bool {
            query.isEmpty || entry.title.localizedCaseInsensitiveContains(query)
                || entry.subtitle.localizedCaseInsensitiveContains(query)
        }

        let filteredFavs = (activeCategory == .home || activeCategory == .favorites)
            ? cachedFavoriteEntries.filter(matchesQuery)
            : []
        updateFavoritePreview(filteredFavs)

        displayedEntries = query.isEmpty ? cachedCategoryEntries : cachedCategoryEntries.filter(matchesQuery)
        documentTableView.reloadData()

        let isEmpty = displayedEntries.isEmpty
        documentScrollView.isHidden = isEmpty
        emptyStateView.isHidden = !isEmpty
        if isEmpty {
            let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
            switch activeCategory {
            case .favorites:
                emptyStateView.updateContent(
                    symbolName: "star.circle",
                    title: query.isEmpty ? "No favorites yet" : "No matching favorites",
                    subtitle: query.isEmpty ? "Use the star next to a PDF or workspace to pin it." : "Try clearing the library filter."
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
                    subtitle: "Click “Open Folder…” in the sidebar to mount a project directory"
                )
            default:
                emptyStateView.updateContent(
                    symbolName: "doc.richtext",
                    title: query.isEmpty ? "Ready to Read" : "No matching documents",
                    subtitle: query.isEmpty
                        ? "Click “Open PDF…” or “Open Folder…” in the sidebar, or drag a PDF or folder into this window"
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
        activateCategory(cat)
    }

    public func outlineViewSelectionDidChange(_ notification: Notification) {
        let row = sidebarOutlineView.selectedRow
        guard row >= 0,
              let num = sidebarOutlineView.item(atRow: row) as? NSNumber,
              let cat = HomeSidebarItem(rawValue: num.intValue),
              !cat.isHeader else { return }
        activateCategory(cat)
    }

    // MARK: - Document Table NSTableViewDataSource & Delegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        displayedEntries.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView: GlassTableRowView
        if let reused = tableView.makeView(withIdentifier: Self.rowReuseID, owner: self) as? GlassTableRowView {
            rowView = reused
        } else {
            rowView = GlassTableRowView()
            rowView.identifier = Self.rowReuseID
        }
        rowView.isHovered = (row == tableHover.currentRow)
        return rowView
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < displayedEntries.count else { return nil }
        let entry = displayedEntries[row]

        let cell: HomeDocumentCellView
        if let reused = tableView.makeView(withIdentifier: Self.docCellReuseID, owner: self) as? HomeDocumentCellView {
            cell = reused
        } else {
            cell = HomeDocumentCellView(frame: NSRect(x: 0, y: 0, width: 640, height: 52))
            cell.identifier = Self.docCellReuseID
            cell.favBtn.target = self
            cell.favBtn.action = #selector(toggleFavoriteClicked(_:))
        }

        let sym: String
        if entry.isWorkspaceFolder {
            sym = "folder"
        } else if !entry.iCloudStatus.isReadyToOpen {
            sym = "icloud.and.arrow.down"
        } else {
            sym = "doc.richtext"
        }
        cell.iconBadge.tintColor = .secondaryLabelColor
        cell.iconBadge.imageView.image = Self.cachedSymbol(sym)

        cell.titleField.stringValue = entry.title
        cell.titleField.toolTip = entry.title
        cell.subtitleField.stringValue = entry.subtitle
        cell.subtitleField.toolTip = entry.subtitle

        cell.pillBadge.style = entry.iCloudStatus == .failed ? .error : .neutral
        cell.pillBadge.stringValue = entry.progressBadge

        cell.favBtn.tag = row
        let favoriteAction = entry.isFavorite ? "Remove from Favorites" : "Add to Favorites"
        cell.favBtn.toolTip = favoriteAction
        cell.favBtn.setAccessibilityLabel(favoriteAction)
        cell.favBtn.image = Self.cachedSymbol(entry.isFavorite ? "star.fill" : "star")
        cell.favBtn.contentTintColor = entry.isFavorite ? .labelColor : .secondaryLabelColor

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
        openEntry(displayedEntries[row])
    }

    private func openEntry(_ entry: HomeDocumentEntry) {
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
        toggleFavorite(forPath: entry.path, isWorkspace: entry.isWorkspaceFolder)
    }

    public func toggleFavorite(forPath path: String, isWorkspace: Bool = false) {
        let favorite = HomeFavorite(path: path, isWorkspace: isWorkspace)
        var favorites = HomeFavorite.load()
        let key = favorite.key
        if let index = favorites.firstIndex(where: { $0.key == key }) {
            favorites.remove(at: index)
        } else {
            favorites.insert(favorite, at: 0)
        }
        HomeFavorite.save(favorites)
        refreshContent()
    }

    @discardableResult
    func moveFavorite(path: String, relativeTo targetPath: String, after: Bool) -> Bool {
        var favorites = HomeFavorite.load()
        guard path != targetPath, let source = favorites.firstIndex(where: { $0.path == path }),
              favorites.contains(where: { $0.path == targetPath }) else { return false }
        let favorite = favorites.remove(at: source)
        guard let target = favorites.firstIndex(where: { $0.path == targetPath }) else { return false }
        favorites.insert(favorite, at: target + (after ? 1 : 0))
        HomeFavorite.save(favorites)
        refreshContent()
        return true
    }

    private func favoriteWriter(_ path: String) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(path, forType: Self.favoriteDragType)
        return item
    }

    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard activeCategory == .favorites, displayedEntries.indices.contains(row) else { return nil }
        return favoriteWriter(displayedEntries[row].path)
    }

    public func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                          proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard activeCategory == .favorites, (info.draggingSource as? NSTableView) === tableView,
              row >= 0, row <= displayedEntries.count else { return [] }
        tableView.setDropRow(row, dropOperation: .above)
        return .move
    }

    public func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                          dropOperation: NSTableView.DropOperation) -> Bool {
        guard activeCategory == .favorites, (info.draggingSource as? NSTableView) === tableView,
              let path = info.draggingPasteboard.string(forType: Self.favoriteDragType) else { return false }
        if displayedEntries.indices.contains(row) {
            return moveFavorite(path: path, relativeTo: displayedEntries[row].path, after: false)
        }
        guard row == displayedEntries.count, let last = displayedEntries.last else { return false }
        return moveFavorite(path: path, relativeTo: last.path, after: true)
    }

    public func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        favoritePreview.count
    }

    public func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: FavoriteTileItem.identifier, for: indexPath)
        if let tile = item as? FavoriteTileItem, favoritePreview.indices.contains(indexPath.item) {
            let entry = favoritePreview[indexPath.item]
            tile.configure(for: entry) { [weak self] in self?.openEntry(entry) }
        }
        return item
    }

    public func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                               sizeForItemAt indexPath: IndexPath) -> NSSize {
        let available = (collectionView.enclosingScrollView?.contentSize.width ?? collectionView.bounds.width)
        return NSSize(width: max(1, floor((available - 2 * Self.favoriteSpacing) / 3)), height: Self.favoriteTileHeight)
    }

    public func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        guard favoritePreview.indices.contains(indexPath.item) else { return nil }
        return favoriteWriter(favoritePreview[indexPath.item].path)
    }

    public func collectionView(_ collectionView: NSCollectionView, validateDrop info: NSDraggingInfo,
                               proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                               dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        guard (info.draggingSource as? NSCollectionView) === collectionView, !favoritePreview.isEmpty else { return [] }
        return .move
    }

    public func collectionView(_ collectionView: NSCollectionView, acceptDrop info: NSDraggingInfo,
                               indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        guard (info.draggingSource as? NSCollectionView) === collectionView,
              let path = info.draggingPasteboard.string(forType: Self.favoriteDragType),
              let last = favoritePreview.last else { return false }
        if favoritePreview.indices.contains(indexPath.item) {
            let target = favoritePreview[indexPath.item]
            let sourceIndex = favoritePreview.firstIndex(where: { $0.path == path }) ?? indexPath.item
            let after = dropOperation == .on && sourceIndex < indexPath.item
            return moveFavorite(path: path, relativeTo: target.path, after: after)
        }
        return moveFavorite(path: path, relativeTo: last.path, after: true)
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

        let favTitle = entry.isFavorite ? "Remove from Favorites" : "Add to Favorites"
        let favItem = NSMenuItem(title: favTitle, action: #selector(ctxToggleFavorite(_:)), keyEquivalent: "")
        favItem.target = self
        favItem.tag = row
        menu.addItem(favItem)
        if activeCategory == .favorites {
            for (delta, title) in [(-1, "Move Up"), (1, "Move Down")] where displayedEntries.indices.contains(row + delta) {
                let item = menu.addItem(withTitle: title, action: #selector(ctxMoveFavorite(_:)), keyEquivalent: "")
                item.target = self
                item.tag = row
                item.representedObject = delta
            }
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
        let entry = displayedEntries[sender.tag]
        toggleFavorite(forPath: entry.path, isWorkspace: entry.isWorkspaceFolder)
    }

    @objc private func ctxMoveFavorite(_ sender: NSMenuItem) {
        let row = sender.tag
        guard let delta = sender.representedObject as? Int, displayedEntries.indices.contains(row),
              displayedEntries.indices.contains(row + delta) else { return }
        moveFavorite(path: displayedEntries[row].path, relativeTo: displayedEntries[row + delta].path, after: delta > 0)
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
        tableHover.clear(in: documentTableView)
        applyFilterToCachedEntries()
    }

    @objc private func documentViewportResized(_ notification: Notification) {
        documentTableView.sizeLastColumnToFit()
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

@MainActor
private final class HomeDocumentCellView: NSView {
    let iconBadge = HomeRowIconBadgeView(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
    let titleField = NSTextField(labelWithString: "")
    let subtitleField = NSTextField(labelWithString: "")
    let pillBadge = MetadataBadge(text: "", style: .neutral)
    let favBtn = ReaderChromeButton()
    private let rowSeparator = NSBox()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleField.font = .systemFont(ofSize: 13, weight: .semibold)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 1
        titleField.usesSingleLineMode = true
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleField.translatesAutoresizingMaskIntoConstraints = false

        subtitleField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        subtitleField.textColor = .secondaryLabelColor
        subtitleField.lineBreakMode = .byTruncatingMiddle
        subtitleField.maximumNumberOfLines = 1
        subtitleField.usesSingleLineMode = true
        subtitleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleField.translatesAutoresizingMaskIntoConstraints = false

        favBtn.translatesAutoresizingMaskIntoConstraints = false

        rowSeparator.boxType = .custom
        rowSeparator.borderWidth = 0
        rowSeparator.fillColor = ReaderAppearance.hairline
        rowSeparator.translatesAutoresizingMaskIntoConstraints = false

        for view in [rowSeparator, iconBadge, titleField, subtitleField, pillBadge, favBtn] {
            addSubview(view)
        }

        NSLayoutConstraint.activate([
            rowSeparator.leadingAnchor.constraint(equalTo: leadingAnchor),
            rowSeparator.trailingAnchor.constraint(equalTo: trailingAnchor),
            rowSeparator.bottomAnchor.constraint(equalTo: bottomAnchor),
            rowSeparator.heightAnchor.constraint(equalToConstant: 1),
            iconBadge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12.0),
            iconBadge.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconBadge.widthAnchor.constraint(equalToConstant: 32.0),
            iconBadge.heightAnchor.constraint(equalToConstant: 32.0),

            titleField.leadingAnchor.constraint(equalTo: iconBadge.trailingAnchor, constant: 12.0),
            titleField.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: pillBadge.leadingAnchor, constant: -12.0),

            subtitleField.leadingAnchor.constraint(equalTo: titleField.leadingAnchor),
            subtitleField.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 1.0),
            subtitleField.trailingAnchor.constraint(lessThanOrEqualTo: pillBadge.leadingAnchor, constant: -12.0),

            pillBadge.trailingAnchor.constraint(equalTo: favBtn.leadingAnchor, constant: -10.0),
            pillBadge.centerYAnchor.constraint(equalTo: centerYAnchor),

            favBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12.0),
            favBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            favBtn.widthAnchor.constraint(equalToConstant: 20.0),
            favBtn.heightAnchor.constraint(equalToConstant: 20.0)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
