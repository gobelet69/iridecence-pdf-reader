import AppKit
import Foundation
import PDFKit
import UniformTypeIdentifiers

private final class ReaderSplitView: NSSplitView {
    static let grabInset: CGFloat = 16
    private var widthConstraints: [Int: NSLayoutConstraint] = [:]

    func setSidebarWidthConstraint(_ index: Int, visible: Bool) {
        widthConstraints[index]?.isActive = visible
    }

    func setInitialSidebarWidth(_ index: Int, pane: NSView, width: CGFloat) {
        guard widthConstraints[index] == nil else { return }
        let constraint = pane.widthAnchor.constraint(equalToConstant: width)
        constraint.priority = .defaultHigh
        widthConstraints[index] = constraint
        constraint.isActive = true
    }

    private func paneFrame(at index: Int) -> NSRect? {
        guard let controller = delegate as? NSSplitViewController,
              index >= 0, index < controller.splitViewItems.count else { return nil }
        let item = controller.splitViewItems[index]
        guard !item.isCollapsed else { return nil }
        let pane = item.viewController.view
        let frame = pane.convert(pane.bounds, to: self)
        guard frame.width > 1, frame.height > 1 else { return nil }
        return frame
    }

    private func dividerHitRect(at index: Int) -> NSRect? {
        guard (0...1).contains(index), let left = paneFrame(at: index), paneFrame(at: index + 1) != nil else { return nil }
        let x = left.maxX
        guard x > UIConstants.sidebarWidthMin - 1, x < bounds.width - UIConstants.sidebarWidthMin + 1 else { return nil }
        return NSRect(x: x - Self.grabInset, y: bounds.minY, width: dividerThickness + 2 * Self.grabInset, height: bounds.height)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = (0...1).first(where: { dividerHitRect(at: $0)?.contains(point) == true }),
              let window else { super.mouseDown(with: event); return }
        guard let initialPosition = paneFrame(at: index)?.maxX else { return }
        guard let controller = delegate as? NSSplitViewController else { return }
        let targetPane = controller.splitViewItems[index == 0 ? 0 : 2].viewController.view
        let dragWidth: NSLayoutConstraint
        if let existing = widthConstraints[index] {
            dragWidth = existing
        } else {
            dragWidth = targetPane.widthAnchor.constraint(equalToConstant: targetPane.bounds.width)
            dragWidth.priority = .defaultHigh
            widthConstraints[index] = dragWidth
        }
        dragWidth.constant = targetPane.bounds.width
        dragWidth.isActive = true
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            let current = convert(next.locationInWindow, from: nil)
            let desired = initialPosition + current.x - point.x
            let minPosition: CGFloat
            let maxPosition: CGFloat
            if index == 0 {
                minPosition = UIConstants.sidebarWidthMin
                maxPosition = min(UIConstants.sidebarWidthMax, (paneFrame(at: 1)?.maxX ?? bounds.maxX) - UIConstants.readerCenterMinWidth)
            } else {
                minPosition = max((paneFrame(at: 1)?.minX ?? 0) + UIConstants.readerCenterMinWidth, bounds.width - UIConstants.sidebarWidthMax)
                maxPosition = bounds.width - UIConstants.sidebarWidthMin
            }
            guard minPosition <= maxPosition else { continue }
            let position = min(max(desired, minPosition), maxPosition)
            dragWidth.constant = index == 0 ? position : bounds.width - position
            setPosition(position, ofDividerAt: index)
            layoutSubtreeIfNeeded()
            window.invalidateCursorRects(for: self)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        for index in 0...1 {
            if dividerHitRect(at: index)?.contains(local) == true { return self }
        }
        return super.hitTest(point)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for index in 0...1 {
            if let rect = dividerHitRect(at: index) { addCursorRect(rect, cursor: .resizeLeftRight) }
        }
    }
}

private final class ReaderSplitViewController: NSSplitViewController {
    override func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
                   forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        super.splitView(splitView, effectiveRect: proposedEffectiveRect, forDrawnRect: drawnRect, ofDividerAt: dividerIndex).union(drawnRect.insetBy(dx: -ReaderSplitView.grabInset, dy: 0))
    }
}

/// Main application window supporting physical keycode `Cmd+1..9` tab switching (QWERTY + French AZERTY)
/// and Finder file/folder drag-and-drop.
@MainActor
public final class MainWindow: NSWindow {
    public var onSelectTabNumber: ((Int) -> Void)?
    public var onDropFileURLs: (([URL]) -> Void)?

    public override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        registerForDraggedTypes([.fileURL])
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command {
            if let tabNum = TabManager.tabNumberForKeyCode(event.keyCode) {
                onSelectTabNumber?(tabNum)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc public func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        .copy
    }

    @objc public func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pboard = sender.draggingPasteboard
        guard let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else {
            return false
        }
        onDropFileURLs?(urls)
        return true
    }
}

/// Primary `@MainActor` coordinator for Iridescence PDF Reader:
/// manages application lifecycle, main window, unified toolbar, 3-pane split layout,
/// 5-segment right inspector, multi-document tabs, annotations, OCR, and persistence.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSToolbarDelegate, NSWindowDelegate {
    public private(set) var window: MainWindow!
    public private(set) var splitViewController: NSSplitViewController!
    public private(set) var explorerSplitItem: NSSplitViewItem!
    public private(set) var readerSplitItem: NSSplitViewItem!
    public private(set) var inspectorSplitItem: NSSplitViewItem!

    public private(set) var homeScreenController: HomeScreenController!
    public private(set) var workspaceController: WorkspaceOutlineController!
    private var paletteWorkspaceFiles: [String] = []
    private var paletteWorkspaceScanID = UUID()
    private var paletteWorkspaceRoot: String?
    private var indexingWorkspaceRoot: String?
    private var indexingGeneration = UUID()
    public private(set) var pdfOutlineController: PDFOutlineController!
    public private(set) var pdfSearchController: PDFSearchController!
    public private(set) var bookmarksInspectorController: BookmarksInspectorController!
    public private(set) var commandPaletteController: CommandPaletteController!

    public private(set) var pdfView: PDFView!
    public private(set) var pdfPageThumbnailController: PDFPageThumbnailController!
    public var thumbnailView: NSView { pdfPageThumbnailController.scrollView }
    public private(set) var tabBarView: TabBarView!
    public private(set) var tabBarHeightConstraint: NSLayoutConstraint!
    public private(set) var rightSidebarModeLabel: NSTextField!
    private(set) var inspectorModeIndex = 0
    private var inspectorModeButtons: [ReaderChromeButton] = []
    private let railTitle = NSTextField(labelWithString: "")
    private let railPage = MetadataBadge(showsBackground: true)
    private var railZoom: NSButton?
    private var railInspector: ReaderChromeButton?
    private(set) lazy var readerRail = makeReaderRail()
    private lazy var readerRoot = makeReaderRoot()
    private lazy var homeToolbar: NSToolbar = {
        let toolbar = NSToolbar(identifier: Self.homeToolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        return toolbar
    }()


    public let tabManager = TabManager()
    public private(set) var contentMode: AppContentMode = .home
    public private(set) var isDocumentEdited: Bool = false
    public private(set) var isFocusModeActive: Bool = false
    public private(set) var isPresentationModeActive: Bool = false

    private var savedLeftCollapsedBeforeFocus = false
    private var savedRightCollapsedBeforeFocus = false
    private var backHistory: [Int] = []
    private var forwardHistory: [Int] = []
    private var isNavigatingHistory = false
    private var pendingOpenURLs: [URL] = []
    private var pendingPDFSaves: [ObjectIdentifier: Task<Void, Never>] = [:]

    // Toolbar Item Identifiers
    private static let homeToolbarIdentifier = NSToolbar.Identifier("IridescenceHomeToolbar")
    private static let tbHomeSearch = NSToolbarItem.Identifier("HomeSearch")
    private static let tbHomeSettings = NSToolbarItem.Identifier("HomeSettings")
    private static let tbSidebarToggle = NSToolbarItem.Identifier("SidebarToggle")
    public override init() {
        super.init()
    }

    // MARK: - NSApplicationDelegate Lifecycle

    public func applicationDidFinishLaunching(_ notification: Notification) {
        AppLogger.shared.log(.ui, "Iridescence PDF Reader (Native Swift) launching")
        SettingsManager.shared.registerDefaults()
        SettingsManager.shared.applySavedAppearance()
        WorkspaceIndex.shared.loadFromDisk()

        buildMainMenu()
        buildMainWindowAndViews()
        configureCallbacks()

        // Handle pending URLs or CLI arguments
        if !pendingOpenURLs.isEmpty {
            let urls = pendingOpenURLs
            pendingOpenURLs.removeAll()
            handleOpenURLs(urls)
        } else {
            let args = CommandLine.arguments
            if args.count > 1 {
                let firstArg = args[1]
                if !firstArg.hasPrefix("-") && FileManager.default.fileExists(atPath: firstArg) {
                    handleOpenURLs([URL(fileURLWithPath: firstArg)])
                }
            }
        }

        // Trigger automated Visual QA suites when environment variables are present
        let env = ProcessInfo.processInfo.environment
        if env["IRIDESCENCE_SWIFT_VISUAL_QA"] != nil {
            VisualQAHarness.runComplete22StateSwiftVisualQA(app: self)
        } else if env["IRIDESCENCE_QA_FIX_SUITE"] != nil {
            VisualQAHarness.runComplete22StateSwiftVisualQA(app: self)
        } else if env["IRIDESCENCE_VISUAL_QA"] != nil {
            VisualQAHarness.runCanonical19VisualQA(app: self)
        } else if env["IRIDESCENCE_VISUAL_QA_ANNOTATIONS"] != nil {
            VisualQAHarness.runAnnotationsVisualQA(app: self)
        } else if env["IRIDESCENCE_VISUAL_QA_TABS"] != nil {
            VisualQAHarness.runTabsVisualQA(app: self)
        } else if env["IRIDESCENCE_VISUAL_QA_OCR"] != nil {
            VisualQAHarness.runOCRVisualQA(app: self)
        }
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        if window == nil {
            pendingOpenURLs.append(contentsOf: urls)
            return
        }
        handleOpenURLs(urls)
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if waitForPDFSaves(in: tabManager.tabs, then: { [weak self] in
            guard let self else {
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            sender.reply(toApplicationShouldTerminate: self.confirmDiscardEdits(in: self.tabManager.tabs))
        }) {
            return .terminateLater
        }
        return confirmDiscardEdits(in: tabManager.tabs) ? .terminateNow : .terminateCancel
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            window?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    public func applicationDidBecomeActive(_ notification: Notification) {
        checkActiveDocumentExternalModification()
    }

    // MARK: - Window & 3-Pane Split Hierarchy Construction

    public func buildMainWindowAndViews() {
        let initialFrame = WindowGeometry.initialFrame(for: .home)
        window = MainWindow(
            contentRect: initialFrame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Iridescence PDF Reader"
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setFrameAutosaveName("MainWindowGeometry")

        // 1. Left Workspace Explorer
        workspaceController = WorkspaceOutlineController()
        workspaceController.onChooseWorkspace = { [weak self] in self?.openFolder(nil) }
        let leftVC = NSViewController()
        leftVC.view = workspaceController.containerView
        explorerSplitItem = NSSplitViewItem(sidebarWithViewController: leftVC)
        explorerSplitItem.canCollapse = true
        explorerSplitItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        explorerSplitItem.minimumThickness = UIConstants.sidebarWidthMin
        explorerSplitItem.maximumThickness = UIConstants.sidebarWidthMax
        explorerSplitItem.preferredThicknessFraction = 0.21
        explorerSplitItem.automaticMaximumThickness = UIConstants.sidebarWidthDefault
        explorerSplitItem.holdingPriority = NSLayoutConstraint.Priority(251)

        // 2. Document tabs and opaque PDFKit canvas
        let centerEffect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 780, height: 740))
        centerEffect.material = .underWindowBackground
        centerEffect.blendingMode = .behindWindow
        centerEffect.state = .followsWindowActiveState
        centerEffect.autoresizingMask = [.width, .height]

        tabBarView = TabBarView(frame: NSRect(x: 0, y: 0, width: 780, height: TabBarView.barHeight))
        tabBarView.isHidden = true

        pdfView = PDFView(frame: NSRect(x: 0, y: 0, width: 780, height: 700))
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = ReaderAppearance.canvas
        pdfView.pageBreakMargins = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        pdfView.translatesAutoresizingMaskIntoConstraints = false

        let pageInset = NSBox()
        pageInset.boxType = .custom
        pageInset.borderWidth = 0
        pageInset.fillColor = ReaderAppearance.canvas
        pageInset.translatesAutoresizingMaskIntoConstraints = false
        centerEffect.addSubview(tabBarView)
        centerEffect.addSubview(pageInset)
        centerEffect.addSubview(pdfView)

        tabBarHeightConstraint = tabBarView.heightAnchor.constraint(equalToConstant: 0.0)
        NSLayoutConstraint.activate([
            tabBarView.topAnchor.constraint(equalTo: centerEffect.safeAreaLayoutGuide.topAnchor),
            tabBarView.leadingAnchor.constraint(equalTo: centerEffect.leadingAnchor),
            tabBarView.trailingAnchor.constraint(equalTo: centerEffect.trailingAnchor),
            tabBarHeightConstraint,

            pageInset.topAnchor.constraint(equalTo: tabBarView.bottomAnchor),
            pageInset.leadingAnchor.constraint(equalTo: centerEffect.leadingAnchor),
            pageInset.trailingAnchor.constraint(equalTo: centerEffect.trailingAnchor),
            pageInset.heightAnchor.constraint(equalToConstant: 24),
            pdfView.topAnchor.constraint(equalTo: pageInset.bottomAnchor),
            pdfView.leadingAnchor.constraint(equalTo: centerEffect.leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: centerEffect.trailingAnchor),
            pdfView.bottomAnchor.constraint(equalTo: centerEffect.bottomAnchor)
        ])

        let centerVC = NSViewController()
        centerVC.view = centerEffect
        readerSplitItem = NSSplitViewItem(viewController: centerVC)
        readerSplitItem.minimumThickness = UIConstants.readerCenterMinWidth
        readerSplitItem.holdingPriority = NSLayoutConstraint.Priority(200)

        // 3. Right 5-Segment Inspector (Pages | Outline | Search | Bookmarks | Annotations)
        pdfPageThumbnailController = PDFPageThumbnailController(pdfView: pdfView)

        pdfOutlineController = PDFOutlineController(pdfView: pdfView)
        pdfSearchController = PDFSearchController(pdfView: pdfView)
        bookmarksInspectorController = BookmarksInspectorController(pdfView: pdfView)

        let rightContainer = NSView(frame: NSRect(x: 0, y: 0, width: 230, height: 700))
        rightContainer.translatesAutoresizingMaskIntoConstraints = false

        let modes = NSStackView()
        modes.orientation = .horizontal
        modes.distribution = .fillEqually
        modes.spacing = 2
        modes.translatesAutoresizingMaskIntoConstraints = false
        modes.setAccessibilityRole(.radioGroup)
        modes.setAccessibilityLabel("Document Inspector")
        let definitions = [("square.grid.2x2", "Pages"), ("list.bullet", "Outline"),
                           ("magnifyingglass", "Search"), ("bookmark", "Bookmarks"),
                           ("note.text", "Annotations")]
        for (index, definition) in definitions.enumerated() {
            let button = chromeButton(definition.0, definition.1, #selector(inspectorModeClicked(_:)))
            button.tag = index
            button.setAccessibilityRole(.radioButton)
            button.setAccessibilityIdentifier("reader.inspector.mode.\(index)")
            modes.addArrangedSubview(button)
            inspectorModeButtons.append(button)
        }

        rightSidebarModeLabel = NSTextField(labelWithString: "Pages")
        rightSidebarModeLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        rightSidebarModeLabel.textColor = .labelColor
        rightSidebarModeLabel.alignment = .center
        rightSidebarModeLabel.translatesAutoresizingMaskIntoConstraints = false

        let segHeaderWrapper = NSView()
        segHeaderWrapper.translatesAutoresizingMaskIntoConstraints = false
        segHeaderWrapper.addSubview(modes)

        let rightSeparator = NSBox()
        rightSeparator.boxType = .separator
        rightSeparator.translatesAutoresizingMaskIntoConstraints = false

        let contentWrapper = NSView()
        contentWrapper.translatesAutoresizingMaskIntoConstraints = false

        let viewsToStack: [NSView] = [
            pdfPageThumbnailController.scrollView,
            pdfOutlineController.scrollView,
            pdfOutlineController.emptyStateView,
            pdfSearchController.containerView,
            bookmarksInspectorController.scrollView,
            bookmarksInspectorController.emptyStateView
        ]
        for v in viewsToStack {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentWrapper.addSubview(v)
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: contentWrapper.topAnchor),
                v.leadingAnchor.constraint(equalTo: contentWrapper.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: contentWrapper.trailingAnchor),
                v.bottomAnchor.constraint(equalTo: contentWrapper.bottomAnchor)
            ])
        }

        rightContainer.addSubview(segHeaderWrapper)
        rightContainer.addSubview(rightSeparator)
        rightContainer.addSubview(contentWrapper)
        rightContainer.addSubview(rightSidebarModeLabel)

        NSLayoutConstraint.activate([
            modes.centerYAnchor.constraint(equalTo: segHeaderWrapper.centerYAnchor),
            modes.leadingAnchor.constraint(equalTo: segHeaderWrapper.leadingAnchor, constant: 8),
            modes.trailingAnchor.constraint(equalTo: segHeaderWrapper.trailingAnchor, constant: -8),

            rightSidebarModeLabel.topAnchor.constraint(equalTo: rightSeparator.bottomAnchor, constant: 12),
            rightSidebarModeLabel.leadingAnchor.constraint(equalTo: rightContainer.leadingAnchor),
            rightSidebarModeLabel.trailingAnchor.constraint(equalTo: rightContainer.trailingAnchor),

            segHeaderWrapper.topAnchor.constraint(equalTo: rightContainer.topAnchor),
            segHeaderWrapper.leadingAnchor.constraint(equalTo: rightContainer.leadingAnchor),
            segHeaderWrapper.trailingAnchor.constraint(equalTo: rightContainer.trailingAnchor),
            segHeaderWrapper.heightAnchor.constraint(equalToConstant: 40),

            rightSeparator.topAnchor.constraint(equalTo: segHeaderWrapper.bottomAnchor),
            rightSeparator.leadingAnchor.constraint(equalTo: rightContainer.leadingAnchor),
            rightSeparator.trailingAnchor.constraint(equalTo: rightContainer.trailingAnchor),
            rightSeparator.heightAnchor.constraint(equalToConstant: 1.0),

            contentWrapper.topAnchor.constraint(equalTo: rightSidebarModeLabel.bottomAnchor, constant: 8),
            contentWrapper.leadingAnchor.constraint(equalTo: rightContainer.leadingAnchor),
            contentWrapper.trailingAnchor.constraint(equalTo: rightContainer.trailingAnchor),
            contentWrapper.bottomAnchor.constraint(equalTo: rightContainer.bottomAnchor)
        ])

        let rightEffect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 230, height: 740))
        rightEffect.material = .sidebar
        rightEffect.blendingMode = .behindWindow
        rightEffect.state = .followsWindowActiveState
        rightEffect.autoresizingMask = [.width, .height]

        ReaderAppearance.applyPanelBackground(to: rightContainer, color: ReaderAppearance.panel)
        rightEffect.addSubview(rightContainer)

        NSLayoutConstraint.activate([
            rightContainer.topAnchor.constraint(equalTo: rightEffect.safeAreaLayoutGuide.topAnchor),
            rightContainer.leadingAnchor.constraint(equalTo: rightEffect.leadingAnchor),
            rightContainer.trailingAnchor.constraint(equalTo: rightEffect.trailingAnchor),
            rightContainer.bottomAnchor.constraint(equalTo: rightEffect.bottomAnchor)
        ])

        let rightVC = NSViewController()
        rightVC.view = rightEffect
        inspectorSplitItem = NSSplitViewItem(inspectorWithViewController: rightVC)
        inspectorSplitItem.canCollapse = true
        inspectorSplitItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        inspectorSplitItem.minimumThickness = UIConstants.sidebarWidthMin
        inspectorSplitItem.maximumThickness = UIConstants.sidebarWidthMax
        inspectorSplitItem.preferredThicknessFraction = 0.24
        inspectorSplitItem.automaticMaximumThickness = UIConstants.inspectorWidthDefault
        inspectorSplitItem.holdingPriority = NSLayoutConstraint.Priority(250)
        inspectorSplitItem.isCollapsed = true

        splitViewController = ReaderSplitViewController()
        let readerSplit = ReaderSplitView(frame: window.contentView?.bounds ?? initialFrame)
        readerSplit.isVertical = true
        readerSplit.dividerStyle = .thin
        splitViewController.splitView = readerSplit
        splitViewController.addSplitViewItem(explorerSplitItem)
        splitViewController.addSplitViewItem(readerSplitItem)
        splitViewController.addSplitViewItem(inspectorSplitItem)

        // Restore saved right sidebar segment
        let savedRightMode = min(max(UserDefaults.standard.integer(forKey: SettingsKeys.rightSidebarMode), 0), 4)
        switchSidebarToIndex(savedRightMode)

        // 4. Home Screen & Command Palette
        homeScreenController = HomeScreenController()
        commandPaletteController = CommandPaletteController()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(pdfPageChanged(_:)),
            name: .PDFViewPageChanged,
            object: pdfView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(pdfScaleChanged(_:)),
            name: .PDFViewScaleChanged,
            object: pdfView
        )

        // Default to Home screen on cold launch unless a document is opened
        showHomeScreen(nil)
        WindowGeometry.sanitizeWindow(window, kind: .home)
        window.makeKeyAndOrderFront(nil)
    }

    private func configureCallbacks() {
        window.onSelectTabNumber = { [weak self] tabNum in
            guard let self else { return }
            let count = self.tabManager.tabCount
            guard count > 0 else { return }
            let targetIdx = (tabNum == 9) ? (count - 1) : (tabNum - 1)
            if targetIdx >= 0 && targetIdx < count {
                self.switchToTab(at: targetIdx)
            }
        }

        window.onDropFileURLs = { [weak self] urls in
            self?.handleOpenURLs(urls)
        }

        homeScreenController.onOpenPDF = { [weak self] in
            self?.openDocument(nil)
        }
        homeScreenController.onOpenFolder = { [weak self] in
            self?.openFolder(nil)
        }
        homeScreenController.onSelectFileURL = { [weak self] url in
            self?.openFile(at: url)
        }
        homeScreenController.onSelectWorkspaceURL = { [weak self] url in
            self?.openFolder(at: url)
        }

        workspaceController.onSelectPDF = { [weak self] url in
            self?.openFile(at: url, fromWorkspaceSidebar: true)
        }
        workspaceController.onOpenFolderAsWorkspace = { [weak self] url in
            self?.openFolder(at: url)
        }
        pdfSearchController.searchRootProvider = { [weak self] scope in
            guard let self, self.contentMode == .workspace, let root = self.workspaceController.rootNode?.path else { return nil }
            if scope == 2 { return root }
            if let node = self.workspaceController.outlineView.item(atRow: self.workspaceController.outlineView.selectedRow) as? WorkspaceNode {
                return node.isDirectory ? node.path : (node.path as NSString).deletingLastPathComponent
            }
            return self.tabManager.activeTab?.workspaceRoot == root
                ? (self.tabManager.activeTab?.path as NSString?)?.deletingLastPathComponent ?? root : root
        }
        pdfSearchController.indexingProvider = { [weak self] in
            guard let self else { return false }
            return self.indexingWorkspaceRoot == self.workspaceController.rootNode?.path
        }
        pdfSearchController.onOpenSearchResult = { [weak self] path, page in
            guard let self else { return }
            let query = self.pdfSearchController.searchField.stringValue
            self.openFile(at: URL(fileURLWithPath: path), fromWorkspaceSidebar: true)
            if self.tabManager.activeTab?.path == path, let target = self.pdfView.document?.page(at: page) {
                self.pdfView.go(to: target)
            }
            self.pdfSearchController.performSearch(query)
            _ = self.pdfSearchController.highlightMatch(query, onPage: page)
        }

        ICloudDownloadManager.shared.onAutoOpenReady = { [weak self] verifiedURL in
            guard let self = self else { return }
            self.openFile(at: verifiedURL, fromWorkspaceSidebar: true)
        }

        ICloudDownloadManager.shared.onBackgroundDownloadReady = { [weak self] _ in
            guard let self = self else { return }
            self.homeScreenController.refreshContent()
        }

        ICloudDownloadManager.shared.onStateChanged = { [weak self] session in
            guard let self = self else { return }
            self.workspaceController.updateNode(for: session)
        }

        bookmarksInspectorController.onAnnotationDeleted = { [weak self] in
            self?.markDocumentEdited(true)
        }

        tabBarView.onSelectTab = { [weak self] idx in
            self?.switchToTab(at: idx)
        }
        tabBarView.onCloseTab = { [weak self] idx in
            self?.closeTab(at: idx)
        }
        tabBarView.onCloseOtherTabs = { [weak self] keepIdx in
            self?.closeOtherTabs(keeping: keepIdx)
        }
        tabBarView.onNewTab = { [weak self] in
            self?.openDocument(nil)
        }

        commandPaletteController.workspaceFilesProvider = { [weak self] in
            self?.paletteWorkspaceFiles ?? []
        }
        commandPaletteController.workspaceRootProvider = { [weak self] in
            guard let self, self.contentMode == .workspace else { return nil }
            return self.workspaceController.rootNode?.path
        }
        commandPaletteController.recentFilesProvider = {
            UserDefaults.standard.stringArray(forKey: SettingsKeys.recentFiles) ?? []
        }
        commandPaletteController.outlineEntriesProvider = { [weak self] in
            self?.pdfOutlineController.flattenedEntries() ?? []
        }
        commandPaletteController.currentDocumentBookmarksProvider = { [weak self] in
            guard let activePath = self?.tabManager.activeTab?.path, !activePath.isEmpty else {
                return BookmarksManager.shared.loadAllBookmarks()
            }
            return BookmarksManager.shared.getBookmarks(forDocument: activePath)
        }
        commandPaletteController.onTriggerAction = { [weak self] action in
            self?.handlePaletteAction(action)
        }

        SettingsWindowController.shared.onSettingsChanged = { [weak self] in
            self?.applyRuntimeSettings()
        }
        SettingsWindowController.shared.onIndexingChanged = { [weak self] in
            guard let self, self.contentMode == .workspace, let root = self.workspaceController.rootNode?.path else { return }
            self.beginIndexingWorkspace(rootPath: root)
        }

    }

    // MARK: - Unified NSToolbarDelegate

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.tbSidebarToggle, .flexibleSpace, Self.tbHomeSearch, Self.tbHomeSettings]
    }

    public func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case Self.tbHomeSearch:
            let item = NSSearchToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Filter Documents"
            item.toolTip = "Filter documents and workspaces"
            item.searchField = homeScreenController.filterField
            item.preferredWidthForSearchField = 224
            return item

        case Self.tbHomeSettings:
            return toolbarButton(itemIdentifier, "Settings", "slider.horizontal.3", "Open Settings (⌘,)",
                                 #selector(openSettings(_:)))

        case Self.tbSidebarToggle:
            let item = toolbarButton(itemIdentifier, "Explorer", "sidebar.left", "Toggle Explorer (⌘B)",
                                     #selector(toggleLeftSidebar(_:)))
            item.isNavigational = true
            return item

        default:
            return nil
        }
    }

    private func toolbarButton(_ identifier: NSToolbarItem.Identifier, _ title: String, _ symbol: String,
                               _ help: String, _ action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = title
        item.toolTip = help
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        item.target = self
        item.action = action
        item.isBordered = true
        return item
    }

    private func chromeButton(_ symbol: String, _ label: String, _ action: Selector) -> ReaderChromeButton {
        let button = ReaderChromeButton()
        button.title = ""
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        button.imagePosition = .imageOnly
        button.target = self
        button.action = action
        button.isBordered = false
        button.contentTintColor = .labelColor
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }

    private func makeReaderRail() -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: window.frame.width, height: 40))
        ReaderAppearance.applyPanelBackground(to: view, color: ReaderAppearance.panel)

        func icon(_ symbol: String, _ name: String, _ label: String, _ action: Selector) -> ReaderChromeButton {
            let button = chromeButton(symbol, label, action)
            button.setAccessibilityIdentifier("reader.rail.\(name)")
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            return button
        }

        func divider() -> NSView {
            let line = ReaderHairline(vertical: true)
            line.widthAnchor.constraint(equalToConstant: 1).isActive = true
            line.heightAnchor.constraint(equalToConstant: 16).isActive = true
            return line
        }

        let explorer = icon("sidebar.left", "explorer", "Toggle Explorer (⌘B)", #selector(toggleLeftSidebar(_:)))
        let home = icon("house", "home", "Library Home (⇧⌘H)", #selector(showHomeScreen(_:)))
        let previous = icon("chevron.left", "previous", "Previous Page", #selector(previousRailPage(_:)))
        let next = icon("chevron.right", "next", "Next Page", #selector(nextRailPage(_:)))
        let minus = icon("minus", "minus", "Zoom Out", #selector(zoomOut(_:)))
        let plus = icon("plus", "plus", "Zoom In", #selector(zoomIn(_:)))
        let inspector = icon("sidebar.right", "inspector", "PDF Inspector", #selector(toggleRightSidebar(_:)))
        inspector.setAccessibilityRole(.checkBox)
        railInspector = inspector

        let markup = chromeButton("pencil", "Markup", #selector(showRailMarkup(_:)))
        markup.title = "Markup"
        markup.imagePosition = .imageLeading
        markup.font = .systemFont(ofSize: 12, weight: .medium)
        markup.setAccessibilityIdentifier("reader.rail.markup")
        markup.widthAnchor.constraint(equalToConstant: 74).isActive = true

        let zoom = NSButton(title: "100%", target: self, action: #selector(zoomActualSize(_:)))
        zoom.isBordered = false
        zoom.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        zoom.toolTip = "Actual Size"
        zoom.setAccessibilityLabel("Zoom, reset to actual size")
        zoom.setAccessibilityIdentifier("reader.rail.zoom")
        zoom.translatesAutoresizingMaskIntoConstraints = false
        zoom.widthAnchor.constraint(equalToConstant: 41).isActive = true
        zoom.heightAnchor.constraint(equalToConstant: 24).isActive = true
        railZoom = zoom

        railTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        railTitle.textColor = .labelColor
        railTitle.maximumNumberOfLines = 1
        railTitle.usesSingleLineMode = true
        railTitle.lineBreakMode = .byTruncatingTail
        railTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        railTitle.setAccessibilityIdentifier("reader.rail.title")
        railPage.setAccessibilityIdentifier("reader.rail.page")

        let left = NSStackView(views: [explorer, home, divider(), railTitle, railPage])
        left.orientation = .horizontal
        left.alignment = .centerY
        left.spacing = 6
        left.translatesAutoresizingMaskIntoConstraints = false
        railPage.setContentCompressionResistancePriority(.required, for: .horizontal)

        let right = NSStackView(views: [previous, next, divider(), minus, zoom, plus,
                                        divider(), markup, divider(), inspector])
        right.orientation = .horizontal
        right.alignment = .centerY
        right.spacing = 4
        right.translatesAutoresizingMaskIntoConstraints = false

        let bottom = ReaderHairline(vertical: false)
        [left, right, bottom].forEach { view.addSubview($0) }
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 84),
            left.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -12),
            right.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            right.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            bottom.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottom.heightAnchor.constraint(equalToConstant: 1)
        ])

        updateInspectorToolbarItem()
        return view
    }

    private func makeReaderRoot() -> NSViewController {
        let root = NSViewController()
        root.view = NSView(frame: NSRect(origin: .zero, size: window.frame.size))
        root.addChild(splitViewController)
        let split = splitViewController.view
        let rail = readerRail
        // Keep the split view's pane widths from becoming the window's fitted minimum.
        split.translatesAutoresizingMaskIntoConstraints = true
        split.autoresizingMask = [.width, .height]
        split.frame = NSRect(x: 0, y: 0, width: root.view.bounds.width, height: root.view.bounds.height - 40)
        root.view.addSubview(split)
        rail.autoresizingMask = [.width, .minYMargin]
        rail.frame = NSRect(x: 0, y: split.frame.maxY, width: root.view.bounds.width, height: 40)
        root.view.addSubview(rail)
        return root
    }

    private func setReaderRailVisible(_ visible: Bool) {
        readerRail.isHidden = !visible
        let size = readerRoot.view.bounds.size
        let splitHeight = max(0, size.height - (visible ? 40 : 0))
        splitViewController.view.frame = NSRect(x: 0, y: 0, width: size.width, height: splitHeight)
        readerRail.frame = NSRect(x: 0, y: splitHeight, width: size.width, height: visible ? 40 : 0)
    }

    private func updateInspectorToolbarItem() {
        let visible = inspectorSplitItem?.isCollapsed == false
        railInspector?.isActive = visible
        railInspector?.setAccessibilityValue(NSNumber(value: visible))
        railInspector?.toolTip = visible ? "Hide PDF Inspector (⌥⌘B)" : "Show PDF Inspector (⌥⌘B)"
    }

    @objc private func previousRailPage(_ sender: Any?) { pdfView.goToPreviousPage(sender) }
    @objc private func nextRailPage(_ sender: Any?) { pdfView.goToNextPage(sender) }

    @objc private func showRailMarkup(_ sender: NSButton) {
        let menu = NSMenu(title: "Markup")
        for (title, action) in [
            ("Highlight Selection", #selector(highlightSelection(_:))),
            ("Underline Selection", #selector(underlineSelection(_:))),
            ("Strike Out Selection", #selector(strikeoutSelection(_:))),
            ("Add Note", #selector(addNoteToSelection(_:))),
            ("Toggle Bookmark", #selector(toggleBookmark(_:)))
        ] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }

    // MARK: - Opening Files, Folders & Mode Transitions

    public func handleOpenURLs(_ urls: [URL]) {
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                openFolder(at: url)
            } else {
                openFile(at: url)
            }
        }
    }

    public func openFile(at url: URL, fromWorkspaceSidebar: Bool = false) {
        let logicalURL = ICloudCoordinator.logicalURL(for: url)
        let resolvedURL: URL
        if FileManager.default.fileExists(atPath: url.path) {
            resolvedURL = url
        } else if FileManager.default.fileExists(atPath: logicalURL.path) {
            resolvedURL = logicalURL
        } else {
            let placeholderURL = ICloudCoordinator.placeholderURL(for: logicalURL)
            if FileManager.default.fileExists(atPath: placeholderURL.path) {
                resolvedURL = placeholderURL
            } else {
                UtilityWindows.shared.showError(title: "File Not Found", message: "The file at “\(url.path)” could not be found on disk.")
                return
            }
        }

        let cloudStatus = ICloudCoordinator.status(for: resolvedURL)
        if cloudStatus == .cloudOnly || cloudStatus == .downloadRequested || cloudStatus == .downloading {
            ICloudDownloadManager.shared.requestDownload(for: resolvedURL, autoOpenWhenReady: true)
            return
        }

        let path = resolvedURL.path

        // Check if already open in a tab
        if let existingTabIdx = tabManager.indexOfPath(path) {
            if fromWorkspaceSidebar || contentMode == .workspace {
                let oldRoot = tabManager.tabs[existingTabIdx].workspaceRoot
                tabManager.tabs[existingTabIdx].mode = .workspace
                tabManager.tabs[existingTabIdx].workspaceRoot = workspaceController.rootNode?.path
                if oldRoot != tabManager.tabs[existingTabIdx].workspaceRoot { saveWorkspaceSession(root: oldRoot) }
            }
            if contentMode == .home {
                transitionToReaderLayout(mode: tabManager.tabs[existingTabIdx].mode)
            }
            switchToTab(at: existingTabIdx)
            if SettingsManager.shared.autoRevealSidebar {
                workspaceController.revealFile(atPath: path)
            }
            saveWorkspaceSession(root: tabManager.activeTab?.workspaceRoot)
            return
        }

        guard let doc = PDFDocument(url: resolvedURL) else {
            UtilityWindows.shared.showError(title: "Cannot Open PDF", message: "“\(resolvedURL.lastPathComponent)” is not a valid or readable PDF document.")
            return
        }

        recordRecentFile(path)

        let targetMode: AppContentMode = (fromWorkspaceSidebar || contentMode == .workspace) ? .workspace : .standaloneDocument
        let title = url.deletingPathExtension().lastPathComponent
        let wsRoot = workspaceController.rootNode?.path

        if !SettingsManager.shared.openInNewTab,
           tabManager.activeTab?.isEdited == false,
           pdfView.document === tabManager.activeTab?.document {
            if let active = tabManager.activeTab {
                saveReadingPosition(for: active.path)
                active.path = path
                active.title = title
                active.document = doc
                active.pageIndex = 0
                active.isEdited = false
                active.mode = targetMode
                active.workspaceRoot = wsRoot
                active.lastKnownMtime = TabManager.fileMtime(forPath: path)
                active.fileRevision = PDFFileRevision.read(at: resolvedURL.resolvingSymlinksInPath())
            }
        } else {
            if let active = tabManager.activeTab {
                saveCurrentTabViewportState(into: active)
            }
            _ = tabManager.addTab(
                path: path,
                title: title,
                document: doc,
                mode: targetMode,
                workspaceRoot: wsRoot
            )
        }

        transitionToReaderLayout(mode: targetMode)
        applyActiveTabToReader(restoreSavedPosition: SettingsManager.shared.restoreReadingPos)

        if targetMode == .workspace && SettingsManager.shared.autoRevealSidebar {
            workspaceController.revealFile(atPath: path)
        }
        saveWorkspaceSession(root: wsRoot)
    }

    public func openFolder(at url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            openFile(at: url)
            return
        }

        if contentMode == .workspace { saveWorkspaceSession(root: workspaceController.rootNode?.path) }
        recordRecentWorkspace(url.path)
        workspaceController.loadWorkspace(rootURL: url)
        refreshPaletteWorkspaceFiles(root: url.path)
        beginIndexingWorkspace(rootPath: url.path)

        transitionToReaderLayout(mode: .workspace)
        setSidebar(explorerSplitItem, collapsed: false)

        let session = SettingsManager.shared.workspaceSession(root: url.path)
        let paths = SettingsManager.shared.restoreWorkspaceTabs ? session.paths : []
        if SettingsManager.shared.restoreWorkspaceDocument {
            for path in paths {
                guard tabManager.indexOfPath(path) == nil,
                      FileManager.default.fileExists(atPath: path),
                      let doc = PDFDocument(url: URL(fileURLWithPath: path)) else { continue }
                _ = tabManager.addTab(path: path, title: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                                      document: doc, mode: .workspace, workspaceRoot: url.path)
            }
            if let active = session.active, FileManager.default.fileExists(atPath: active) {
                if let index = tabManager.indexOfPath(active) {
                    switchToTab(at: index)
                } else {
                    openFile(at: URL(fileURLWithPath: active), fromWorkspaceSidebar: true)
                }
                return
            }
        }
        pdfView.document = nil
        pdfPageThumbnailController.reload(for: nil)
        pdfOutlineController.loadOutline(from: nil)
        pdfSearchController.cancelAndReset()
        tabBarView.isHidden = true
        tabBarHeightConstraint.constant = 0
        window.isDocumentEdited = false
        window.title = url.lastPathComponent
        window.subtitle = "Workspace"
        updateWindowTitleAndToolbar()
    }

    private func beginIndexingWorkspace(rootPath: String) {
        let generation = UUID()
        indexingGeneration = generation
        if SettingsManager.shared.deepWorkspaceSearch {
            indexingWorkspaceRoot = rootPath
            Task.detached(priority: .utility) { [weak self] in
                WorkspaceIndex.shared.indexWorkspaceDirectory(rootPath)
                await MainActor.run {
                    guard let self, self.indexingGeneration == generation, self.indexingWorkspaceRoot == rootPath else { return }
                    self.indexingWorkspaceRoot = nil
                    if self.workspaceController.rootNode?.path == rootPath,
                       self.pdfSearchController.searchScope > 0,
                       !self.pdfSearchController.searchField.stringValue.isEmpty {
                        self.pdfSearchController.performSearch(self.pdfSearchController.searchField.stringValue)
                    }
                }
            }
        } else {
            indexingWorkspaceRoot = nil
        }
    }

    private func saveWorkspaceSession(root: String?) {
        guard let root else { return }
        let paths = tabManager.tabs.filter { $0.mode == .workspace && $0.workspaceRoot == root }.map(\.path)
        let active = tabManager.activeTab.flatMap { $0.workspaceRoot == root && pdfView.document === $0.document ? $0.path : nil }
        let previous = SettingsManager.shared.workspaceSession(root: root)
        SettingsManager.shared.saveWorkspaceSession(root: root, paths: paths, active: active ?? previous.active)
    }

    private func refreshPaletteWorkspaceFiles(root: String) {
        let scanID = UUID()
        paletteWorkspaceScanID = scanID
        if paletteWorkspaceRoot != root { paletteWorkspaceFiles = [] }
        paletteWorkspaceRoot = root
        let scanRoot = root
        let includeHidden = SettingsManager.shared.showHiddenFiles
        Task.detached(priority: .utility) { [weak self] in
            let files = WorkspaceNode.collectAllPDFPaths(in: scanRoot, showHiddenFiles: includeHidden)
            await MainActor.run {
                guard let self, self.paletteWorkspaceScanID == scanID else { return }
                self.paletteWorkspaceFiles = files
                if self.commandPaletteController.panel.isVisible {
                    self.commandPaletteController.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
                }
            }
        }

    }

    private func transitionToReaderLayout(mode: AppContentMode) {
        let frame = window.frame
        contentMode = mode

        if window.contentViewController !== readerRoot {
            (splitViewController.splitView as? ReaderSplitView)?.setSidebarWidthConstraint(0, visible: mode == .workspace)
            explorerSplitItem.isCollapsed = mode != .workspace
            window.toolbar = nil
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            readerRoot.view.frame = window.contentView?.bounds ?? .zero
            window.contentViewController = readerRoot
        } else {
            setSidebar(explorerSplitItem, collapsed: mode != .workspace)
        }

        setReaderRailVisible(!isPresentationModeActive)
        updateWindowTitleAndToolbar()
        // Replacing a root controller and showing its toolbar can change the
        // window's fitting size. Retain the frame the person chose.
        window.setFrame(frame, display: true)
        updateSidebarWidthLimits()
        if mode == .workspace, let split = splitViewController.splitView as? ReaderSplitView {
            split.setInitialSidebarWidth(0, pane: explorerSplitItem.viewController.view, width: initialSidebarWidth(for: explorerSplitItem))
        }
    }

    @objc public func showHomeScreen(_ sender: Any?) {
        if contentMode == .workspace { saveWorkspaceSession(root: workspaceController.rootNode?.path) }
        if let active = tabManager.activeTab {
            saveCurrentTabViewportState(into: active)
        }
        let frame = window.frame
        contentMode = .home
        homeScreenController.refreshContent()
        homeScreenController.viewController.view.frame = window.contentView?.bounds ?? .zero
        window.contentViewController = homeScreenController.viewController
        window.title = "Iridescence PDF Reader"
        window.subtitle = ""
        window.titlebarAppearsTransparent = false
        window.titleVisibility = .visible
        if window.toolbar !== homeToolbar {
            window.toolbar = homeToolbar
        }
        window.toolbar?.isVisible = true
        window.setFrame(frame, display: true)
    }

    // MARK: - Multi-Document Tab Operations

    public func switchToTab(at index: Int) {
        guard index >= 0, index < tabManager.tabCount else { return }
        if let current = tabManager.activeTab {
            saveCurrentTabViewportState(into: current)
        }
        tabManager.activeIndex = index
        if let nextTab = tabManager.activeTab {
            if nextTab.mode == .workspace, let wsRoot = nextTab.workspaceRoot {
                if workspaceController.rootNode?.path != wsRoot {
                    workspaceController.loadWorkspace(rootURL: URL(fileURLWithPath: wsRoot))
                    refreshPaletteWorkspaceFiles(root: wsRoot)
                    beginIndexingWorkspace(rootPath: wsRoot)
                }
                setSidebar(explorerSplitItem, collapsed: false)
                contentMode = .workspace
                if SettingsManager.shared.autoRevealSidebar {
                    workspaceController.revealFile(atPath: nextTab.path)
                }
            }
            applyActiveTabToReader(restoreSavedPosition: false)
            saveWorkspaceSession(root: nextTab.workspaceRoot)
        }
    }

    public func closeTab(at index: Int) {
        guard index >= 0, index < tabManager.tabCount else { return }
        let closingTab = tabManager.tabs[index]
        if waitForPDFSaves(in: [closingTab], then: { [weak self] in
            guard let self, !closingTab.isEdited,
                  let remainingIndex = self.tabManager.tabs.firstIndex(where: { $0 === closingTab }) else { return }
            self.closeTab(at: remainingIndex)
        }) { return }
        guard confirmDiscardEdits(in: [closingTab]) else { return }
        saveReadingPosition(for: closingTab.path)

        _ = tabManager.removeTab(at: index, recordClosed: SettingsManager.shared.reopenClosedTabs)
        saveWorkspaceSession(root: closingTab.workspaceRoot)
        if tabManager.tabCount == 0 {
            pdfView.document = nil
            pdfPageThumbnailController.reload(for: nil)
            pdfOutlineController.loadOutline(from: nil)
            pdfSearchController.cancelAndReset()
            isDocumentEdited = false
            window.isDocumentEdited = false
            updateTabBarVisibility()
            showHomeScreen(nil)
        } else {
            applyActiveTabToReader(restoreSavedPosition: false)
            saveWorkspaceSession(root: closingTab.workspaceRoot)
        }
    }

    public func closeOtherTabs(keeping index: Int) {
        guard index >= 0, index < tabManager.tabCount else { return }
        let kept = tabManager.tabs[index]
        let closing = tabManager.tabs.filter { $0 !== kept }
        if waitForPDFSaves(in: closing, then: { [weak self] in
            guard let self, closing.allSatisfy({ !$0.isEdited }),
                  let remainingIndex = self.tabManager.tabs.firstIndex(where: { $0 === kept }) else { return }
            self.closeOtherTabs(keeping: remainingIndex)
        }) { return }
        guard confirmDiscardEdits(in: closing) else { return }
        let targetPath = kept.path
        for i in (0..<tabManager.tabCount).reversed() {
            if tabManager.tabs[i].path != targetPath {
                _ = tabManager.removeTab(at: i, recordClosed: true)
            }
        }
        tabManager.activeIndex = 0
        applyActiveTabToReader(restoreSavedPosition: false)
        saveWorkspaceSession(root: tabManager.activeTab?.workspaceRoot)
    }

    public func selectNextTab() {
        guard tabManager.tabCount > 1 else { return }
        switchToTab(at: tabManager.nextIndex())
    }

    public func selectPreviousTab() {
        guard tabManager.tabCount > 1 else { return }
        switchToTab(at: tabManager.prevIndex())
    }

    @objc public func reopenClosedTab(_ sender: Any?) {
        guard SettingsManager.shared.reopenClosedTabs,
              let closed = tabManager.popLastClosedTab() else { return }
        let url = URL(fileURLWithPath: closed.path)
        openFile(at: url, fromWorkspaceSidebar: closed.mode == .workspace)
        if let doc = pdfView.document, let page = doc.page(at: closed.pageIndex) {
            pdfView.go(to: page)
        }
    }

    private func saveCurrentTabViewportState(into session: TabSession) {
        if let doc = pdfView.document, let curPage = pdfView.currentPage {
            let idx = doc.index(for: curPage)
            if idx != NSNotFound && idx >= 0 {
                session.pageIndex = idx
            }
        }
        session.scaleFactor = pdfView.scaleFactor
        saveReadingPosition(for: session.path)
    }

    private func applyActiveTabToReader(restoreSavedPosition: Bool) {
        guard let active = tabManager.activeTab else { return }

        pdfSearchController.cancelAndReset()
        backHistory.removeAll()
        forwardHistory.removeAll()

        pdfView.document = active.document
        applyDefaultDisplayAndZoomSettings(to: pdfView)

        if restoreSavedPosition {
            restoreReadingPosition(for: active.path)
        } else if let page = active.document.page(at: active.pageIndex) {
            pdfView.go(to: page)
            if active.scaleFactor > 0.1 {
                pdfView.scaleFactor = active.scaleFactor
            }
        }

        isDocumentEdited = active.isEdited
        window.isDocumentEdited = active.isEdited

        workspaceController.markActiveDocument(atPath: active.mode == .workspace ? active.path : nil)
        pdfOutlineController.loadOutline(from: active.document)
        bookmarksInspectorController.reload(forPath: active.path)
        pdfPageThumbnailController.reload(for: active.document, documentPath: active.path)
        updateRightSidebarVisibility(forSegment: inspectorModeIndex)
        updateTabBarVisibility()
        updateWindowTitleAndToolbar()
    }

    private func updateTabBarVisibility() {
        tabBarView.rebuild(from: tabManager)
        let shouldShow = tabManager.tabCount >= 1
        tabBarView.isHidden = !shouldShow
        tabBarHeightConstraint.constant = shouldShow ? TabBarView.barHeight : 0.0
    }

    public func markDocumentEdited(_ edited: Bool) {
        guard let tab = tabManager.activeTab else { return }
        tab.isEdited = edited
        updateEditedState()
        if edited {
            tab.editGeneration &+= 1
            if !AnnotationsManager.isMasterProtectedPath(tab.path) {
                queuePDFSave(for: tab)
            }
        }
    }

    private func updateEditedState() {
        isDocumentEdited = tabManager.activeTab?.isEdited ?? false
        window?.isDocumentEdited = isDocumentEdited
        tabBarView?.rebuild(from: tabManager)
        updateWindowTitleAndToolbar()
    }

    // MARK: - Right Inspector Switching

    @objc private func inspectorModeClicked(_ sender: NSButton) {
        switchSidebarToIndex(sender.tag)
    }

    public func switchSidebarToIndex(_ index: Int) {
        let clamped = min(max(index, 0), 4)
        inspectorModeIndex = clamped
        for button in inspectorModeButtons {
            button.isActive = button.tag == clamped
            button.setAccessibilityValue(NSNumber(value: button.isActive))
        }
        UserDefaults.standard.set(clamped, forKey: SettingsKeys.rightSidebarMode)
        updateRightSidebarVisibility(forSegment: clamped)
    }

    private func updateRightSidebarVisibility(forSegment index: Int) {
        let modeTitle: String = {
            switch index {
            case 1: return "Outline"
            case 2: return "Search"
            case 3: return "Bookmarks"
            case 4: return "Annotations"
            default: return "Pages · \(pdfView.document?.pageCount ?? 0)"
            }
        }()
        rightSidebarModeLabel.stringValue = modeTitle

        pdfPageThumbnailController.scrollView.isHidden = (index != 0)
        pdfOutlineController.scrollView.isHidden = (index != 1) || pdfOutlineController.isEmpty
        pdfOutlineController.emptyStateView.isHidden = (index != 1) || !pdfOutlineController.isEmpty
        pdfSearchController.containerView.isHidden = (index != 2)

        if index == 1 {
            if let doc = pdfView.document, let cur = pdfView.currentPage {
                let idx = doc.index(for: cur)
                if idx != NSNotFound && idx >= 0 {
                    pdfOutlineController.syncActivePage(idx)
                }
            }
        }

        if index == 3 {
            bookmarksInspectorController.filterMode = 0
            bookmarksInspectorController.reload(forPath: tabManager.activeTab?.path)
            let empty = bookmarksInspectorController.isEmpty
            bookmarksInspectorController.scrollView.isHidden = empty
            bookmarksInspectorController.emptyStateView.isHidden = !empty
        } else if index == 4 {
            bookmarksInspectorController.filterMode = 1
            bookmarksInspectorController.reload(forPath: tabManager.activeTab?.path)
            let empty = bookmarksInspectorController.isEmpty
            bookmarksInspectorController.scrollView.isHidden = empty
            bookmarksInspectorController.emptyStateView.isHidden = !empty
        } else {
            bookmarksInspectorController.scrollView.isHidden = true
            bookmarksInspectorController.emptyStateView.isHidden = true
        }
    }

    public func refreshBookmarksView() {
        bookmarksInspectorController.reload(forPath: tabManager.activeTab?.path)
        let seg = inspectorModeIndex
        if seg == 3 || seg == 4 {
            updateRightSidebarVisibility(forSegment: seg)
        }
    }

    // MARK: - PDF Notifications, Position Persistence & External Modification

    @objc private func pdfPageChanged(_ notification: Notification) {
        guard let doc = pdfView.document, let curPage = pdfView.currentPage else { return }
        let pageIdx = doc.index(for: curPage)
        guard pageIdx != NSNotFound && pageIdx >= 0 else { return }

        if let active = tabManager.activeTab {
            if !isNavigatingHistory && active.pageIndex != pageIdx {
                backHistory.append(active.pageIndex)
                if backHistory.count > 100 { backHistory.removeFirst() }
                forwardHistory.removeAll()
            }
            active.pageIndex = pageIdx
            saveReadingPosition(for: active.path)
        }

        pdfOutlineController.syncActivePage(pageIdx)
        pdfPageThumbnailController.updateActivePageIndex(pageIdx)
        updateWindowTitleAndToolbar()
    }

    @objc private func pdfScaleChanged(_ notification: Notification) {
        tabManager.activeTab?.scaleFactor = pdfView.scaleFactor
        updateWindowTitleAndToolbar()
    }

    private func updateWindowTitleAndToolbar() {
        guard contentMode != .home else { return }
        if let active = tabManager.activeTab, let doc = pdfView.document {
            window.title = active.title
            railTitle.stringValue = active.title
            railTitle.toolTip = active.title
            let curPageIdx = pdfView.currentPage.map { doc.index(for: $0) } ?? 0
            let safeIdx = (curPageIdx == NSNotFound || curPageIdx < 0) ? 0 : curPageIdx
            window.subtitle = "Page \(safeIdx + 1) of \(doc.pageCount)"
            railPage.stringValue = "\(safeIdx + 1) / \(doc.pageCount)"
        } else {
            railTitle.stringValue = window.title.isEmpty ? "Workspace" : window.title
            railTitle.toolTip = nil
            railPage.stringValue = ""
        }
        if inspectorModeIndex == 0 {
            rightSidebarModeLabel.stringValue = "Pages · \(pdfView.document?.pageCount ?? 0)"
        }
        let pct = Int((pdfView.scaleFactor * 100.0).rounded())
        let zoom = "\(min(max(pct, 10), 800))%"
        railZoom?.title = zoom
        railZoom?.setAccessibilityValue(zoom)
    }

    private func saveReadingPosition(for rawPath: String) {
        guard SettingsManager.shared.restoreReadingPos, !rawPath.isEmpty,
              let doc = pdfView.document else { return }
        let norm = UIConstants.canonicalPath(rawPath)
        var pageIdx = 0
        if let curPage = pdfView.currentPage {
            let idx = doc.index(for: curPage)
            if idx != NSNotFound && idx >= 0 { pageIdx = idx }
        }
        let payload: [String: Any] = [
            "PageIndex": pageIdx,
            "Zoom": Double(pdfView.scaleFactor),
            "TotalPages": doc.pageCount,
            "LastReadTime": Date().timeIntervalSince1970
        ]
        UserDefaults.standard.set(payload, forKey: "PDFPos_\(norm)")
    }

    private func restoreReadingPosition(for rawPath: String) {
        guard SettingsManager.shared.restoreReadingPos, !rawPath.isEmpty,
              let doc = pdfView.document else { return }
        let norm = UIConstants.canonicalPath(rawPath)
        guard let dict = UserDefaults.standard.dictionary(forKey: "PDFPos_\(norm)") else { return }
        if let pageIdx = dict["PageIndex"] as? Int,
           pageIdx >= 0, pageIdx < doc.pageCount,
           let page = doc.page(at: pageIdx) {
            pdfView.go(to: page)
        }
        if let zoom = dict["Zoom"] as? Double, zoom >= 0.25 && zoom <= 6.0 {
            pdfView.scaleFactor = CGFloat(zoom)
        }
    }

    private func recordRecentFile(_ path: String) {
        guard SettingsManager.shared.rememberRecents else { return }
        let norm = UIConstants.canonicalPath(path)
        let defaults = UserDefaults.standard
        var list = defaults.stringArray(forKey: SettingsKeys.recentFiles) ?? []
        list.removeAll { UIConstants.canonicalPath($0) == norm }
        list.insert(path, at: 0)
        if list.count > 20 { list = Array(list.prefix(20)) }
        defaults.set(list, forKey: SettingsKeys.recentFiles)
        defaults.set(list, forKey: SettingsKeys.recentItems)
    }

    private func recordRecentWorkspace(_ path: String) {
        guard SettingsManager.shared.rememberRecents else { return }
        let norm = UIConstants.canonicalPath(path)
        let defaults = UserDefaults.standard
        var list = defaults.stringArray(forKey: SettingsKeys.recentWorkspaces) ?? []
        list.removeAll { UIConstants.canonicalPath($0) == norm }
        list.insert(path, at: 0)
        if list.count > 10 { list = Array(list.prefix(10)) }
        defaults.set(list, forKey: SettingsKeys.recentWorkspaces)
    }

    private func checkActiveDocumentExternalModification() {
        guard let active = tabManager.activeTab,
              !active.isEdited,
              !active.path.isEmpty,
              let currentMtime = TabManager.fileMtime(forPath: active.path) else {
            return
        }
        if let prevMtime = active.lastKnownMtime, currentMtime > prevMtime {
            active.lastKnownMtime = currentMtime
            if let reloaded = PDFDocument(url: URL(fileURLWithPath: active.path)) {
                let savedPage = active.pageIndex
                active.fileRevision = PDFFileRevision.read(at: URL(fileURLWithPath: active.path).resolvingSymlinksInPath())
                active.document = reloaded
                pdfView.document = reloaded
                if let page = reloaded.page(at: min(savedPage, max(0, reloaded.pageCount - 1))) {
                    pdfView.go(to: page)
                }
                AppLogger.shared.log(.pdf, "Reloaded externally modified PDF: \(active.path)")
            }
        }
    }

    private func applyDefaultDisplayAndZoomSettings(to view: PDFView) {
        let s = SettingsManager.shared
        switch s.defaultDisplayMode {
        case 0: view.displayMode = .singlePage
        case 2: view.displayMode = .twoUpContinuous
        default: view.displayMode = .singlePageContinuous
        }
        if s.defaultZoomMode == 1 {
            view.autoScales = false
            view.scaleFactor = 1.0
        } else {
            view.autoScales = true
        }
    }

    public func applyRuntimeSettings() {
        SettingsManager.shared.applySavedAppearance()
        if contentMode == .workspace {
            workspaceController.reloadCurrentWorkspace()
        }
        homeScreenController.refreshContent()
    }

    // MARK: - Window and viewport layout

    /// Both panels must fit beside the reader before AppKit expands either one.
    /// Otherwise even the fixed-split-view collapse behavior may grow the window.
    private func updateSidebarWidthLimits() {
        guard let splitViewController else { return }
        let width = splitViewController.splitView.bounds.width
        guard width > 0 else { return }
        let limit = max(UIConstants.sidebarWidthMin,
                        min(UIConstants.sidebarWidthMax, (width - UIConstants.readerCenterMinWidth - 2) / 2))
        explorerSplitItem.maximumThickness = limit
        inspectorSplitItem.maximumThickness = limit
    }

    private func initialSidebarWidth(for item: NSSplitViewItem) -> CGFloat {
        let designWidth = item === explorerSplitItem ? UIConstants.sidebarWidthDefault : UIConstants.inspectorWidthDefault
        // At compact widths, leave room to drag a divider in either direction.
        return min(designWidth, max(item.minimumThickness, item.maximumThickness - ReaderSplitView.grabInset))
    }

    private func setSidebar(_ item: NSSplitViewItem, collapsed: Bool) {
        updateSidebarWidthLimits()
        guard item.isCollapsed != collapsed else { return }
        let frame = window.frame
        if !collapsed {
            let width = splitViewController.splitView.bounds.width
            if width < UIConstants.readerCenterMinWidth + UIConstants.sidebarWidthMin * 2 + 2 {
                // On a very small display, keep the requested panel and the
                // document usable by closing the opposite panel first.
                let other = item === explorerSplitItem ? inspectorSplitItem : explorerSplitItem
                (splitViewController.splitView as? ReaderSplitView)?.setSidebarWidthConstraint(item === explorerSplitItem ? 1 : 0, visible: false)
                other?.isCollapsed = true
            }
        }
        // No window animation: the content gives up space, never the desktop.
        let split = splitViewController.splitView as? ReaderSplitView
        let isExplorer = item === explorerSplitItem
        let index = isExplorer ? 0 : 1
        if collapsed { split?.setSidebarWidthConstraint(index, visible: false) }
        item.isCollapsed = collapsed
        if !collapsed {
            split?.setInitialSidebarWidth(index, pane: item.viewController.view, width: initialSidebarWidth(for: item))
            split?.setSidebarWidthConstraint(index, visible: true)
        }
        updateInspectorToolbarItem()
        if window.frame != frame {
            window.setFrame(frame, display: false)
        }
        splitViewController.splitView.layoutSubtreeIfNeeded()
        window.invalidateCursorRects(for: splitViewController.splitView)
        if !collapsed {
            pdfView.autoScales = true
            pdfView.layoutDocumentView()
            pdfView.scaleFactor = pdfView.scaleFactorForSizeToFit
        }
    }

    public func windowDidResize(_ notification: Notification) {
        guard contentMode != .home else { return }
        updateSidebarWidthLimits()
        let width = splitViewController.splitView.bounds.width
        if width < UIConstants.readerCenterMinWidth + UIConstants.sidebarWidthMin * 2 + 2,
           !explorerSplitItem.isCollapsed && !inspectorSplitItem.isCollapsed {
            setSidebar(inspectorSplitItem, collapsed: true)
        }
    }

    public func applicationDidChangeScreenParameters(_ notification: Notification) {
        guard let window else { return }
        WindowGeometry.sanitizeWindow(window, kind: contentMode == .home ? .home : .reader)
    }

    public func windowDidChangeScreen(_ notification: Notification) {
        // Moving between displays is an explicit user action. Only constrain the
        // frame when the destination display cannot contain its current size.
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        let visible = WindowGeometry.activeVisibleFrame(for: window)
        if window.frame.width > visible.width || window.frame.height > visible.height {
            WindowGeometry.sanitizeWindow(window, kind: contentMode == .home ? .home : .reader)
        }
    }

    // MARK: - Command Palette Routing

    private func handlePaletteAction(_ action: PaletteItemAction) {
        switch action {
        case .openFile(let path):
            openFile(at: URL(fileURLWithPath: path))

        case .openFileAtPage(let path, let pageIdx):
            openFile(at: URL(fileURLWithPath: path))
            if let doc = pdfView.document, let page = doc.page(at: pageIdx) {
                pdfView.go(to: page)
            }

        case .goToPage(let pageNum):
            guard let doc = pdfView.document else { return }
            let targetIdx = min(max(pageNum - 1, 0), max(0, doc.pageCount - 1))
            if let page = doc.page(at: targetIdx) {
                pdfView.go(to: page)
            }

        case .searchInPDF(let query):
            setSidebar(inspectorSplitItem, collapsed: false)
            switchSidebarToIndex(2)
            pdfSearchController.performSearch(query)

        case .executeCommand(let cmdId):
            switch cmdId {
            case "open_pdf": openDocument(nil)
            case "open_folder": openFolder(nil)
            case "save": saveDocument(nil)
            case "save_as": saveDocumentAs(nil)
            case "export_markdown": exportNotesAndAnnotations(nil)
            case "highlight": highlightSelection(nil)
            case "underline": underlineSelection(nil)
            case "strikeout": strikeoutSelection(nil)
            case "add_note": addNoteToSelection(nil)
            case "bookmark_toggle": toggleBookmark(nil)
            case "ocr_page": ocrCurrentPage(nil)
            case "zoom_in": zoomIn(nil)
            case "zoom_out": zoomOut(nil)
            case "zoom_actual": zoomActualSize(nil)
            case "zoom_fit": zoomToFit(nil)
            case "mode_continuous": setContinuousMode(nil)
            case "mode_single": setSinglePageMode(nil)
            case "mode_twoup": setTwoUpMode(nil)
            case "toggle_left_sidebar": toggleLeftSidebar(nil)
            case "toggle_right_sidebar": toggleRightSidebar(nil)
            case "focus_mode": toggleFocusMode(nil)
            case "presentation_mode": togglePresentationMode(nil)
            case "tab_next": selectNextTab()
            case "tab_prev": selectPreviousTab()
            case "tab_reopen": reopenClosedTab(nil)
            case "tab_close": closeActiveTabOrWindow(nil)
            case "doc_info": showDocumentInfoWindow()
            case "debug_console": openDebugConsole(nil)
            case "settings": openSettings(nil)
            case "go_home": showHomeScreen(nil)
            default: break
            }
        }
    }

    // MARK: - Menu & Toolbar Actions (@objc Selectors)

    @objc public func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.pdf]
        if panel.runModal() == .OK {
            handleOpenURLs(panel.urls)
        }
    }

    @objc public func openFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            openFolder(at: url)
        }
    }

    @objc public func saveDocument(_ sender: Any?) {
        guard let tab = tabManager.activeTab else { return }
        if AnnotationsManager.isMasterProtectedPath(tab.path) {
            saveDocumentAs(sender)
        } else if tab.isEdited {
            queuePDFSave(for: tab)
        }
    }

    private func queuePDFSave(for tab: TabSession) {
        let key = ObjectIdentifier(tab)
        guard pendingPDFSaves[key] == nil else { return }
        pendingPDFSaves[key] = Task { [weak self] in
            guard let self else { return }
            defer { self.pendingPDFSaves[key] = nil }
            while tab.isEdited {
                let generation = tab.editGeneration
                let path = tab.path
                let revision = tab.fileRevision
                guard let data = tab.document.dataRepresentation() else {
                    UtilityWindows.shared.showError(title: "Save Failed", message: "PDFKit could not encode the PDF. Your edits are still open.")
                    return
                }

                do {
                    tab.fileRevision = try await Task.detached(priority: .userInitiated) {
                        try AnnotationsManager.saveOriginalPDF(data, at: path, matching: revision)
                    }.value
                    tab.lastKnownMtime = TabManager.fileMtime(forPath: path)
                    if tab.editGeneration == generation {
                        tab.isEdited = false
                        self.updateEditedState()
                    }
                } catch {
                    UtilityWindows.shared.showError(title: "Save Failed", message: error.localizedDescription)
                    return
                }
            }
        }
    }

    /// Keep a tab alive until the outstanding write has committed or reported an error.
    private func waitForPDFSaves(in tabs: [TabSession], then action: @escaping @MainActor () -> Void) -> Bool {
        let tasks = tabs.compactMap { pendingPDFSaves[ObjectIdentifier($0)] }
        guard !tasks.isEmpty else { return false }
        Task {
            for task in tasks { await task.value }
            action()
        }
        return true
    }

    private func confirmDiscardEdits(in tabs: [TabSession]) -> Bool {
        guard tabs.contains(where: \.isEdited) else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard Unsaved PDF Changes?"
        alert.informativeText = "Keep the document open to save your edits with File → Save As…"
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "Discard Changes")
        return alert.runModal() == .alertSecondButtonReturn
    }

    @objc public func saveDocumentAs(_ sender: Any?) {
        guard let active = tabManager.activeTab, let doc = pdfView.document else { return }
        if waitForPDFSaves(in: [active], then: { [weak self] in
            guard let self, self.tabManager.activeTab === active else { return }
            self.saveDocumentAs(nil)
        }) { return }
        let defaultName = URL(fileURLWithPath: active.path).lastPathComponent
        guard let destPath = AnnotationsManager.runSavePanel(defaultFilename: defaultName.isEmpty ? "Document.pdf" : defaultName) else {
            return
        }
        do {
            try AnnotationsManager.saveDocumentSafely(doc, to: destPath)
            BookmarksManager.shared.migrateBookmarks(from: active.path, to: destPath)
            active.path = destPath
            active.title = URL(fileURLWithPath: destPath).deletingPathExtension().lastPathComponent
            active.lastKnownMtime = TabManager.fileMtime(forPath: destPath)
            active.fileRevision = PDFFileRevision.read(at: URL(fileURLWithPath: destPath).resolvingSymlinksInPath())
            recordRecentFile(destPath)
            markDocumentEdited(false)
            bookmarksInspectorController.reload(forPath: destPath)
        } catch {
            UtilityWindows.shared.showError(title: "Save As Failed", message: error.localizedDescription)
        }
    }

    @objc public func exportNotesAndAnnotations(_ sender: Any?) {
        guard let active = tabManager.activeTab, let doc = pdfView.document else { return }
        let annots = AnnotationsManager.getDocumentAnnotations(in: doc)
        let md = BookmarksManager.shared.exportNotesAndAnnotationsMarkdown(
            pdfPath: active.path,
            title: active.title,
            annotations: annots
        )

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(active.title)-Notes.md"
        if panel.runModal() == .OK, let url = panel.url {
            if AnnotationsManager.isMasterProtectedPath(url.path) {
                UtilityWindows.shared.showError(title: "Protected Directory", message: "Cannot export files inside /Documents/MASTER.")
                return
            }
            try? md.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    @objc public func highlightSelection(_ sender: Any?) {
        if AnnotationsManager.addAnnotationToSelection(in: pdfView, type: .highlight) {
            markDocumentEdited(true)
            refreshBookmarksView()
        }
    }

    @objc public func underlineSelection(_ sender: Any?) {
        if AnnotationsManager.addAnnotationToSelection(in: pdfView, type: .underline) {
            markDocumentEdited(true)
            refreshBookmarksView()
        }
    }

    @objc public func strikeoutSelection(_ sender: Any?) {
        if AnnotationsManager.addAnnotationToSelection(in: pdfView, type: .strikeout) {
            markDocumentEdited(true)
            refreshBookmarksView()
        }
    }

    @objc public func addNoteToSelection(_ sender: Any?) {
        if AnnotationsManager.addAnnotationToSelection(in: pdfView, type: .textNote, noteText: "Note") {
            markDocumentEdited(true)
            refreshBookmarksView()
        }
    }

    @objc public func toggleBookmark(_ sender: Any?) {
        guard let active = tabManager.activeTab,
              let doc = pdfView.document,
              let curPage = pdfView.currentPage else { return }
        let pageIdx = doc.index(for: curPage)
        guard pageIdx != NSNotFound && pageIdx >= 0 else { return }

        let snippet = (curPage.string ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isNewline)
            .first
            .map { String($0.prefix(48)) } ?? "Page \(pageIdx + 1)"

        let defaultLabel = snippet.isEmpty ? "Page \(pageIdx + 1)" : snippet
        _ = BookmarksManager.shared.toggleBookmark(pdfPath: active.path, pageIndex: pageIdx, defaultLabel: defaultLabel)
        refreshBookmarksView()
    }

    @objc public func ocrCurrentPage(_ sender: Any?) {
        guard let doc = pdfView.document, let page = pdfView.currentPage else { return }
        let pageIdx = max(0, doc.index(for: page))
        let token = OCRCancellationToken()
        OCRService.shared.showRunningHUD(forPage: pageIdx, token: token)

        nonisolated(unsafe) let unsafePage = page
        Task.detached(priority: .userInitiated) {
            do {
                let res = try OCRService.recognizeText(on: unsafePage, pageIndex: pageIdx, token: token)
                await MainActor.run {
                    if !token.isCancelled {
                        OCRService.shared.showResultPanel(result: res)
                    }
                }
            } catch {
                await MainActor.run {
                    OCRService.shared.dismissRunningHUD()
                    if !token.isCancelled {
                        UtilityWindows.shared.showError(title: "Vision OCR Failed", message: error.localizedDescription)
                    }
                }
            }
        }
    }

    @objc public func quickOpen(_ sender: Any?) {
        if contentMode == .workspace, let root = workspaceController.rootNode?.path {
            refreshPaletteWorkspaceFiles(root: root)
        }
        commandPaletteController.present(prefill: "")
    }

    @objc public func commandPalette(_ sender: Any?) {
        commandPaletteController.present(prefill: ">")
    }

    @objc public func goToPagePrompt(_ sender: Any?) {
        commandPaletteController.present(prefill: "p:")
    }

    @objc public func findInDocument(_ sender: Any?) {
        guard contentMode != .home else { return }
        setSidebar(inspectorSplitItem, collapsed: false)
        switchSidebarToIndex(2)
        window.makeFirstResponder(pdfSearchController.searchField)
    }

    @objc public func zoomIn(_ sender: Any?) {
        pdfView.zoomIn(sender)
    }

    @objc public func zoomOut(_ sender: Any?) {
        pdfView.zoomOut(sender)
    }

    @objc public func zoomActualSize(_ sender: Any?) {
        pdfView.autoScales = false
        pdfView.scaleFactor = 1.0
    }

    @objc public func zoomToFit(_ sender: Any?) {
        pdfView.autoScales = true
    }

    @objc public func setContinuousMode(_ sender: Any?) {
        pdfView.displayMode = .singlePageContinuous
    }

    @objc public func setSinglePageMode(_ sender: Any?) {
        pdfView.displayMode = .singlePage
    }

    @objc public func setTwoUpMode(_ sender: Any?) {
        pdfView.displayMode = .twoUpContinuous
    }

    @objc public func toggleLeftSidebar(_ sender: Any?) {
        if contentMode == .home {
            homeScreenController.toggleSidebar()
            return
        }
        setSidebar(explorerSplitItem, collapsed: !explorerSplitItem.isCollapsed)
    }

    @objc public func toggleRightSidebar(_ sender: Any?) {
        guard contentMode != .home else { return }
        setSidebar(inspectorSplitItem, collapsed: !inspectorSplitItem.isCollapsed)
    }

    @objc public func toggleFocusMode(_ sender: Any?) {
        guard contentMode != .home else { return }
        if !isFocusModeActive {
            savedLeftCollapsedBeforeFocus = explorerSplitItem.isCollapsed
            savedRightCollapsedBeforeFocus = inspectorSplitItem.isCollapsed
            setSidebar(explorerSplitItem, collapsed: true)
            setSidebar(inspectorSplitItem, collapsed: true)
            isFocusModeActive = true
        } else {
            setSidebar(explorerSplitItem, collapsed: contentMode == .standaloneDocument || savedLeftCollapsedBeforeFocus)
            setSidebar(inspectorSplitItem, collapsed: savedRightCollapsedBeforeFocus)
            isFocusModeActive = false
        }
    }

    @objc public func togglePresentationMode(_ sender: Any?) {
        guard contentMode != .home else { return }
        if !isPresentationModeActive {
            savedLeftCollapsedBeforeFocus = explorerSplitItem.isCollapsed
            savedRightCollapsedBeforeFocus = inspectorSplitItem.isCollapsed
            setSidebar(explorerSplitItem, collapsed: true)
            setSidebar(inspectorSplitItem, collapsed: true)
            setReaderRailVisible(false)
            tabBarView.isHidden = true
            tabBarHeightConstraint.constant = 0.0
            isPresentationModeActive = true
        } else {
            setSidebar(explorerSplitItem, collapsed: contentMode == .standaloneDocument || savedLeftCollapsedBeforeFocus)
            setSidebar(inspectorSplitItem, collapsed: savedRightCollapsedBeforeFocus)
            setReaderRailVisible(true)
            updateTabBarVisibility()
            isPresentationModeActive = false
        }
    }

    @objc public func navigateBack(_ sender: Any?) {
        guard let doc = pdfView.document, let targetIdx = backHistory.popLast() else { return }
        if let cur = pdfView.currentPage {
            let curIdx = doc.index(for: cur)
            if curIdx != NSNotFound && curIdx >= 0 {
                forwardHistory.append(curIdx)
            }
        }
        isNavigatingHistory = true
        if let page = doc.page(at: targetIdx) {
            pdfView.go(to: page)
        }
        isNavigatingHistory = false
    }

    @objc public func navigateForward(_ sender: Any?) {
        guard let doc = pdfView.document, let targetIdx = forwardHistory.popLast() else { return }
        if let cur = pdfView.currentPage {
            let curIdx = doc.index(for: cur)
            if curIdx != NSNotFound && curIdx >= 0 {
                backHistory.append(curIdx)
            }
        }
        isNavigatingHistory = true
        if let page = doc.page(at: targetIdx) {
            pdfView.go(to: page)
        }
        isNavigatingHistory = false
    }

    @objc public func closeActiveTabOrWindow(_ sender: Any?) {
        if contentMode != .home && tabManager.tabCount > 0 {
            closeTab(at: tabManager.activeIndex)
        } else {
            window.performClose(sender)
        }
    }

    public func showDocumentInfoWindow() {
        let path = tabManager.activeTab?.path ?? ""
        UtilityWindows.shared.showDocumentInfo(for: pdfView.document, filePath: path)
    }

    @objc public func closeDocumentInfoWindow(_ sender: Any?) {
        UtilityWindows.shared.closeDocumentInfo()
    }

    @objc public func openDebugConsole(_ sender: Any?) {
        DebugConsoleController.shared.showWindow()
    }

    @objc public func openSettings(_ sender: Any?) {
        SettingsWindowController.shared.showWindow()
    }

    @objc private func menuSelectNextTab(_ sender: Any?) {
        selectNextTab()
    }

    @objc private func menuSelectPrevTab(_ sender: Any?) {
        selectPreviousTab()
    }

    @objc private func menuShowDocInfo(_ sender: Any?) {
        showDocumentInfoWindow()
    }

    // MARK: - Native Menu Bar Construction

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        // 1. Application Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Iridescence PDF Reader")
        appMenu.addItem(withTitle: "About Iridescence PDF Reader", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let prefsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings(_:)), keyEquivalent: ",")
        prefsItem.target = self
        appMenu.addItem(prefsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Iridescence PDF Reader", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Iridescence PDF Reader", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // 2. File Menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        let openItem = NSMenuItem(title: "Open PDF…", action: #selector(openDocument(_:)), keyEquivalent: "o")
        openItem.target = self
        fileMenu.addItem(openItem)

        let openFolderItem = NSMenuItem(title: "Open Workspace Folder…", action: #selector(openFolder(_:)), keyEquivalent: "O")
        openFolderItem.keyEquivalentModifierMask = [.command, .shift]
        openFolderItem.target = self
        fileMenu.addItem(openFolderItem)

        fileMenu.addItem(.separator())

        let saveItem = NSMenuItem(title: "Save", action: #selector(saveDocument(_:)), keyEquivalent: "s")
        saveItem.target = self
        fileMenu.addItem(saveItem)

        let saveAsItem = NSMenuItem(title: "Save As…", action: #selector(saveDocumentAs(_:)), keyEquivalent: "S")
        saveAsItem.keyEquivalentModifierMask = [.command, .shift]
        saveAsItem.target = self
        fileMenu.addItem(saveAsItem)

        let exportMDItem = NSMenuItem(title: "Export Notes & Annotations…", action: #selector(exportNotesAndAnnotations(_:)), keyEquivalent: "E")
        exportMDItem.keyEquivalentModifierMask = [.command, .shift]
        exportMDItem.target = self
        fileMenu.addItem(exportMDItem)

        fileMenu.addItem(.separator())

        let reopenTabItem = NSMenuItem(title: "Reopen Closed Tab", action: #selector(reopenClosedTab(_:)), keyEquivalent: "T")
        reopenTabItem.keyEquivalentModifierMask = [.command, .shift]
        reopenTabItem.target = self
        fileMenu.addItem(reopenTabItem)

        let closeItem = NSMenuItem(title: "Close Tab / Window", action: #selector(closeActiveTabOrWindow(_:)), keyEquivalent: "w")
        closeItem.target = self
        fileMenu.addItem(closeItem)

        let infoItem = NSMenuItem(title: "Get Info", action: #selector(menuShowDocInfo(_:)), keyEquivalent: "i")
        infoItem.target = self
        fileMenu.addItem(infoItem)

        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // 3. Edit Menu
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())

        let findItem = NSMenuItem(title: "Find in Document…", action: #selector(findInDocument(_:)), keyEquivalent: "f")
        findItem.target = self
        editMenu.addItem(findItem)

        let quickOpenItem = NSMenuItem(title: "Quick Open…", action: #selector(quickOpen(_:)), keyEquivalent: "p")
        quickOpenItem.target = self
        editMenu.addItem(quickOpenItem)

        let cmdPaletteItem = NSMenuItem(title: "Command Palette…", action: #selector(commandPalette(_:)), keyEquivalent: "P")
        cmdPaletteItem.keyEquivalentModifierMask = [.command, .shift]
        cmdPaletteItem.target = self
        editMenu.addItem(cmdPaletteItem)

        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // 4. Tools & Markup Menu
        let toolsMenuItem = NSMenuItem()
        let toolsMenu = NSMenu(title: "Tools")

        let hlItem = NSMenuItem(title: "Highlight Selection", action: #selector(highlightSelection(_:)), keyEquivalent: "h")
        hlItem.keyEquivalentModifierMask = [.command, .control]
        hlItem.target = self
        toolsMenu.addItem(hlItem)

        let ulItem = NSMenuItem(title: "Underline Selection", action: #selector(underlineSelection(_:)), keyEquivalent: "u")
        ulItem.keyEquivalentModifierMask = [.command, .control]
        ulItem.target = self
        toolsMenu.addItem(ulItem)

        let soItem = NSMenuItem(title: "Strikeout Selection", action: #selector(strikeoutSelection(_:)), keyEquivalent: "s")
        soItem.keyEquivalentModifierMask = [.command, .control]
        soItem.target = self
        toolsMenu.addItem(soItem)

        let noteItem = NSMenuItem(title: "Add Note to Selection", action: #selector(addNoteToSelection(_:)), keyEquivalent: "n")
        noteItem.keyEquivalentModifierMask = [.command, .control]
        noteItem.target = self
        toolsMenu.addItem(noteItem)

        toolsMenu.addItem(.separator())

        let bmItem = NSMenuItem(title: "Toggle Bookmark", action: #selector(toggleBookmark(_:)), keyEquivalent: "d")
        bmItem.target = self
        toolsMenu.addItem(bmItem)

        let ocrItem = NSMenuItem(title: "OCR Current Page (Apple Vision)", action: #selector(ocrCurrentPage(_:)), keyEquivalent: "O")
        ocrItem.keyEquivalentModifierMask = [.command, .shift]
        ocrItem.target = self
        toolsMenu.addItem(ocrItem)

        toolsMenuItem.submenu = toolsMenu
        mainMenu.addItem(toolsMenuItem)

        // 5. View Menu
        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")

        let homeItem = NSMenuItem(title: "Home Screen", action: #selector(showHomeScreen(_:)), keyEquivalent: "H")
        homeItem.keyEquivalentModifierMask = [.command, .shift]
        homeItem.target = self
        viewMenu.addItem(homeItem)

        let goPageItem = NSMenuItem(title: "Go to Page…", action: #selector(goToPagePrompt(_:)), keyEquivalent: "g")
        goPageItem.keyEquivalentModifierMask = [.command, .option]
        goPageItem.target = self
        viewMenu.addItem(goPageItem)
        viewMenu.addItem(withTitle: "Back in Reading History", action: #selector(navigateBack(_:)), keyEquivalent: "").target = self
        viewMenu.addItem(withTitle: "Forward in Reading History", action: #selector(navigateForward(_:)), keyEquivalent: "").target = self

        viewMenu.addItem(.separator())

        let zIn = NSMenuItem(title: "Zoom In", action: #selector(zoomIn(_:)), keyEquivalent: "+")
        zIn.target = self
        viewMenu.addItem(zIn)

        let zOut = NSMenuItem(title: "Zoom Out", action: #selector(zoomOut(_:)), keyEquivalent: "-")
        zOut.target = self
        viewMenu.addItem(zOut)

        let zActual = NSMenuItem(title: "Actual Size", action: #selector(zoomActualSize(_:)), keyEquivalent: "0")
        zActual.target = self
        viewMenu.addItem(zActual)

        let zFit = NSMenuItem(title: "Zoom to Fit", action: #selector(zoomToFit(_:)), keyEquivalent: "9")
        zFit.target = self
        viewMenu.addItem(zFit)

        viewMenu.addItem(.separator())

        let leftSb = NSMenuItem(title: "Toggle Left Sidebar", action: #selector(toggleLeftSidebar(_:)), keyEquivalent: "b")
        leftSb.target = self
        viewMenu.addItem(leftSb)

        let rightSb = NSMenuItem(title: "Toggle Right Inspector", action: #selector(toggleRightSidebar(_:)), keyEquivalent: "b")
        rightSb.keyEquivalentModifierMask = [.command, .option]
        rightSb.target = self
        viewMenu.addItem(rightSb)

        let focusItem = NSMenuItem(title: "Toggle Focus Mode", action: #selector(toggleFocusMode(_:)), keyEquivalent: "F")
        focusItem.keyEquivalentModifierMask = [.command, .shift]
        focusItem.target = self
        viewMenu.addItem(focusItem)

        let presItem = NSMenuItem(title: "Toggle Presentation Mode", action: #selector(togglePresentationMode(_:)), keyEquivalent: "f")
        presItem.keyEquivalentModifierMask = [.command, .control]
        presItem.target = self
        viewMenu.addItem(presItem)

        viewMenu.addItem(.separator())

        let nextTab = NSMenuItem(title: "Show Next Tab", action: #selector(menuSelectNextTab(_:)), keyEquivalent: "\t")
        nextTab.keyEquivalentModifierMask = [.control]
        nextTab.target = self
        viewMenu.addItem(nextTab)

        let prevTab = NSMenuItem(title: "Show Previous Tab", action: #selector(menuSelectPrevTab(_:)), keyEquivalent: "\t")
        prevTab.keyEquivalentModifierMask = [.control, .shift]
        prevTab.target = self
        viewMenu.addItem(prevTab)

        viewMenu.addItem(.separator())

        let dbgItem = NSMenuItem(title: "Live Debug Console", action: #selector(openDebugConsole(_:)), keyEquivalent: "l")
        dbgItem.keyEquivalentModifierMask = [.command, .option]
        dbgItem.target = self
        viewMenu.addItem(dbgItem)

        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        NSApp.mainMenu = mainMenu
    }
}
