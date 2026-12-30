import AppKit
import Foundation
import PDFKit
import UniformTypeIdentifiers
#if canImport(IridescenceNativeCore)
import IridescenceNativeCore
#endif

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

    override func drawDivider(in rect: NSRect) {
        ReaderAppearance.hairline.setFill()
        NSRect(x: rect.minX, y: rect.minY, width: max(1, rect.width), height: rect.height).fill()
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

/// Only local PDF file URLs with a bounded, numeric page fragment are accepted.
struct ReaderOpenRequest {
    let fileURL: URL
    let pageIndex: Int
    let requiresConfirmation: Bool

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil, components.port == nil else { return nil }
        let fileURL: URL
        let digits: Substring
        if url.isFileURL {
            guard components.query == nil, components.host == nil || components.host == "" || components.host == "localhost",
                  let fragment = components.fragment, fragment.hasPrefix("page=") else { return nil }
            digits = fragment.dropFirst(5)
            var clean = components
            clean.fragment = nil
            guard let local = clean.url, local.isFileURL else { return nil }
            fileURL = local
            requiresConfirmation = true
        } else {
            guard components.scheme == "iridescence-reader"
                    || components.scheme == "iridescence-reader-extreme"
                    || components.scheme == "iridescence-reader-extreme2",
                  components.host == "open",
                  components.path.isEmpty || components.path == "/", components.fragment == nil,
                  let items = components.queryItems, items.count == 2,
                  let pathItem = items.first(where: { $0.name == "path" }), let path = pathItem.value,
                  let pageItem = items.first(where: { $0.name == "page" }), let page = pageItem.value,
                  path.hasPrefix("/"), !path.contains("\0"), path.utf8.count <= 4096 else { return nil }
            fileURL = URL(fileURLWithPath: path).standardizedFileURL
            digits = Substring(page)
            requiresConfirmation = true
        }
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let page = Int(digits), (1...25_000).contains(page), fileURL.pathExtension.lowercased() == "pdf" else { return nil }
        self.fileURL = fileURL
        self.pageIndex = page - 1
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
        sender.draggingSource == nil && sender.draggingSourceOperationMask.contains(.copy) ? .copy : []
    }

    @objc public func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard draggingEntered(sender) == .copy else { return false }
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
public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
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
    private var indexedWorkspaceRoot: String?
    private var indexingWorkspaceRoot: String?
    private var workspaceIndexTask: Task<Void, Never>?
    private var indexingGeneration = UUID()
    public private(set) var pdfOutlineController: PDFOutlineController!
    public private(set) var pdfSearchController: PDFSearchController!
    public private(set) var bookmarksInspectorController: BookmarksInspectorController!
    private(set) var loadedPalette: CommandPaletteController?
    public var commandPaletteController: CommandPaletteController {
        if let loadedPalette { return loadedPalette }
        let palette = makeCommandPalette()
        loadedPalette = palette
        return palette
    }

    public private(set) var pdfView: PDFView!
    public private(set) var pdfPageThumbnailController: PDFPageThumbnailController!
    public private(set) var tabBarView: TabBarView!
    public private(set) var tabBarHeightConstraint: NSLayoutConstraint!
    public private(set) var rightSidebarModeLabel: NSTextField!
    private(set) var inspectorModeIndex = 0
    private var inspectorModeButtons: [ReaderChromeButton] = []
    private let railTitle = NSTextField(labelWithString: "")
    private let railPage = NSTextField(labelWithString: "")
    private var railZoom: ReaderRailControl?
    private weak var railExplorer: ReaderRailControl?
    private weak var railInspector: ReaderRailControl?
    private weak var railTabs: ReaderRailControl?
    private weak var railPreviousPage: ReaderRailControl?
    private weak var railNextPage: ReaderRailControl?
    // The unified titlebar places the native window controls 26 pt from the top.
    private static let readerRailHeight: CGFloat = 52
    private(set) lazy var readerRail = makeReaderRail()
    private let readerRailSeam = ReaderHairline(vertical: false, flushToTop: true)
    private lazy var readerRoot = makeReaderRoot()
    private(set) lazy var homeRail = makeHomeRail()
    private lazy var homeRoot = makeRoot(split: homeScreenController.viewController, rail: homeRail,
                                         seam: ReaderHairline(vertical: false, flushToTop: true))
    private weak var homeSidebarButton: ReaderRailControl?

    public let tabManager = TabManager()
    public private(set) var contentMode: AppContentMode = .home
    public private(set) var isDocumentEdited: Bool = false
    public private(set) var isFocusModeActive: Bool = false
    public private(set) var isPresentationModeActive: Bool = false

    private var savedLeftCollapsedBeforeFocus = false
    private var savedRightCollapsedBeforeFocus = false
    private var regionPicker: RegionPicker?
    private var folderNavigation: Task<Void, Never>?
    private var backHistory: [Int] = []
    private var forwardHistory: [Int] = []
    private var isNavigatingHistory = false
    private var pendingOpenURLs: [URL] = []
    private var pendingPDFSaves: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var lastSavedReadingPositions: [String: (page: Int, zoomPct: Int)] = [:]
    private var cachedOpenPanel: NSOpenPanel?
    private var isPresentingOpenPanel = false
    private var openPanelPrewarmTask: Task<Void, Never>?
    private var lastAppliedShowHiddenFiles = SettingsManager.shared.showHiddenFiles

    public override init() {
        super.init()
    }

    deinit {
        memoryPressureSource?.cancel()
        workspaceIndexTask?.cancel()
        openPanelPrewarmTask?.cancel()
    }

    // MARK: - NSApplicationDelegate Lifecycle

    public func applicationDidFinishLaunching(_ notification: Notification) {
        AppLogger.shared.log(.ui, "Iridescence PDF Reader (Native Swift) launching")
        SettingsManager.shared.registerDefaults()
        SettingsManager.shared.applySavedAppearance()

        buildMainMenu()
        buildMainWindowAndViews()
        configureCallbacks()

        if VisualQAHarness.isProbe {
            Task { await VisualQAHarness.probe(self) }
            return
        }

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

        // Trigger automated Visual QA or launch benchmark suites when environment variables are present
        let env = ProcessInfo.processInfo.environment
        if env["IRIDESCENCE_LAUNCH_BENCH_EXIT"] != nil {
            DispatchQueue.main.async {
                exit(0)
            }
            return
        }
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
        } else {
            SoftwareUpdateManager.shared.startIfConfigured()
            scheduleOpenPanelPrewarmIfInteractive()
        }
    }

    private func scheduleOpenPanelPrewarmIfInteractive() {
        guard cachedOpenPanel == nil,
              contentMode == .home,
              NSApp.activationPolicy() == .regular else { return }
        openPanelPrewarmTask?.cancel()
        openPanelPrewarmTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled,
                  let self,
                  self.cachedOpenPanel == nil,
                  self.contentMode == .home,
                  !self.isPresentingOpenPanel else { return }
            self.cachedOpenPanel = NSOpenPanel()
            self.openPanelPrewarmTask = nil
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
            if contentMode == .workspace { updateWorkspaceIndex(rootPath: workspaceController.rootNode?.path) }
            window?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    public func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        updateWorkspaceIndex(rootPath: nil)
        pdfSearchController.cancelAndReset()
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
        // The standard-height toolbar positions the native window controls on the rail.
        window.toolbarStyle = .unified
        window.toolbar = NSToolbar(identifier: "IridescenceWindowChrome")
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
        // The reader owns the rail and pane headers. Specialized sidebars can
        // inset their content independently on macOS, offsetting those headers.
        explorerSplitItem = NSSplitViewItem(viewController: leftVC)
        explorerSplitItem.canCollapse = true
        explorerSplitItem.canCollapseFromWindowResize = true
        explorerSplitItem.isSpringLoaded = true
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

        pdfView = ReaderPDFView(frame: NSRect(x: 0, y: 0, width: 780, height: 700))
        (pdfView as? ReaderPDFView)?.actions = self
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

        // Collapse the space reserved for tabs, not the controls within the hidden bar.
        tabBarHeightConstraint = pageInset.topAnchor.constraint(equalTo: centerEffect.topAnchor)
        NSLayoutConstraint.activate([
            tabBarView.topAnchor.constraint(equalTo: centerEffect.topAnchor),
            tabBarView.leadingAnchor.constraint(equalTo: centerEffect.leadingAnchor),
            tabBarView.trailingAnchor.constraint(equalTo: centerEffect.trailingAnchor),
            tabBarHeightConstraint,

            tabBarView.heightAnchor.constraint(equalToConstant: TabBarView.barHeight),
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
            let button = chromeButton(definition.0, definition.1, #selector(inspectorModeClicked(_:)),
                                      height: ReaderAppearance.paneControlHeight)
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

        let rightSeparator = ReaderHairline(vertical: false)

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
            segHeaderWrapper.heightAnchor.constraint(equalToConstant: ReaderAppearance.paneHeaderHeight),

            rightSeparator.bottomAnchor.constraint(equalTo: segHeaderWrapper.bottomAnchor),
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
            rightContainer.topAnchor.constraint(equalTo: rightEffect.topAnchor),
            rightContainer.leadingAnchor.constraint(equalTo: rightEffect.leadingAnchor),
            rightContainer.trailingAnchor.constraint(equalTo: rightEffect.trailingAnchor),
            rightContainer.bottomAnchor.constraint(equalTo: rightEffect.bottomAnchor)
        ])

        let rightVC = NSViewController()
        rightVC.view = rightEffect
        inspectorSplitItem = NSSplitViewItem(viewController: rightVC)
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
        for pane in [explorerSplitItem, readerSplitItem, inspectorSplitItem] {
            pane?.titlebarSeparatorStyle = .none
            pane?.automaticallyAdjustsSafeAreaInsets = false
        }
        splitViewController.addSplitViewItem(explorerSplitItem)
        splitViewController.addSplitViewItem(readerSplitItem)
        splitViewController.addSplitViewItem(inspectorSplitItem)

        // Restore saved right sidebar segment
        let savedRightMode = min(max(UserDefaults.standard.integer(forKey: SettingsKeys.rightSidebarMode), 0), 4)
        switchSidebarToIndex(savedRightMode)

        // 4. Home Screen
        homeScreenController = HomeScreenController()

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
        displayHome(refresh: false)
        WindowGeometry.sanitizeWindow(window, kind: .home)
        if !VisualQAHarness.isProbe { window.makeKeyAndOrderFront(nil) }

        if memoryPressureSource == nil {
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
            source.setEventHandler { [weak self, weak source] in
                guard let self else { return }
                let evicted = self.tabManager.evictInactiveCleanDocuments(keepingActive: true, protecting: self.pdfView.document)
                self.pdfPageThumbnailController.clearCache()
                OCRService.releaseScratchBuffer()
                #if canImport(IridescenceNativeCore)
                DispatchQueue.global(qos: .utility).async { ir_malloc_pressure_relief() }
                #endif
                if source?.data.contains(.critical) == true, !self.isPresentingOpenPanel {
                    self.openPanelPrewarmTask?.cancel()
                    self.openPanelPrewarmTask = nil
                    self.cachedOpenPanel = nil
                }
                if evicted > 0 {
                    AppLogger.shared.log(.pdf, "Memory pressure: evicted \(evicted) inactive clean tab document(s)")
                }
            }
            source.resume()
            memoryPressureSource = source
        }
    }

    func configureCallbacks() {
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

        workspaceController.onToggleWorkspaceFavorite = { [weak self] path in
            self?.homeScreenController.toggleFavorite(forPath: path, isWorkspace: true)
        }
        workspaceController.onRequestICloudDownload = { [weak self] _ in
            self?.folderNavigation?.cancel()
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
            guard let self, let indexing = self.indexingWorkspaceRoot else { return false }
            return indexing == self.workspaceController.rootNode?.path
        }
        pdfSearchController.onOpenSearchResult = { [weak self] path, page in
            guard let self else { return }
            let query = self.pdfSearchController.searchField.stringValue
            self.openFile(at: URL(fileURLWithPath: path), fromWorkspaceSidebar: true, pageIndex: page)
            self.pdfSearchController.performSearch(query)
            _ = self.pdfSearchController.highlightMatch(query, onPage: page)
        }

        ICloudDownloadManager.shared.onAutoOpenReady = { [weak self] verifiedURL in
            guard let self = self else { return }
            self.openFile(at: verifiedURL, fromWorkspaceSidebar: self.contentMode == .workspace)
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
        tabBarView.onCloseAllTabs = { [weak self] in self?.closeAllTabs() }
        tabBarView.onNewTab = { [weak self] in
            self?.openDocument(nil)
        }

        SettingsWindowController.shared.onSettingsChanged = { [weak self] in
            self?.applyRuntimeSettings()
        }
        SettingsWindowController.shared.onIndexingChanged = { [weak self] in
            guard let self else { return }
            let root = self.contentMode == .workspace ? self.workspaceController.rootNode?.path : nil
            self.updateWorkspaceIndex(rootPath: root, reload: true)
        }
        SettingsWindowController.shared.activeWorkspaceRootProvider = { [weak self] in
            guard let self, self.contentMode == .workspace else { return nil }
            return self.workspaceController.rootNode?.path
        }
        SettingsWindowController.shared.onRebuildIndexRequested = { [weak self] in
            self?.rebuildWorkspaceIndex()
        }
        SettingsWindowController.shared.onCancelIndexRequested = { [weak self] in
            self?.cancelWorkspaceIndexing()
        }
        SettingsWindowController.shared.onClearIndexCacheRequested = { [weak self] in
            self?.clearWorkspaceIndexCache()
        }

    }

    private func makeCommandPalette() -> CommandPaletteController {
        let palette = CommandPaletteController()
        palette.workspaceFilesProvider = { [weak self] in
            self?.paletteWorkspaceFiles ?? []
        }
        palette.workspaceRootProvider = { [weak self] in
            guard let self, self.contentMode == .workspace else { return nil }
            return self.workspaceController.rootNode?.path
        }
        palette.recentFilesProvider = {
            UserDefaults.standard.stringArray(forKey: SettingsKeys.recentFiles) ?? []
        }
        palette.outlineEntriesProvider = { [weak self] in
            self?.pdfOutlineController.flattenedEntries() ?? []
        }
        palette.currentDocumentBookmarksProvider = { [weak self] in
            guard let activePath = self?.tabManager.activeTab?.path, !activePath.isEmpty else {
                return BookmarksManager.shared.loadAllBookmarks()
            }
            return BookmarksManager.shared.getBookmarks(forDocument: activePath)
        }
        palette.onTriggerAction = { [weak self] action in
            self?.handlePaletteAction(action)
        }

        return palette
    }

    private func makeHomeRail() -> NSView {
        let rail = makeRailSurface()
        let sidebar = railButton("sidebar.left", "Toggle Library (⌘B)", #selector(toggleLeftSidebar(_:)), round: true)
        sidebar.setAccessibilityIdentifier("home.rail.sidebar")
        sidebar.setAccessibilityRole(.checkBox)
        homeSidebarButton = sidebar

        let title = NSTextField(labelWithString: "Iridescence PDF Reader")
        title.setAccessibilityIdentifier("home.rail.title")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let search = homeScreenController.filterField
        search.translatesAutoresizingMaskIntoConstraints = false
        search.setAccessibilityIdentifier("home.rail.search")
        search.widthAnchor.constraint(equalToConstant: 214).isActive = true
        let settings = railButton("slider.horizontal.3", "Open Settings (⌘,)", #selector(openSettings(_:)), round: true)
        settings.setAccessibilityIdentifier("home.rail.settings")
        let leading = NSStackView(views: [sidebar, title])
        let trailing = NSStackView(views: [search, settings])
        for group in [leading, trailing] {
            group.alignment = .centerY
            group.spacing = 12
            group.translatesAutoresizingMaskIntoConstraints = false
            rail.addSubview(group)
        }
        NSLayoutConstraint.activate([
            leading.leadingAnchor.constraint(equalTo: rail.leadingAnchor, constant: 89),
            leading.centerYAnchor.constraint(equalTo: rail.centerYAnchor),
            leading.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -12),
            trailing.centerYAnchor.constraint(equalTo: rail.centerYAnchor),
            trailing.trailingAnchor.constraint(equalTo: rail.trailingAnchor, constant: -12)
        ])
        return rail
    }

    private func makeRailSurface() -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: window.frame.width, height: Self.readerRailHeight))
        ReaderAppearance.applyPanelBackground(to: view, color: ReaderAppearance.railSurface)
        return view
    }

    private func chromeButton(_ symbol: String, _ label: String, _ action: Selector, height: CGFloat = 24) -> ReaderChromeButton {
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
        button.heightAnchor.constraint(equalToConstant: height).isActive = true
        return button
    }

    private func railButton(_ symbol: String?, _ label: String, _ action: Selector,
                            width: CGFloat? = nil, round: Bool = false) -> ReaderRailControl {
        let button = ReaderRailControl()
        button.isRound = round
        let controlWidth = width ?? (round ? 38 : 36)
        if let symbol {
            let openSymbol: String?
            switch symbol {
            case "sidebar.left": openSymbol = "rectangle.lefthalf.inset.filled"
            case "sidebar.right": openSymbol = "rectangle.righthalf.inset.filled"
            default: openSymbol = nil
            }
            // Balance the apparent size of the denser glyphs on the same axis.
            let pointSize: CGFloat
            switch symbol {
            case "sidebar.left", "sidebar.right": pointSize = 13.65
            case "house", "pencil": pointSize = 12.35
            default: pointSize = 13
            }
            let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
            button.symbol = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
            if let openSymbol {
                button.sidebarOpenSymbol = NSImage(systemSymbolName: openSymbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(configuration)
            }
        }
        button.target = self
        button.action = action
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: controlWidth).isActive = true
        button.heightAnchor.constraint(equalToConstant: round ? controlWidth : 34).isActive = true
        return button
    }

    private func makeReaderRail() -> NSView {
        let view = makeRailSurface()

        func icon(_ symbol: String?, _ name: String, _ label: String, _ action: Selector,
                  width: CGFloat? = nil, round: Bool = false) -> ReaderRailControl {
            let button = railButton(symbol, label, action, width: width, round: round)
            button.setAccessibilityIdentifier("reader.rail.\(name)")
            return button
        }

        func divider() -> NSView {
            let line = ReaderHairline(vertical: true)
            line.widthAnchor.constraint(equalToConstant: 1).isActive = true
            line.heightAnchor.constraint(equalToConstant: 16).isActive = true
            return line
        }

        func group(_ children: [NSView]) -> ReaderRailGroup {
            let group = ReaderRailGroup(views: children)
            group.orientation = .horizontal
            group.alignment = .centerY
            group.spacing = 2
            group.edgeInsets = NSEdgeInsets(top: 2, left: 3, bottom: 2, right: 3)
            group.heightAnchor.constraint(equalToConstant: 38).isActive = true
            return group
        }

        let explorer = icon("sidebar.left", "explorer", "Explorer", #selector(toggleLeftSidebar(_:)), round: true)
        explorer.setAccessibilityRole(.checkBox)
        railExplorer = explorer
        let home = icon("house", "home", "Library Home (⇧⌘H)", #selector(showHomeScreen(_:)))

        let previous = icon("chevron.left", "previous", "Previous Page", #selector(previousRailPage(_:)))
        let next = icon("chevron.right", "next", "Next Page", #selector(nextRailPage(_:)))
        railPreviousPage = previous
        railNextPage = next
        let minus = icon("minus", "minus", "Zoom Out", #selector(zoomOut(_:)))
        let plus = icon("plus", "plus", "Zoom In", #selector(zoomIn(_:)))
        let inspector = icon("sidebar.right", "inspector", "PDF Inspector", #selector(toggleRightSidebar(_:)), round: true)
        inspector.setAccessibilityRole(.checkBox)
        railInspector = inspector
        let tabs = icon(nil, "tabs", "Document Tabs", #selector(toggleDocumentTabs(_:)), round: true)
        tabs.setAccessibilityRole(.checkBox)
        railTabs = tabs
        updateDocumentTabsButton()

        let markup = icon("pencil", "markup", "Markup", #selector(showRailMarkup(_:)), width: 46)
        markup.secondarySymbol = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .medium))

        let zoom = icon(nil, "zoom", "Zoom, reset to actual size", #selector(zoomActualSize(_:)), width: 45)
        zoom.title = "100%"
        zoom.toolTip = "Actual Size"
        railZoom = zoom

        railTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        railTitle.textColor = .labelColor
        railTitle.maximumNumberOfLines = 1
        railTitle.usesSingleLineMode = true
        railTitle.lineBreakMode = .byTruncatingTail
        railTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        railTitle.setAccessibilityIdentifier("reader.rail.title")
        railPage.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        railPage.textColor = .secondaryLabelColor
        railPage.lineBreakMode = .byTruncatingTail
        railPage.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        railPage.setAccessibilityIdentifier("reader.rail.page")

        let document = NSStackView(views: [railTitle, railPage])
        document.orientation = .vertical
        document.alignment = .leading
        document.spacing = 2
        document.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let left = NSStackView(views: [explorer, home, document])
        left.orientation = .horizontal
        left.alignment = .centerY
        left.spacing = 7
        left.setCustomSpacing(14, after: home)
        left.translatesAutoresizingMaskIntoConstraints = false

        let right = NSStackView(views: [group([previous, divider(), next]),
                                        group([minus, divider(), zoom, divider(), plus]),
                                        group([markup]), tabs, inspector])
        right.orientation = .horizontal
        right.alignment = .centerY
        right.spacing = 9
        right.translatesAutoresizingMaskIntoConstraints = false

        [left, right].forEach { view.addSubview($0) }
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 89),
            left.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -12),
            right.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            right.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])

        updateReaderPanelButtons()
        return view
    }

    private func makeReaderRoot() -> NSViewController {
        makeRoot(split: splitViewController, rail: readerRail, seam: readerRailSeam)
    }

    private func makeRoot(split controller: NSViewController, rail: NSView, seam: ReaderHairline) -> NSViewController {
        let root = NSViewController()
        root.view = NSView(frame: NSRect(origin: .zero, size: window.frame.size))
        root.addChild(controller)
        let split = controller.view
        // Keep the split view's pane widths from becoming the window's fitted minimum.
        split.translatesAutoresizingMaskIntoConstraints = true
        split.autoresizingMask = [.width, .height]
        split.frame = NSRect(x: 0, y: 0, width: root.view.bounds.width, height: max(0, root.view.bounds.height - Self.readerRailHeight))
        root.view.addSubview(split)
        rail.autoresizingMask = [.width, .minYMargin]
        rail.frame = NSRect(x: 0, y: split.frame.maxY, width: root.view.bounds.width, height: Self.readerRailHeight)
        // The seam belongs to the content below the rail, leaving equal space inside the rail.
        seam.translatesAutoresizingMaskIntoConstraints = true
        seam.autoresizingMask = [.width, .minYMargin]
        seam.frame = NSRect(x: 0, y: rail.frame.minY - 1, width: rail.frame.width, height: 1)
        root.view.addSubview(seam)
        root.view.addSubview(rail)
        return root
    }

    private func setReaderRailVisible(_ visible: Bool) {
        window.toolbar?.isVisible = visible
        readerRail.isHidden = !visible
        readerRailSeam.isHidden = !visible
        let size = readerRoot.view.bounds.size
        let height = visible ? Self.readerRailHeight : 0
        let splitHeight = max(0, size.height - height)
        splitViewController.view.frame = NSRect(x: 0, y: 0, width: size.width, height: splitHeight)
        // Hidden controls still participate in Auto Layout at their intrinsic height.
        guard visible else { return }
        readerRail.frame = NSRect(x: 0, y: splitHeight, width: size.width, height: height)
        readerRailSeam.frame = NSRect(x: 0, y: splitHeight - 1, width: size.width, height: 1)
    }

    private func updateHomeSidebarButton() {
        let isOpen = homeScreenController.splitViewController.splitViewItems.first?.isCollapsed == false
        homeSidebarButton?.isActive = isOpen
        homeSidebarButton?.setAccessibilityValue(NSNumber(value: isOpen))
    }

    private func updateReaderPanelButtons() {
        let explorerOpen = explorerSplitItem?.isCollapsed == false
        railExplorer?.isActive = explorerOpen
        railExplorer?.setAccessibilityValue(NSNumber(value: explorerOpen))
        railExplorer?.toolTip = explorerOpen ? "Hide Explorer (⌘B)" : "Show Explorer (⌘B)"

        let inspectorOpen = inspectorSplitItem?.isCollapsed == false
        railInspector?.isActive = inspectorOpen
        railInspector?.setAccessibilityValue(NSNumber(value: inspectorOpen))
        railInspector?.toolTip = inspectorOpen ? "Hide PDF Inspector (⌥⌘B)" : "Show PDF Inspector (⌥⌘B)"
    }

    private func updateDocumentTabsButton() {
        let enabled = SettingsManager.shared.documentTabsEnabled
        let symbol = enabled ? "rectangle.on.rectangle" : "rectangle"
        railTabs?.symbol = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        railTabs?.setAccessibilityValue(NSNumber(value: enabled))
        railTabs?.toolTip = enabled ? "Turn Off Document Tabs" : "Turn On Document Tabs"
    }

    @objc private func previousRailPage(_ sender: Any?) { pdfView.goToPreviousPage(sender) }
    @objc private func nextRailPage(_ sender: Any?) { pdfView.goToNextPage(sender) }

    @objc private func showRailMarkup(_ sender: NSControl) {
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
            if url.fragment != nil
                || url.scheme == "iridescence-reader"
                || url.scheme == "iridescence-reader-extreme"
                || url.scheme == "iridescence-reader-extreme2" {
                guard let request = ReaderOpenRequest(url: url) else { continue }
                if request.requiresConfirmation {
                    let alert = NSAlert()
                    alert.messageText = "Open PDF from Another App?"
                    alert.informativeText = "Open \(request.fileURL.path.debugDescription) at page \(request.pageIndex + 1)?"
                    alert.addButton(withTitle: "Open PDF")
                    alert.addButton(withTitle: "Cancel")
                    guard alert.runModal() == .alertFirstButtonReturn else { continue }
                }
                openFile(at: request.fileURL, pageIndex: request.pageIndex)
                continue
            }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                openFolder(at: url)
            } else {
                openFile(at: url)
            }
        }
    }

    public func openFile(at url: URL, fromWorkspaceSidebar: Bool = false, pageIndex: Int? = nil) {
        cancelDocumentActions()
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
        if cloudStatus == .unavailable {
            UtilityWindows.shared.showError(title: "PDF Unavailable", message: resolvedURL.lastPathComponent)
            return
        }
        if !cloudStatus.isReadyToOpen {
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
            if let pageIndex, let page = pdfView.document?.page(at: pageIndex) { pdfView.navigateCleanly(to: page) }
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
        let openSignpost = PerformanceSignposts.begin("DocumentOpen")
        defer { PerformanceSignposts.end("DocumentOpen", openSignpost) }

        var replacedWorkspaceRoot: String?
        if !SettingsManager.shared.documentTabsEnabled, let active = tabManager.activeTab {
            if waitForPDFSaves(in: [active], then: { [weak self, weak active] in
                guard let self, let active, self.tabManager.activeTab === active, !active.isEdited else { return }
                self.openFile(at: url, fromWorkspaceSidebar: fromWorkspaceSidebar, pageIndex: pageIndex)
            }) { return }
            guard confirmDiscardEdits(in: [active]), tabManager.activeTab === active else { return }
            if pdfView.document === active.loadedDocument { saveCurrentTabViewportState(into: active) }
            replacedWorkspaceRoot = active.workspaceRoot
            tabManager.removeTab(at: tabManager.activeIndex, recordClosed: SettingsManager.shared.reopenClosedTabs)
        }

        recordRecentFile(path)

        let targetMode: AppContentMode = (fromWorkspaceSidebar || contentMode == .workspace) ? .workspace : .standaloneDocument
        let title = url.deletingPathExtension().lastPathComponent
        let wsRoot = workspaceController.rootNode?.path

        if !SettingsManager.shared.openInNewTab,
           tabManager.activeTab?.isEdited == false,
           pdfView.document === tabManager.activeTab?.loadedDocument {
            if let active = tabManager.activeTab {
                saveReadingPosition(for: active.path)
                active.backHistory = []
                active.forwardHistory = []
                active.path = path
                active.title = title
                active.document = doc
                active.pageIndex = 0
                active.scaleFactor = 1.0
                active.usesAutoScale = (SettingsManager.shared.defaultZoomMode != 1)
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
                workspaceRoot: wsRoot,
                deferBudgetEnforcement: true
            )
        }

        transitionToReaderLayout(mode: targetMode)
        applyActiveTabToReader(restoreSavedPosition: SettingsManager.shared.restoreReadingPos)
        if let pageIndex, let page = doc.page(at: pageIndex) { pdfView.navigateCleanly(to: page) }

        if targetMode == .workspace && SettingsManager.shared.autoRevealSidebar {
            workspaceController.revealFile(atPath: path)
        }
        saveWorkspaceSession(root: wsRoot)
        if let replacedWorkspaceRoot, replacedWorkspaceRoot != wsRoot {
            saveWorkspaceSession(root: replacedWorkspaceRoot)
        }
    }

    public func openFolder(at url: URL) {
        cancelDocumentActions()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            openFile(at: url)
            return
        }

        if contentMode == .workspace { saveWorkspaceSession(root: workspaceController.rootNode?.path) }
        recordRecentWorkspace(url.path)
        workspaceController.loadWorkspace(rootURL: url)
        refreshPaletteWorkspaceFiles(root: url.path)

        transitionToReaderLayout(mode: .workspace)
        setSidebar(explorerSplitItem, collapsed: false)

        let session = SettingsManager.shared.workspaceSession(root: url.path)
        let restoreTabs = SettingsManager.shared.documentTabsEnabled && SettingsManager.shared.restoreWorkspaceTabs
        let paths = restoreTabs ? session.paths : []
        if SettingsManager.shared.restoreWorkspaceDocument {
            let activeNorm = session.active.map(UIConstants.canonicalPath)
            for path in paths {
                guard tabManager.indexOfPath(path) == nil,
                      FileManager.default.fileExists(atPath: path) else { continue }
                let isLikelyActive = (activeNorm != nil && UIConstants.canonicalPath(path) == activeNorm)
                // Only parse the active tab's PDFDocument eagerly; inactive restored tabs load lazily on switch.
                if isLikelyActive {
                    guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else { continue }
                    _ = tabManager.addTab(path: path, title: UIConstants.fastFileStem(path),
                                          document: doc, mode: .workspace, workspaceRoot: url.path)
                } else {
                    _ = tabManager.addTab(path: path, title: UIConstants.fastFileStem(path),
                                          document: nil, mode: .workspace, workspaceRoot: url.path)
                }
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
        updateTabBarVisibility()
        window.isDocumentEdited = false
        window.title = url.lastPathComponent
        window.subtitle = "Workspace"
        updateWindowTitleAndToolbar()
    }

    private func updateWorkspaceIndex(rootPath: String?, reload: Bool = false) {
        let enabled = SettingsManager.shared.deepWorkspaceSearch
        let root = enabled ? rootPath : nil
        if !enabled {
            let needsDisabledSync = reload
                || indexedWorkspaceRoot != nil
                || WorkspaceIndex.shared.snapshot.phase != .disabled
                || WorkspaceIndex.shared.snapshot.workspaceRoot != rootPath
            guard needsDisabledSync else { return }
        } else {
            guard reload || indexedWorkspaceRoot != root else { return }
        }

        let previous = workspaceIndexTask
        previous?.cancel()
        let generation = WorkspaceIndex.shared.beginWorkspace()
        indexingGeneration = generation
        indexedWorkspaceRoot = root
        indexingWorkspaceRoot = root

        if let palette = loadedPalette, palette.panel.isVisible, palette.searchField.stringValue.hasPrefix("//") {
            palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        }
        guard let root else {
            workspaceIndexTask = nil
            if !enabled {
                WorkspaceIndex.shared.markDisabled(workspaceRoot: rootPath)
            } else {
                WorkspaceIndex.shared.markIdle()
            }
            return
        }
        WorkspaceIndex.shared.markIndexingQueued(workspaceRoot: root, generation: generation)
        workspaceIndexTask = Task.detached(priority: .utility) { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            WorkspaceIndex.shared.indexWorkspaceDirectory(root, generation: generation)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.indexingGeneration == generation else { return }
                self.indexingWorkspaceRoot = nil
                self.workspaceIndexTask = nil
                if self.pdfSearchController.searchScope > 0,
                   !self.pdfSearchController.searchField.stringValue.isEmpty {
                    self.pdfSearchController.performSearch(self.pdfSearchController.searchField.stringValue)
                }
                if let palette = self.loadedPalette, palette.panel.isVisible,
                   palette.searchField.stringValue.hasPrefix("//") {
                    palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
                }
            }
        }
    }

    public func rebuildWorkspaceIndex() {
        guard contentMode == .workspace,
              let root = workspaceController.rootNode?.path,
              SettingsManager.shared.deepWorkspaceSearch else {
            return
        }
        workspaceIndexTask?.cancel()
        WorkspaceIndex.shared.removeWorkspaceCache(forRoot: root)
        AppLogger.shared.log(.workspace, "Rebuilding workspace search index from scratch")
        updateWorkspaceIndex(rootPath: root, reload: true)
    }

    public func cancelWorkspaceIndexing() {
        workspaceIndexTask?.cancel()
        workspaceIndexTask = nil
        indexingWorkspaceRoot = nil
        let root = contentMode == .workspace ? workspaceController.rootNode?.path : nil
        WorkspaceIndex.shared.cancelActiveIndexing(workspaceRoot: root)
        AppLogger.shared.log(.workspace, "Stopped workspace search indexing")
    }

    public func clearWorkspaceIndexCache() {
        workspaceIndexTask?.cancel()
        workspaceIndexTask = nil
        indexingWorkspaceRoot = nil
        indexedWorkspaceRoot = nil
        let root = contentMode == .workspace ? workspaceController.rootNode?.path : nil
        WorkspaceIndex.shared.clearAllCaches(
            workspaceRoot: root,
            isEnabled: SettingsManager.shared.deepWorkspaceSearch
        )
        AppLogger.shared.log(.workspace, "Cleared workspace search index cache")
    }

    private func saveWorkspaceSession(root: String?) {
        guard let root else { return }
        let paths = tabManager.tabs.filter { $0.mode == .workspace && $0.workspaceRoot == root }.map(\.path)
        let active = tabManager.activeTab.flatMap { $0.workspaceRoot == root && pdfView.document === $0.loadedDocument ? $0.path : nil }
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
                if let palette = self.loadedPalette, palette.panel.isVisible {
                    palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
                }
            }
        }

    }

    private func transitionToReaderLayout(mode: AppContentMode) {
        let frame = window.frame
        contentMode = mode
        updateWorkspaceIndex(rootPath: mode == .workspace ? workspaceController.rootNode?.path : nil)

        if window.contentViewController !== readerRoot {
            (splitViewController.splitView as? ReaderSplitView)?.setSidebarWidthConstraint(0, visible: mode == .workspace)
            explorerSplitItem.isCollapsed = mode != .workspace
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            readerRoot.view.frame = window.contentView?.bounds ?? .zero
            window.contentViewController = readerRoot
        } else {
            setSidebar(explorerSplitItem, collapsed: mode != .workspace)
        }

        setReaderRailVisible(!isPresentationModeActive)
        updateReaderPanelButtons()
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
        displayHome(refresh: true)
    }

    private func displayHome(refresh: Bool) {
        cancelDocumentActions()
        if contentMode == .workspace { saveWorkspaceSession(root: workspaceController.rootNode?.path) }
        if let active = tabManager.activeTab {
            saveCurrentTabViewportState(into: active)
        }
        let frame = window.frame
        contentMode = .home
        updateWorkspaceIndex(rootPath: nil)
        pdfSearchController.cancelAndReset()
        window.toolbar?.isVisible = true
        // HomeScreenController already populates recents and favorites during initialization.
        if refresh { homeScreenController.refreshContent() }
        window.title = "Iridescence PDF Reader"
        window.subtitle = ""
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        if window.contentViewController !== homeRoot {
            homeRoot.view.frame = window.contentView?.bounds ?? .zero
            window.contentViewController = homeRoot
        }
        updateHomeSidebarButton()
        window.setFrame(frame, display: true)
    }

    // MARK: - Multi-Document Tab Operations

    @objc public func toggleDocumentTabs(_ sender: Any?) {
        setDocumentTabsEnabled(!SettingsManager.shared.documentTabsEnabled)
    }

    private func setDocumentTabsEnabled(_ enabled: Bool) {
        guard enabled != SettingsManager.shared.documentTabsEnabled else { return }
        let active = tabManager.activeTab
        let closing = enabled ? [] : tabManager.tabs.filter { $0 !== active }
        if waitForPDFSaves(in: closing, then: { [weak self] in
            self?.setDocumentTabsEnabled(enabled)
        }) { return }
        guard confirmDiscardEdits(in: closing) else { return }
        SettingsManager.shared.documentTabsEnabled = enabled
        updateDocumentTabsButton()
        if closing.isEmpty {
            updateTabBarVisibility()
        } else {
            removeTabs(closing, keeping: active)
        }
    }

    public func switchToTab(at index: Int) {
        cancelDocumentActions()
        guard index >= 0, index < tabManager.tabCount else { return }
        let switchSignpost = PerformanceSignposts.begin("TabSwitch")
        defer { PerformanceSignposts.end("TabSwitch", switchSignpost) }
        if let current = tabManager.activeTab, contentMode != .home,
           current.hasLoadedDocument, pdfView.document === current.loadedDocument {
            saveCurrentTabViewportState(into: current)
        }
        tabManager.activeIndex = index
        tabManager.markAccessed(at: index, deferBudgetEnforcement: true)
        displayActiveTab()
    }

    private func displayActiveTab() {
        guard let tab = tabManager.activeTab else { return }
        if tab.mode == .workspace, let root = tab.workspaceRoot, workspaceController.rootNode?.path != root {
            workspaceController.loadWorkspace(rootURL: URL(fileURLWithPath: root))
            refreshPaletteWorkspaceFiles(root: root)
        }
        if contentMode != tab.mode {
            transitionToReaderLayout(mode: tab.mode)
        } else {
            updateWorkspaceIndex(rootPath: tab.mode == .workspace ? tab.workspaceRoot : nil)
        }
        applyActiveTabToReader(restoreSavedPosition: false)
        if tab.mode == .workspace && SettingsManager.shared.autoRevealSidebar {
            workspaceController.revealFile(atPath: tab.path)
        }
        saveWorkspaceSession(root: tab.workspaceRoot)
    }

    public func closeTab(at index: Int) {
        guard tabManager.tabs.indices.contains(index) else { return }
        closeTabs([tabManager.tabs[index]])
    }

    public func closeOtherTabs(keeping index: Int) {
        guard tabManager.tabs.indices.contains(index) else { return }
        let kept = tabManager.tabs[index]
        closeTabs(tabManager.tabs.filter { $0 !== kept }, keeping: kept)
    }

    public func closeAllTabs() {
        closeTabs(tabManager.tabs)
    }

    private func closeTabs(_ requested: [TabSession], keeping kept: TabSession? = nil) {
        let ids = Set(requested.map(ObjectIdentifier.init))
        let closing = tabManager.tabs.filter { ids.contains(ObjectIdentifier($0)) }
        guard !closing.isEmpty else { return }
        if waitForPDFSaves(in: closing, then: { [weak self] in
            guard closing.allSatisfy({ !$0.isEdited }) else { return }
            self?.closeTabs(closing, keeping: kept)
        }) { return }
        guard confirmDiscardEdits(in: closing) else { return }
        removeTabs(closing, keeping: kept)
    }

    private func removeTabs(_ closing: [TabSession], keeping kept: TabSession?) {
        cancelDocumentActions()
        let ids = Set(closing.map(ObjectIdentifier.init))
        let active = tabManager.activeTab
        if let active, contentMode != .home, pdfView.document === active.loadedDocument {
            saveCurrentTabViewportState(into: active)
        }
        let fallbackIndex = tabManager.activeIndex
        for index in tabManager.tabs.indices.reversed() where ids.contains(ObjectIdentifier(tabManager.tabs[index])) {
            tabManager.removeTab(at: index, recordClosed: SettingsManager.shared.reopenClosedTabs)
        }
        if let preferred = kept ?? active,
           let index = tabManager.tabs.firstIndex(where: { $0 === preferred }) {
            tabManager.activeIndex = index
        } else {
            tabManager.activeIndex = min(fallbackIndex, max(0, tabManager.tabCount - 1))
        }

        if tabManager.tabCount == 0 {
            backHistory.removeAll()
            forwardHistory.removeAll()
            pdfView.clearSelection()
            pdfView.highlightedSelections = nil
            pdfView.document = nil
            pdfPageThumbnailController.reload(for: nil)
            pdfPageThumbnailController.clearCache()
            pdfOutlineController.loadOutline(from: nil)
            pdfSearchController.cancelAndReset()
            OCRService.releaseScratchBuffer()
            #if canImport(IridescenceNativeCore)
            DispatchQueue.global(qos: .utility).async { ir_malloc_pressure_relief() }
            #endif
            isDocumentEdited = false
            window.isDocumentEdited = false
            updateTabBarVisibility()
            showHomeScreen(nil)
        } else if let active, tabManager.activeTab === active, contentMode == active.mode,
                  pdfView.document === active.loadedDocument {
            updateTabBarVisibility()
        } else {
            displayActiveTab()
        }
        for root in Set(closing.compactMap(\.workspaceRoot)) {
            saveWorkspaceSession(root: root)
        }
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
        guard SettingsManager.shared.documentTabsEnabled, SettingsManager.shared.reopenClosedTabs,
              let closed = tabManager.popLastClosedTab() else { return }
        let url = URL(fileURLWithPath: closed.path)
        openFile(at: url, fromWorkspaceSidebar: closed.mode == .workspace, pageIndex: closed.pageIndex)
    }

    private func saveCurrentTabViewportState(into session: TabSession) {
        if let doc = pdfView.document, let curPage = pdfView.currentPage {
            let idx = doc.index(for: curPage)
            if idx != NSNotFound && idx >= 0 {
                session.pageIndex = idx
            }
        }
        session.backHistory = backHistory
        session.forwardHistory = forwardHistory
        session.scaleFactor = pdfView.scaleFactor
        session.usesAutoScale = pdfView.autoScales
        saveReadingPosition(for: session.path)
    }

    private func applyActiveTabToReader(restoreSavedPosition: Bool) {
        guard let active = tabManager.activeTab else { return }

        pdfSearchController.cancelAndReset()
        let restoring = isNavigatingHistory
        isNavigatingHistory = true
        defer { isNavigatingHistory = restoring }
        backHistory = active.backHistory
        forwardHistory = active.forwardHistory

        let doc = active.ensureDocumentLoaded() ?? active.document
        let documentChanged = (pdfView.document !== doc)
        pdfView.clearSelection()
        pdfView.highlightedSelections = nil
        pdfView.document = doc
        tabManager.enforceResidentDocumentBudget(protecting: doc)
        applyDefaultDisplayMode(to: pdfView)

        var appliedZoom = false
        if restoreSavedPosition {
            appliedZoom = restoreReadingPosition(for: active.path)
        } else if let page = doc.page(at: active.pageIndex) {
            pdfView.navigateCleanly(to: page, forceAlign: documentChanged)
        }

        if !appliedZoom {
            if !active.usesAutoScale && active.scaleFactor > 0.1 {
                if pdfView.autoScales {
                    pdfView.autoScales = false
                }
                if abs(pdfView.scaleFactor - active.scaleFactor) > 0.001 {
                    pdfView.scaleFactor = active.scaleFactor
                }
            } else {
                applyDefaultZoomSettings(to: pdfView)
            }
        }

        isDocumentEdited = active.isEdited
        window.isDocumentEdited = active.isEdited

        workspaceController.markActiveDocument(atPath: active.mode == .workspace ? active.path : nil)
        pdfOutlineController.loadOutline(from: doc)
        bookmarksInspectorController.setCurrentPath(active.path)
        pdfPageThumbnailController.reload(for: doc, documentPath: active.path)
        updateRightSidebarVisibility(forSegment: inspectorModeIndex)
        updateTabBarVisibility()
        updateWindowTitleAndToolbar()
    }

    private func updateTabBarVisibility() {
        tabBarView.rebuild(from: tabManager)
        let shouldShow = SettingsManager.shared.documentTabsEnabled && (contentMode == .workspace || tabManager.tabCount >= 1)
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
        if index == 0 {
            pdfPageThumbnailController.reloadIfNeeded()
        }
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
            bookmarksInspectorController.reload(forPath: tabManager.activeTab?.path, filterMode: 0)
            let empty = bookmarksInspectorController.isEmpty
            bookmarksInspectorController.scrollView.isHidden = empty
            bookmarksInspectorController.emptyStateView.isHidden = !empty
        } else if index == 4 {
            bookmarksInspectorController.reload(forPath: tabManager.activeTab?.path, filterMode: 1)
            let empty = bookmarksInspectorController.isEmpty
            bookmarksInspectorController.scrollView.isHidden = empty
            bookmarksInspectorController.emptyStateView.isHidden = !empty
        } else {
            bookmarksInspectorController.scrollView.isHidden = true
            bookmarksInspectorController.emptyStateView.isHidden = true
        }
    }

    public func refreshBookmarksView() {
        let seg = inspectorModeIndex
        if seg == 3 || seg == 4 {
            updateRightSidebarVisibility(forSegment: seg)
        } else {
            bookmarksInspectorController.setCurrentPath(tabManager.activeTab?.path)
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
        tabManager.activeTab?.usesAutoScale = pdfView.autoScales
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
            railPage.stringValue = "Page \(safeIdx + 1) of \(doc.pageCount)"
            railPage.isHidden = false
        } else {
            railTitle.stringValue = window.title.isEmpty ? "Workspace" : window.title
            railTitle.toolTip = nil
            railPage.stringValue = ""
            railPage.isHidden = true
        }
        railPreviousPage?.isEnabled = pdfView.canGoToPreviousPage
        railNextPage?.isEnabled = pdfView.canGoToNextPage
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
        let zoomPct = Int((pdfView.scaleFactor * 1000.0).rounded())
        if let prev = lastSavedReadingPositions[norm], prev.page == pageIdx && prev.zoomPct == zoomPct {
            return
        }
        lastSavedReadingPositions[norm] = (pageIdx, zoomPct)
        let payload: [String: Any] = [
            "PageIndex": pageIdx,
            "Zoom": Double(pdfView.scaleFactor),
            "TotalPages": doc.pageCount,
            "LastReadTime": Date().timeIntervalSince1970
        ]
        UserDefaults.standard.set(payload, forKey: "PDFPos_\(norm)")
    }

    @discardableResult
    private func restoreReadingPosition(for rawPath: String) -> Bool {
        guard SettingsManager.shared.restoreReadingPos, !rawPath.isEmpty,
              let doc = pdfView.document else { return false }
        let norm = UIConstants.canonicalPath(rawPath)
        guard let dict = UserDefaults.standard.dictionary(forKey: "PDFPos_\(norm)") else { return false }
        if let pageIdx = dict["PageIndex"] as? Int,
           pageIdx >= 0, pageIdx < doc.pageCount,
           let page = doc.page(at: pageIdx) {
            pdfView.navigateCleanly(to: page, forceAlign: true)
        }
        if let zoom = dict["Zoom"] as? Double, zoom >= 0.25 && zoom <= 6.0 {
            if pdfView.autoScales {
                pdfView.autoScales = false
            }
            let target = CGFloat(zoom)
            if abs(pdfView.scaleFactor - target) > 0.001 {
                pdfView.scaleFactor = target
            }
            return true
        }
        return false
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
                    pdfView.navigateCleanly(to: page)
                }
                AppLogger.shared.log(.pdf, "Reloaded externally modified PDF: \(active.path)")
            }
        }
    }

    private func applyDefaultDisplayMode(to view: PDFView) {
        let s = SettingsManager.shared
        let targetMode: PDFDisplayMode
        switch s.defaultDisplayMode {
        case 0: targetMode = .singlePage
        case 2: targetMode = .twoUpContinuous
        default: targetMode = .singlePageContinuous
        }
        if view.displayMode != targetMode {
            view.displayMode = targetMode
        }
    }

    private func applyDefaultZoomSettings(to view: PDFView) {
        let targetAutoScales = (SettingsManager.shared.defaultZoomMode != 1)
        if view.autoScales != targetAutoScales {
            view.autoScales = targetAutoScales
        }
        if !targetAutoScales && abs(view.scaleFactor - 1.0) > 0.001 {
            view.scaleFactor = 1.0
        }
    }

    public func applyRuntimeSettings() {
        SettingsManager.shared.applySavedAppearance()
        updateDocumentTabsButton()
        updateTabBarVisibility()
        let showHidden = SettingsManager.shared.showHiddenFiles
        if contentMode == .workspace && showHidden != lastAppliedShowHiddenFiles {
            lastAppliedShowHiddenFiles = showHidden
            workspaceController.reloadCurrentWorkspace()
        } else {
            lastAppliedShowHiddenFiles = showHidden
        }
        if contentMode == .home {
            homeScreenController.refreshContent()
        }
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
        if !collapsed {
            split?.setInitialSidebarWidth(index, pane: item.viewController.view, width: initialSidebarWidth(for: item))
        }
        split?.setSidebarWidthConstraint(index, visible: !collapsed)
        item.isCollapsed = collapsed
        updateReaderPanelButtons()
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
            openFile(at: URL(fileURLWithPath: path), pageIndex: pageIdx)

        case .goToPage(let pageNum):
            guard let doc = pdfView.document else { return }
            let targetIdx = min(max(pageNum - 1, 0), max(0, doc.pageCount - 1))
            if let page = doc.page(at: targetIdx) {
                pdfView.navigateCleanly(to: page)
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
            case "previous_pdf": previousPDF(nil)
            case "next_pdf": nextPDF(nil)
            case "copy_reference": copyReference(nil)
            case "copy_region": copyRegion(nil)
            case "copy_markdown": copyMarkdown(nil)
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

    func preparedOpenPanel(forFolders: Bool) -> NSOpenPanel {
        openPanelPrewarmTask?.cancel()
        openPanelPrewarmTask = nil
        let panel = cachedOpenPanel ?? {
            let created = NSOpenPanel()
            cachedOpenPanel = created
            return created
        }()
        panel.treatsFilePackagesAsDirectories = false
        panel.resolvesAliases = true
        panel.prompt = "Open"
        panel.message = nil
        if forFolders {
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = []
        } else {
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = SettingsManager.shared.documentTabsEnabled
            panel.allowedContentTypes = [.pdf]
        }
        return panel
    }

    @objc public func openDocument(_ sender: Any?) {
        if isPresentingOpenPanel {
            cachedOpenPanel?.makeKeyAndOrderFront(nil)
            return
        }
        let panel = preparedOpenPanel(forFolders: false)
        isPresentingOpenPanel = true
        panel.begin { [weak self] response in
            guard let self else { return }
            let urls = (response == .OK) ? (self.cachedOpenPanel?.urls ?? []) : []
            self.isPresentingOpenPanel = false
            guard !urls.isEmpty else { return }
            self.window?.makeKeyAndOrderFront(nil)
            self.handleOpenURLs(urls)
        }
    }

    @objc public func openFolder(_ sender: Any?) {
        if isPresentingOpenPanel {
            cachedOpenPanel?.makeKeyAndOrderFront(nil)
            return
        }
        let panel = preparedOpenPanel(forFolders: true)
        isPresentingOpenPanel = true
        panel.begin { [weak self] response in
            guard let self else { return }
            let url = (response == .OK) ? self.cachedOpenPanel?.url : nil
            self.isPresentingOpenPanel = false
            guard let url else { return }
            self.window?.makeKeyAndOrderFront(nil)
            self.openFolder(at: url)
        }
    }

    @objc public func saveDocument(_ sender: Any?) {
        guard let tab = tabManager.activeTab, tab.isEdited else { return }
        if AnnotationsManager.isMasterProtectedPath(tab.path) {
            saveDocumentAs(sender)
        } else {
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
        guard let destPath = AnnotationsManager.runSavePanel(
            defaultFilename: defaultName.isEmpty ? "Document.pdf" : defaultName,
            sourceIsReadOnly: AnnotationsManager.isMasterProtectedPath(active.path)
        ) else {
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

    private func cancelDocumentActions() {
        folderNavigation?.cancel()
        regionPicker?.dismiss()
        regionPicker = nil
        ICloudDownloadManager.shared.cancelPendingOpen()
    }

    @objc func previousPDF(_ sender: Any?) { navigateFolder(by: -1) }
    @objc func nextPDF(_ sender: Any?) { navigateFolder(by: 1) }

    func navigateFolder(by offset: Int) {
        guard let tab = tabManager.activeTab, pdfView.document === tab.document, contentMode != .home else {
            NSSound.beep()
            return
        }
        cancelDocumentActions()
        let path = tab.path
        let hidden = SettingsManager.shared.showHiddenFiles
        folderNavigation = Task { [weak self, weak tab] in
            let target = await WorkspaceNode.neighbor(of: path, offset: offset, showHidden: hidden)
            guard !Task.isCancelled, let self, let tab, self.tabManager.activeTab === tab, tab.path == path else { return }
            guard let target else { NSSound.beep(); return }
            self.openFile(at: target, fromWorkspaceSidebar: self.contentMode == .workspace)
        }
    }

    @objc func copyReference(_ sender: Any?) {
        guard contentMode != .home, let active = tabManager.activeTab, let selection = pdfView.currentSelection,
              let text = PDFCopy.reference(selection, in: active.document, path: active.path) else {
            NSSound.beep()
            return
        }
        FileActions.put(text)
    }

    @objc func copyRegion(_ sender: Any?) {
        guard pdfView.document?.allowsCopying == true, contentMode != .home else { NSSound.beep(); return }
        regionPicker?.dismiss()
        regionPicker = RegionPicker(view: pdfView)
    }

    private func notesMarkdown(for active: TabSession, includePath: Bool) -> String {
        BookmarksManager.shared.exportNotesAndAnnotationsMarkdown(
            pdfPath: active.path, title: includePath ? active.title : URL(fileURLWithPath: active.path).lastPathComponent,
            annotations: AnnotationsManager.getDocumentAnnotations(in: active.document, fullText: true),
            includePath: includePath
        )
    }

    @objc func copyMarkdown(_ sender: Any?) {
        guard contentMode != .home, let active = tabManager.activeTab, pdfView.document === active.document,
              active.document.allowsCopying else { NSSound.beep(); return }
        FileActions.put(notesMarkdown(for: active, includePath: false))
    }

    @objc public func exportNotesAndAnnotations(_ sender: Any?) {
        guard let active = tabManager.activeTab, pdfView.document === active.document else { return }
        let md = notesMarkdown(for: active, includePath: true)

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
        if pdfView.autoScales { pdfView.autoScales = false }
        pdfView.zoomIn(sender)
    }

    @objc public func zoomOut(_ sender: Any?) {
        if pdfView.autoScales { pdfView.autoScales = false }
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
            updateHomeSidebarButton()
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
            pdfView.navigateCleanly(to: page)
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
            pdfView.navigateCleanly(to: page)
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

    @objc public func openInKnowledge(_ sender: Any?) {
        guard let path = tabManager.activeTab?.path,
              URL(fileURLWithPath: path).pathExtension.lowercased() == "pdf",
              FileManager.default.fileExists(atPath: path) else {
            UtilityWindows.shared.showError(title: "No PDF Open", message: "Open a PDF before sending it to Knowledge.")
            return
        }
        let installedKnowledge = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.111iridescence.knowledge")
        #if DEBUG
        let knowledge = ProcessInfo.processInfo.environment["KNOWLEDGE_TEST_APP"].map { URL(fileURLWithPath: $0) } ?? installedKnowledge
        #else
        let knowledge = installedKnowledge
        #endif
        guard let knowledge else {
            UtilityWindows.shared.showError(title: "Knowledge Unavailable", message: "Install Iridescence Knowledge to open this PDF there.")
            return
        }
        NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: knowledge, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if error != nil {
                Task { @MainActor in UtilityWindows.shared.showError(title: "Could Not Open Knowledge", message: "The PDF could not be sent to Knowledge.") }
            }
        }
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

    @objc public func checkForUpdates(_ sender: Any?) {
        SoftwareUpdateManager.shared.checkForUpdates(sender)
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(checkForUpdates(_:)):
            return SoftwareUpdateManager.shared.canCheckForUpdates
        case #selector(copyReference(_:)):
            return contentMode != .home && pdfView?.document?.allowsCopying == true && pdfView?.currentSelection != nil
        case #selector(copyRegion(_:)), #selector(copyMarkdown(_:)):
            return contentMode != .home && pdfView?.document?.allowsCopying == true
        case #selector(nextPDF(_:)), #selector(previousPDF(_:)):
            return contentMode != .home && pdfView?.document != nil
        default: return true
        }
    }

    // MARK: - Native Menu Bar Construction

    func buildMainMenu() {
        let mainMenu = NSMenu()

        // 1. Application Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Iridescence PDF Reader")
        appMenu.addItem(withTitle: "About Iridescence PDF Reader", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        let checkUpdatesItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates(_:)), keyEquivalent: "")
        checkUpdatesItem.target = self
        appMenu.addItem(checkUpdatesItem)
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

        let knowledgeItem = NSMenuItem(title: "Open in Iridescence Knowledge…", action: #selector(openInKnowledge(_:)), keyEquivalent: "")
        knowledgeItem.target = self
        fileMenu.addItem(knowledgeItem)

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

        editMenu.addItem(withTitle: "Copy with Reference", action: #selector(copyReference(_:)), keyEquivalent: "").target = self
        editMenu.addItem(withTitle: "Copy Region as Image", action: #selector(copyRegion(_:)), keyEquivalent: "").target = self
        editMenu.addItem(withTitle: "Copy Notes & Annotations as Markdown", action: #selector(copyMarkdown(_:)), keyEquivalent: "").target = self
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

        let ocrItem = NSMenuItem(title: "OCR Current Page (Apple Vision)", action: #selector(ocrCurrentPage(_:)), keyEquivalent: "o")
        ocrItem.keyEquivalentModifierMask = [.command, .control]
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

        for (title, action, key) in [
            ("Previous PDF in Folder", #selector(previousPDF(_:)), NSUpArrowFunctionKey),
            ("Next PDF in Folder", #selector(nextPDF(_:)), NSDownArrowFunctionKey)
        ] {
            let item = viewMenu.addItem(withTitle: title, action: action, keyEquivalent: String(format: "%C", key))
            item.target = self
            item.keyEquivalentModifierMask = [.command, .option]
        }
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

        let zFit = NSMenuItem(title: "Zoom to Fit", action: #selector(zoomToFit(_:)), keyEquivalent: "0")
        zFit.keyEquivalentModifierMask = [.option, .command]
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

public extension PDFView {
    /// Navigates to `page` while skipping no-op jumps to the already-active page and using
    /// `PDFDestination` to avoid macOS 27 `PDFKit`'s IOSurface retention in `go(to: PDFPage)`.
    @MainActor
    func navigateCleanly(to page: PDFPage, forceAlign: Bool = false) {
        if !forceAlign && currentPage === page { return }
        let navSignpost = PerformanceSignposts.begin("PageNavigate")
        defer { PerformanceSignposts.end("PageNavigate", navSignpost) }
        let topY = page.bounds(for: displayBox).height
        go(to: PDFDestination(page: page, at: NSPoint(x: 0, y: topY)))
    }
}
