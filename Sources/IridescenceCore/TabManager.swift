import AppKit
import Foundation
import PDFKit

public enum AppContentMode: Int, Sendable, Equatable {
    case home = 0
    case standaloneDocument = 1
    case workspace = 2
}

public struct ClosedTabInfo: Sendable, Equatable {
    public let path: String
    public let pageIndex: Int
    public let scaleFactor: CGFloat
    public let mode: AppContentMode
    public let workspaceRoot: String?

    public init(
        path: String,
        pageIndex: Int,
        scaleFactor: CGFloat,
        mode: AppContentMode,
        workspaceRoot: String? = nil
    ) {
        self.path = path
        self.pageIndex = pageIndex
        self.scaleFactor = scaleFactor
        self.mode = mode
        self.workspaceRoot = workspaceRoot
    }
}

public final class TabSession {
    public var path: String
    public var title: String
    public var document: PDFDocument
    public var pageIndex: Int
    public var scaleFactor: CGFloat
    public var isEdited: Bool
    public var mode: AppContentMode
    public var workspaceRoot: String?
    public var lastKnownMtime: UInt64?
    var fileRevision: PDFFileRevision?
    var editGeneration = 0
    var backHistory: [Int] = []
    var forwardHistory: [Int] = []

    public init(
        path: String,
        title: String,
        document: PDFDocument,
        pageIndex: Int = 0,
        scaleFactor: CGFloat = 1.0,
        isEdited: Bool = false,
        mode: AppContentMode = .standaloneDocument,
        workspaceRoot: String? = nil,
        lastKnownMtime: UInt64? = nil
    ) {
        self.path = path
        self.title = title
        self.document = document
        self.pageIndex = pageIndex
        self.scaleFactor = scaleFactor
        self.isEdited = isEdited
        self.mode = mode
        self.workspaceRoot = workspaceRoot
        self.lastKnownMtime = lastKnownMtime
        self.fileRevision = PDFFileRevision.read(at: URL(fileURLWithPath: path).resolvingSymlinksInPath())
    }
}

/// Manages open document tabs, active tab state, closed-tab history (`Cmd+Shift+T`),
/// and physical keycode mapping (`Cmd+1..9` for both QWERTY and French AZERTY layouts).
public final class TabManager {
    public private(set) var tabs: [TabSession] = []
    public var activeIndex: Int = 0
    public private(set) var closedTabs: [ClosedTabInfo] = []

    public static let maxClosedTabs: Int = 25

    public init() {}

    public var tabCount: Int {
        tabs.count
    }

    public var activeTab: TabSession? {
        guard activeIndex >= 0, activeIndex < tabs.count else { return nil }
        return tabs[activeIndex]
    }

    public func indexOfPath(_ path: String) -> Int? {
        let target = UIConstants.canonicalPath(path)
        guard !target.isEmpty else { return nil }
        return tabs.firstIndex { UIConstants.canonicalPath($0.path) == target }
    }

    @discardableResult
    public func addTab(
        path: String,
        title: String,
        document: PDFDocument,
        mode: AppContentMode,
        workspaceRoot: String? = nil
    ) -> Int {
        if let existing = indexOfPath(path) {
            activeIndex = existing
            return existing
        }
        let mtime = Self.fileMtime(forPath: path)
        let session = TabSession(
            path: path,
            title: title,
            document: document,
            pageIndex: 0,
            scaleFactor: 1.0,
            isEdited: false,
            mode: mode,
            workspaceRoot: workspaceRoot,
            lastKnownMtime: mtime
        )
        tabs.append(session)
        activeIndex = tabs.count - 1
        return activeIndex
    }

    @discardableResult
    public func removeTab(at index: Int, recordClosed: Bool = true) -> TabSession? {
        guard index >= 0, index < tabs.count else { return nil }
        let removed = tabs.remove(at: index)

        if recordClosed && !removed.path.isEmpty {
            let info = ClosedTabInfo(
                path: removed.path,
                pageIndex: removed.pageIndex,
                scaleFactor: removed.scaleFactor,
                mode: removed.mode,
                workspaceRoot: removed.workspaceRoot
            )
            closedTabs.removeAll { UIConstants.canonicalPath($0.path) == UIConstants.canonicalPath(info.path) }
            closedTabs.append(info)
            if closedTabs.count > Self.maxClosedTabs {
                closedTabs.removeFirst(closedTabs.count - Self.maxClosedTabs)
            }
        }

        if tabs.isEmpty {
            activeIndex = 0
        } else if activeIndex >= tabs.count {
            activeIndex = tabs.count - 1
        } else if index < activeIndex {
            activeIndex = max(0, activeIndex - 1)
        }
        return removed
    }

    public func popLastClosedTab() -> ClosedTabInfo? {
        closedTabs.popLast()
    }

    public func nextIndex() -> Int {
        guard !tabs.isEmpty else { return 0 }
        return (activeIndex + 1) % tabs.count
    }

    public func prevIndex() -> Int {
        guard !tabs.isEmpty else { return 0 }
        return (activeIndex + tabs.count - 1) % tabs.count
    }

    /// Maps physical top-row number keycodes (`18, 19, 20, 21, 23, 22, 26, 28, 25`)
    /// so `Cmd+1..9` works identically on QWERTY and French AZERTY keyboards.
    public static func tabNumberForKeyCode(_ keyCode: UInt16) -> Int? {
        switch keyCode {
        case 18: return 1
        case 19: return 2
        case 20: return 3
        case 21: return 4
        case 23: return 5
        case 22: return 6
        case 26: return 7
        case 28: return 8
        case 25: return 9
        default: return nil
        }
    }

    public static func fileMtime(forPath path: String) -> UInt64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let date = attrs[.modificationDate] as? Date else {
            return nil
        }
        return UInt64(max(0, date.timeIntervalSince1970))
    }
}

/// Compact multi-document tab bar displaying up to 5 visible tabs,
/// an overflow `+N ▾` menu button, a `+` new tab button, dirty dot `●`, and right-click context menu.
@MainActor
public final class TabBarView: NSView {
    public static let maxVisiblePills: Int = 5
    public static let barHeight = ReaderAppearance.paneHeaderHeight

    public var onSelectTab: ((Int) -> Void)?
    public var onCloseTab: ((Int) -> Void)?
    public var onCloseOtherTabs: ((Int) -> Void)?
    public var onCloseAllTabs: (() -> Void)?
    public var onNewTab: (() -> Void)?

    private let stackView = NSStackView()
    private let scrollView = NSScrollView()
    private weak var manager: TabManager?
    private var visibleCapacity = 1
    private let bottomSeparator = ReaderHairline(vertical: false)
    private var currentTabsSnapshot: [(title: String, path: String, isEdited: Bool)] = []
    private var currentActiveIndex: Int = 0

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupView() {
        translatesAutoresizingMaskIntoConstraints = false
        ReaderAppearance.applyPanelBackground(to: self, color: ReaderAppearance.panel)

        // The clipped document view is sized explicitly after fitting its tab pills.
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = 4
        // A clipped document view prevents tab titles from contributing to the
        // window's minimum fitting width, even during a split-view transition.
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = stackView

        let plusButton = tabButton("plus", label: "Open PDF in New Tab (⌘O)", action: #selector(newTabClicked(_:)))
        let actionsButton = tabButton("ellipsis", label: "Tab Actions", action: #selector(showTabActions(_:)))
        actionsButton.setAccessibilityIdentifier("reader.tabs.actions")

        addSubview(scrollView)
        addSubview(bottomSeparator)
        addSubview(plusButton)
        addSubview(actionsButton)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            scrollView.trailingAnchor.constraint(equalTo: actionsButton.leadingAnchor, constant: -4),
            actionsButton.trailingAnchor.constraint(equalTo: plusButton.leadingAnchor, constant: -4),
            actionsButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            actionsButton.widthAnchor.constraint(equalToConstant: 24),
            actionsButton.heightAnchor.constraint(equalToConstant: ReaderAppearance.paneControlHeight),
            plusButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            plusButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            plusButton.widthAnchor.constraint(equalToConstant: 24),
            plusButton.heightAnchor.constraint(equalToConstant: 24),
            scrollView.centerYAnchor.constraint(equalTo: centerYAnchor),
            scrollView.heightAnchor.constraint(equalToConstant: ReaderAppearance.paneControlHeight),

            bottomSeparator.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomSeparator.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomSeparator.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomSeparator.heightAnchor.constraint(equalToConstant: 1.0)
        ])
    }

    public func rebuild(from manager: TabManager) {
        self.manager = manager
        visibleCapacity = max(1, min(Self.maxVisiblePills, Int((bounds.width - 116) / 176)))
        for sub in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }

        let tabs = manager.tabs
        currentTabsSnapshot = tabs.map { ($0.title, $0.path, $0.isEdited) }
        currentActiveIndex = manager.activeIndex

        guard !tabs.isEmpty else { return }

        // Ensure active tab is visible among the 5 pills
        var visibleIndices = Array(0..<min(tabs.count, visibleCapacity))
        if manager.activeIndex >= visibleCapacity && manager.activeIndex < tabs.count {
            visibleIndices[visibleCapacity - 1] = manager.activeIndex
        }

        for idx in visibleIndices {
            let tab = tabs[idx]
            let isSelected = (idx == manager.activeIndex)
            let pill = buildTabPill(index: idx, title: tab.title, isEdited: tab.isEdited, isSelected: isSelected)
            stackView.addArrangedSubview(pill)
        }

        if tabs.count > visibleCapacity {
            let overflowCount = tabs.count - visibleCapacity
            let overflowBtn = ReaderChromeButton()
            overflowBtn.translatesAutoresizingMaskIntoConstraints = false
            overflowBtn.title = "+\(overflowCount) ▾"
            overflowBtn.target = self
            overflowBtn.action = #selector(overflowClicked(_:))
            overflowBtn.isActive = true
            overflowBtn.widthAnchor.constraint(equalToConstant: 42).isActive = true
            overflowBtn.heightAnchor.constraint(equalToConstant: ReaderAppearance.paneControlHeight).isActive = true
            overflowBtn.font = .systemFont(ofSize: 11.0, weight: .semibold)
            overflowBtn.toolTip = "Show all \(tabs.count) open tabs"
            stackView.addArrangedSubview(overflowBtn)
        }

        stackView.setFrameSize(NSSize(width: stackView.fittingSize.width, height: ReaderAppearance.paneControlHeight))
    }

    public override func layout() {
        super.layout()
        let capacity = max(1, min(Self.maxVisiblePills, Int((bounds.width - 116) / 176)))
        if capacity != visibleCapacity, let manager { rebuild(from: manager) }
    }

    private func buildTabPill(index: Int, title: String, isEdited: Bool, isSelected: Bool) -> NSView {
        let pill = TabPillContainerView(tabIndex: index, isSelected: isSelected)
        pill.target = self
        pill.action = #selector(tabPillClicked(_:))
        pill.toolTip = title
        pill.setAccessibilityIdentifier("reader.tab.\(index)")
        pill.setAccessibilityLabel(isEdited ? "\(title), modified" : title)
        let path = currentTabsSnapshot[index].path
        pill.context = { [weak self] in
            guard let self, let current = self.manager?.indexOfPath(path) else { return nil }
            return self.contextMenu(forTab: current)
        }
        pill.translatesAutoresizingMaskIntoConstraints = false

        let docIcon = NSImageView()
        docIcon.translatesAutoresizingMaskIntoConstraints = false
        if let dImg = NSImage(systemSymbolName: isEdited ? "circle.fill" : "doc.richtext", accessibilityDescription: nil) {
            dImg.isTemplate = true
            docIcon.image = dImg
            docIcon.contentTintColor = isEdited || isSelected ? .labelColor : .secondaryLabelColor
        }

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 12, weight: isSelected ? .medium : .regular)
        titleLabel.textColor = isSelected ? .labelColor : .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setAccessibilityElement(false)

        let closeBtn = tabButton("xmark", label: "Close Tab (⌘W)", action: #selector(closePillClicked(_:)))
        closeBtn.tag = index
        closeBtn.isBordered = false
        if let xImg = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 9.0, weight: .bold)
            closeBtn.image = xImg.withSymbolConfiguration(cfg) ?? xImg
        }
        closeBtn.contentTintColor = .secondaryLabelColor
        closeBtn.toolTip = "Close Tab (⌘W)"
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        pill.addSubview(docIcon)
        pill.addSubview(titleLabel)
        pill.addSubview(closeBtn)
        pill.closeButton = closeBtn

        NSLayoutConstraint.activate([
            pill.heightAnchor.constraint(equalToConstant: ReaderAppearance.paneControlHeight),
            pill.widthAnchor.constraint(greaterThanOrEqualToConstant: 108.0),
            pill.widthAnchor.constraint(lessThanOrEqualToConstant: 172),

            docIcon.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 8.0),
            docIcon.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            docIcon.widthAnchor.constraint(equalToConstant: 12.0),
            docIcon.heightAnchor.constraint(equalToConstant: 12.0),

            titleLabel.leadingAnchor.constraint(equalTo: docIcon.trailingAnchor, constant: 5.0),
            titleLabel.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -4.0),

            closeBtn.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -6.0),
            closeBtn.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 14.0),
            closeBtn.heightAnchor.constraint(equalToConstant: 14.0)
        ])

        return pill
    }

    @objc private func tabPillClicked(_ sender: TabPillContainerView) {
        onSelectTab?(sender.tabIndex)
    }

    @objc private func closePillClicked(_ sender: NSButton) {
        onCloseTab?(sender.tag)
    }

    @objc private func newTabClicked(_ sender: Any?) {
        onNewTab?()
    }

    @objc private func overflowClicked(_ sender: NSButton) {
        let menu = NSMenu(title: "All Open Tabs")
        for (idx, info) in currentTabsSnapshot.enumerated() {
            let label = info.isEdited ? "● \(info.title)" : info.title
            let item = NSMenuItem(title: label, action: #selector(overflowMenuSelect(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            item.state = (idx == currentActiveIndex) ? .on : .off
            menu.addItem(item)
        }
        let point = NSPoint(x: 0, y: sender.bounds.height + 4)
        menu.popUp(positioning: nil, at: point, in: sender)
    }

    @objc private func overflowMenuSelect(_ sender: NSMenuItem) {
        onSelectTab?(sender.tag)
    }

    private func tabButton(_ symbol: String, label: String, action: Selector) -> ReaderChromeButton {
        let button = ReaderChromeButton()
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.target = self
        button.action = action
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    @objc private func showTabActions(_ sender: NSButton) {
        tabActionsMenu(keeping: currentActiveIndex).popUp(
            positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender
        )
    }

    func tabActionsMenu(keeping index: Int) -> NSMenu {
        let menu = NSMenu(title: "Tab Actions")
        menu.autoenablesItems = false
        let others = menu.addItem(withTitle: "Close Other Tabs", action: #selector(ctxCloseOthers(_:)), keyEquivalent: "")
        others.target = self
        others.representedObject = currentTabsSnapshot.indices.contains(index) ? currentTabsSnapshot[index].path : nil
        others.isEnabled = currentTabsSnapshot.count > 1
        let all = menu.addItem(withTitle: "Close All Tabs", action: #selector(ctxCloseAll(_:)), keyEquivalent: "")
        all.target = self
        all.isEnabled = !currentTabsSnapshot.isEmpty
        return menu
    }

    @objc private func ctxCloseAll(_ sender: NSMenuItem) {
        onCloseAllTabs?()
    }

    func contextMenu(forTab index: Int) -> NSMenu? {
        guard currentTabsSnapshot.indices.contains(index) else { return nil }
        let menu = NSMenu(title: "TabActions")

        let closeItem = NSMenuItem(title: "Close Tab", action: #selector(ctxCloseTab(_:)), keyEquivalent: "")
        closeItem.target = self
        closeItem.representedObject = currentTabsSnapshot[index].path
        menu.addItem(closeItem)

        menu.autoenablesItems = false
        let actions = tabActionsMenu(keeping: index)
        while let item = actions.items.first {
            actions.removeItem(item)
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let path = currentTabsSnapshot[index].path
        guard let tab = manager?.tabs.first(where: { $0.path == path }) else { return nil }
        FileActions.shared.append(to: menu, files: [ReaderFile(tab: tab)], pathTitle: "Copy File Path")

        let reveal = NSMenuItem(title: "Reveal in Finder", action: #selector(ctxRevealInFinder(_:)), keyEquivalent: "")
        reveal.target = self
        reveal.representedObject = path
        menu.addItem(reveal)

        return menu
    }

    @objc private func ctxCloseTab(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String, let index = manager?.indexOfPath(path) else { return }
        onCloseTab?(index)
    }

    @objc private func ctxCloseOthers(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String, let index = manager?.indexOfPath(path) else { return }
        onCloseOtherTabs?(index)
    }

    @objc private func ctxRevealInFinder(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}

private final class TabPillContainerView: ReaderPressControl {
    let tabIndex: Int
    let isSelected: Bool
    weak var closeButton: NSButton?
    var context: (() -> NSMenu?)?

    init(tabIndex: Int, isSelected: Bool) {
        self.tabIndex = tabIndex
        self.isSelected = isSelected
        super.init(frame: .zero)
        setAccessibilityRole(.radioButton)
        setAccessibilityValue(NSNumber(value: isSelected))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 4, bounds.height > 4 else { return }
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        if isSelected {
            ReaderAppearance.drawActiveControl(in: bounds, radius: UIConstants.radiusRow, pixel: pixel)
        }
        if isHighlighted || hasKeyboardFocus {
            let inset = bounds.insetBy(dx: pixel, dy: pixel)
            let path = NSBezierPath(roundedRect: inset, xRadius: UIConstants.radiusRow, yRadius: UIConstants.radiusRow)
            if isHighlighted {
                NSColor.labelColor.withAlphaComponent(0.10).setFill()
                path.fill()
            }
            if hasKeyboardFocus {
                NSColor.secondaryLabelColor.setStroke()
                path.lineWidth = 1
                path.stroke()
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === closeButton ? hit : self
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event) }
        else { super.mouseDown(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = context?() { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = context?() else { return false }
        return menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
    }
}
