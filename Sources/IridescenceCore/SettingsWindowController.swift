import AppKit
import Foundation

// MARK: - Settings UI Primitives

/// Tab pill button in the Settings header with Reader-style active bezel, hover feedback, and custom icon+label layout.
@MainActor
private final class SettingsTabButton: NSButton {
    var isSelectedTab = false {
        didSet { needsDisplay = true }
    }
    var tabSymbol: NSImage? {
        didSet { needsDisplay = true }
    }

    private var hoverTrackingArea: NSTrackingArea?
    private var isHovered = false {
        didSet { if oldValue != isHovered { needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setButtonType(.momentaryChange)
        isBordered = false
        focusRingType = .none
        (cell as? NSButtonCell)?.highlightsBy = []
        (cell as? NSButtonCell)?.showsStateBy = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        if isSelectedTab {
            ReaderAppearance.drawActiveControl(in: bounds, radius: 8, pixel: pixel)
        } else if isHovered {
            ReaderAppearance.drawHover(in: bounds, radius: 8)
        }

        let tint: NSColor = isSelectedTab ? .labelColor : .secondaryLabelColor
        let textAttr = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11.0, weight: isSelectedTab ? .semibold : .medium),
            .foregroundColor: tint
        ])
        let textSize = textAttr.size()

        if let symbol = tabSymbol?.withSymbolConfiguration(.init(paletteColors: [tint])) ?? tabSymbol {
            let iconSize = symbol.size
            let spacing: CGFloat = 4.0
            let totalHeight = iconSize.height + spacing + textSize.height
            let topY = (bounds.height - totalHeight) / 2.0
            let iconRect = NSRect(
                x: (bounds.width - iconSize.width) / 2.0,
                y: topY,
                width: iconSize.width,
                height: iconSize.height
            )
            symbol.draw(in: iconRect)
            textAttr.draw(at: NSPoint(
                x: (bounds.width - textSize.width) / 2.0,
                y: topY + iconSize.height + spacing
            ))
        } else {
            textAttr.draw(at: NSPoint(
                x: (bounds.width - textSize.width) / 2.0,
                y: (bounds.height - textSize.height) / 2.0
            ))
        }
    }
}

/// Monochrome capsule toggle switch backed by `NSButton` so accessibility and UI tests remain native.
@MainActor
private final class SettingsToggleSwitch: NSButton {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setButtonType(.toggle)
        isBordered = false
        title = ""
        focusRingType = .none
        setAccessibilityRole(.checkBox)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 38, height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        let trackRect = bounds.insetBy(dx: 1, dy: 1)
        guard trackRect.width > 4, trackRect.height > 4 else { return }

        let isOn = (state == .on)
        let alpha: CGFloat = isEnabled ? 1.0 : 0.45
        let radius = trackRect.height / 2
        let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: radius, yRadius: radius)

        if isOn {
            NSColor.labelColor.withAlphaComponent(0.28 * alpha).setFill()
        } else {
            ReaderAppearance.railBezel.withAlphaComponent(alpha).setFill()
        }
        trackPath.fill()

        ReaderAppearance.hairline.withAlphaComponent(alpha).setStroke()
        trackPath.lineWidth = pixel
        trackPath.stroke()

        let knobInset: CGFloat = 2.5
        let knobDiameter = trackRect.height - knobInset * 2
        let knobX = isOn
            ? trackRect.maxX - knobInset - knobDiameter
            : trackRect.minX + knobInset
        let knobRect = NSRect(
            x: knobX,
            y: trackRect.minY + knobInset,
            width: knobDiameter,
            height: knobDiameter
        )

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 1.5
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25 * alpha)
        shadow.set()

        (isOn ? NSColor.white : NSColor.secondaryLabelColor).withAlphaComponent(alpha).setFill()
        NSBezierPath(ovalIn: knobRect).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Monochrome segmented rail matching the sidebar / reader chrome (1px hairline rail + elevated anthracite active pill).
@MainActor
private final class MonochromeSegmentedControl: NSControl {
    private let labels: [String]
    private let segmentWidths: [CGFloat]
    private var hoveredSegment: Int = -1 {
        didSet { if oldValue != hoveredSegment { needsDisplay = true } }
    }
    private var trackingArea: NSTrackingArea?

    var selectedSegment: Int = 0 {
        didSet {
            let clamped = min(max(selectedSegment, 0), max(0, labels.count - 1))
            if selectedSegment != clamped { selectedSegment = clamped }
            needsDisplay = true
        }
    }

    init(labels: [String], target: AnyObject?, action: Selector?) {
        self.labels = labels
        let font = NSFont.systemFont(ofSize: 12.0, weight: .medium)
        self.segmentWidths = labels.map { text in
            let w = (text as NSString).size(withAttributes: [.font: font]).width
            return ceil(w) + 20.0
        }
        super.init(frame: .zero)
        self.target = target
        self.action = action
        self.focusRingType = .none
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        let totalW = segmentWidths.reduce(0, +) + 4.0
        return NSSize(width: totalW, height: 28.0)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        hoveredSegment = segmentIndex(at: pt)
    }

    override func mouseExited(with event: NSEvent) {
        hoveredSegment = -1
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let idx = segmentIndex(at: pt)
        if idx >= 0, idx != selectedSegment {
            selectedSegment = idx
            if let action {
                _ = sendAction(action, to: target)
            }
        }
    }

    private func segmentRects() -> [NSRect] {
        let widths = segmentWidths
        let inner = bounds.insetBy(dx: 2, dy: 2)
        var x = inner.minX
        var rects: [NSRect] = []
        for w in widths {
            rects.append(NSRect(x: x, y: inner.minY, width: w, height: inner.height))
            x += w
        }
        return rects
    }

    private func segmentIndex(at point: NSPoint) -> Int {
        for (idx, rect) in segmentRects().enumerated() {
            if rect.contains(point) { return idx }
        }
        return -1
    }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        let railRect = bounds.insetBy(dx: pixel / 2, dy: pixel / 2)
        let railPath = NSBezierPath(roundedRect: railRect, xRadius: 7, yRadius: 7)
        ReaderAppearance.railBezel.setFill()
        railPath.fill()
        ReaderAppearance.hairline.setStroke()
        railPath.lineWidth = pixel
        railPath.stroke()

        let rects = segmentRects()
        for (idx, rect) in rects.enumerated() {
            let isSelected = (idx == selectedSegment)
            if isSelected {
                ReaderAppearance.drawActiveControl(in: rect, radius: 5, pixel: pixel)
            } else if idx == hoveredSegment {
                ReaderAppearance.drawHover(in: rect, radius: 5)
            }

            let font = NSFont.systemFont(ofSize: 12.0, weight: isSelected ? .medium : .regular)
            let color: NSColor = isSelected ? .labelColor : .secondaryLabelColor
            let attr = NSAttributedString(string: labels[idx], attributes: [
                .font: font,
                .foregroundColor: color
            ])
            let size = attr.size()
            attr.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
        }
    }
}

/// Monochrome action button matching sidebar/toolbar controls (elevated anthracite + 1px hairline border).
@MainActor
private final class MonochromeActionButton: NSButton {
    private var hoverTrackingArea: NSTrackingArea?
    private var isHovered = false {
        didSet { if oldValue != isHovered { needsDisplay = true } }
    }

    init(title: String, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        self.isBordered = false
        self.setButtonType(.momentaryChange)
        self.font = .systemFont(ofSize: 12.0, weight: .medium)
        self.contentTintColor = .labelColor
        self.focusRingType = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 24.0, height: 28.0)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        ReaderAppearance.drawActiveControl(in: bounds, radius: 6.5, pixel: pixel)
        if isEnabled {
            if isHighlighted {
                NSColor.labelColor.withAlphaComponent(0.10).setFill()
                NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).fill()
            } else if isHovered {
                ReaderAppearance.drawHover(in: bounds.insetBy(dx: 1, dy: 1), radius: 6)
            }
        }

        let attr = NSAttributedString(string: title, attributes: [
            .font: font ?? NSFont.systemFont(ofSize: 12.0, weight: .medium),
            .foregroundColor: isEnabled ? NSColor.labelColor : NSColor.disabledControlTextColor
        ])
        let size = attr.size()
        attr.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}

/// Monochrome capsule progress bar matching the Reader/Settings hairline aesthetic.
@MainActor
private final class MonochromeProgressBar: NSView {
    var progress: Double = 0 {
        didSet {
            let clamped = min(max(progress, 0.0), 1.0)
            if progress != clamped { progress = clamped }
            setAccessibilityValue(Int(round(progress * 100.0)))
            needsDisplay = true
        }
    }

    var isIndeterminate: Bool = false {
        didSet {
            if oldValue != isIndeterminate { needsDisplay = true }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityValue(0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 6.0)
    }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        let trackRect = bounds.insetBy(dx: pixel / 2, dy: pixel / 2)
        guard trackRect.width > 4, trackRect.height >= 2 else { return }

        let radius = trackRect.height / 2
        let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: radius, yRadius: radius)
        ReaderAppearance.railBezel.setFill()
        trackPath.fill()
        ReaderAppearance.hairline.setStroke()
        trackPath.lineWidth = pixel
        trackPath.stroke()

        let innerRect = trackRect.insetBy(dx: 1.0, dy: 1.0)
        guard innerRect.width > 2, innerRect.height > 1 else { return }
        let innerRadius = innerRect.height / 2

        if isIndeterminate {
            let barWidth = max(innerRect.height * 2, innerRect.width * 0.32)
            let barX = innerRect.minX + (innerRect.width - barWidth) * 0.5
            let barRect = NSRect(x: barX, y: innerRect.minY, width: barWidth, height: innerRect.height)
            NSColor.labelColor.withAlphaComponent(0.45).setFill()
            NSBezierPath(roundedRect: barRect, xRadius: innerRadius, yRadius: innerRadius).fill()
        } else if progress > 0 {
            let fillWidth = min(innerRect.width, max(innerRect.height, innerRect.width * progress))
            let fillRect = NSRect(x: innerRect.minX, y: innerRect.minY, width: fillWidth, height: innerRect.height)
            NSColor.labelColor.withAlphaComponent(0.55).setFill()
            NSBezierPath(roundedRect: fillRect, xRadius: innerRadius, yRadius: innerRadius).fill()
        }
    }
}

/// Rounded dark graphite surface card grouping related settings rows with 1px hairline borders.
@MainActor
private final class SettingsCardView: NSView {
    private let stack = NSStackView()
    private var separatorLines: [NSView] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.masksToBounds = true

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        refreshSurfaceColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshSurfaceColors()
    }

    private func refreshSurfaceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = ReaderAppearance.panel.withAlphaComponent(0.75).cgColor
            layer?.borderColor = ReaderAppearance.hairline.cgColor
            for line in separatorLines {
                line.layer?.backgroundColor = ReaderAppearance.hairline.cgColor
            }
        }
    }

    func addRow(_ row: NSView, isLast: Bool) {
        row.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        if !isLast {
            let dividerContainer = NSView()
            dividerContainer.translatesAutoresizingMaskIntoConstraints = false
            let line = NSView()
            line.wantsLayer = true
            line.translatesAutoresizingMaskIntoConstraints = false
            dividerContainer.addSubview(line)
            separatorLines.append(line)
            NSLayoutConstraint.activate([
                dividerContainer.heightAnchor.constraint(equalToConstant: 1),
                line.leadingAnchor.constraint(equalTo: dividerContainer.leadingAnchor, constant: 14),
                line.trailingAnchor.constraint(equalTo: dividerContainer.trailingAnchor, constant: -14),
                line.topAnchor.constraint(equalTo: dividerContainer.topAnchor),
                line.bottomAnchor.constraint(equalTo: dividerContainer.bottomAnchor)
            ])
            stack.addArrangedSubview(dividerContainer)
            dividerContainer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            refreshSurfaceColors()
        }
    }
}

/// Adaptive subtle footer surface matching the Command Palette footer treatment.
@MainActor
private final class SettingsFooterView: NSView {
    private let topBorder = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        topBorder.wantsLayer = true
        topBorder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topBorder)
        NSLayoutConstraint.activate([
            topBorder.topAnchor.constraint(equalTo: topAnchor),
            topBorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBorder.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBorder.heightAnchor.constraint(equalToConstant: 1)
        ])
        refreshColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    private func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = ReaderAppearance.canvas.withAlphaComponent(0.55).cgColor
            topBorder.layer?.backgroundColor = ReaderAppearance.hairline.cgColor
        }
    }
}

// MARK: - SettingsWindowController

/// Native 7-tab macOS Settings window (`General`, `Reading`, `Workspace`, `Index`, `Appearance`, `Advanced`, `Updates`)
/// styled with the Iridescence monochrome graphite design system, live `SettingsManager` synchronization, and `Restore Defaults`.
@MainActor
public final class SettingsWindowController: NSObject {
    public enum SettingsTab: Int, CaseIterable, Sendable {
        case general = 0
        case reading = 1
        case workspace = 2
        case index = 3
        case appearance = 4
        case advanced = 5
        case updates = 6
    }

    public static let shared = SettingsWindowController()

    public private(set) var window: NSWindow?
    public private(set) var activeTabIndex: Int = 0
    public var onSettingsChanged: (() -> Void)?
    public var onIndexingChanged: (() -> Void)?
    public var activeWorkspaceRootProvider: (() -> String?)?
    public var onRebuildIndexRequested: (() -> Void)?
    public var onCancelIndexRequested: (() -> Void)?
    public var onClearIndexCacheRequested: (() -> Void)?

    private var tabButtons: [SettingsTabButton] = []
    private var tabPanes: [NSView] = []

    // Controls kept for refreshing on Restore Defaults
    private var chkRestoreSession: NSButton?
    private var chkRememberRecents: NSButton?
    private var chkReopenClosed: NSButton?
    private var chkOpenNewTab: NSButton?

    private var segDisplayMode: MonochromeSegmentedControl?
    private var segZoomMode: MonochromeSegmentedControl?
    private var segHighlightColor: MonochromeSegmentedControl?
    private var chkRestorePos: NSButton?

    private var chkAutoReveal: NSButton?
    private var chkShowHidden: NSButton?
    private var chkDeepSearch: NSButton?
    private var chkRestoreWorkspaceDocument: NSButton?
    private var chkRestoreWorkspaceTabs: NSButton?

    // Index tab controls
    private var lblIndexStatus: NSTextField?
    private var badgeIndexPhase: MetadataBadge?
    private var progressIndexBar: MonochromeProgressBar?
    private var lblIndexDetail: NSTextField?
    private var lblIndexMetrics: NSTextField?
    private var lblIndexSecondaryMetrics: NSTextField?
    private var btnRebuildIndex: MonochromeActionButton?
    private var btnClearIndexCache: MonochromeActionButton?
    private var segIndexEngine: MonochromeSegmentedControl?
    private var segIndexSpeed: MonochromeSegmentedControl?
    private var segIndexMaxSize: MonochromeSegmentedControl?

    private var segAppearance: MonochromeSegmentedControl?

    private var chkAutoCopyOcr: NSButton?

    // Updates tab controls
    private var lblUpdateVersion: NSTextField?
    private var badgeUpdateChannel: MetadataBadge?
    private var lblUpdateStatus: NSTextField?
    private var lblUpdateLastChecked: NSTextField?
    private var btnCheckForUpdates: MonochromeActionButton?
    private var chkAutoCheckUpdates: NSButton?
    private var chkPrereleaseUpdates: NSButton?
    private var isObservingState = false

    private static let lastCheckDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    public override init() {
        super.init()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    public func showWindow(tabIndex: Int? = nil) {
        if window == nil {
            buildWindow()
        }
        if let idx = tabIndex {
            selectTab(index: idx)
        }
        WorkspaceIndex.shared.refreshCacheMetrics(workspaceRoot: activeWorkspaceRootProvider?())
        syncControlsFromSettings()
        if let win = window {
            WindowGeometry.sanitizeWindow(win, kind: .utility)
            win.makeKeyAndOrderFront(nil)
        }
    }

    private func buildWindow() {
        let rect = NSRect(x: 0, y: 0, width: 680, height: 596)
        let win = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Settings"
        win.titlebarAppearsTransparent = true
        win.isReleasedWhenClosed = false
        win.isOpaque = false
        win.backgroundColor = .clear
        win.center()

        let rootEffect = NSVisualEffectView(frame: rect)
        rootEffect.material = .underWindowBackground
        rootEffect.blendingMode = .behindWindow
        rootEffect.state = .followsWindowActiveState
        rootEffect.autoresizingMask = [.width, .height]

        // Top tab bar with 7 equal icon-above-label pills
        let tabBar = NSStackView()
        tabBar.orientation = .horizontal
        tabBar.distribution = .fillEqually
        tabBar.spacing = 6.0
        tabBar.translatesAutoresizingMaskIntoConstraints = false

        let tabDefs: [(title: String, symbol: String)] = [
            ("General", "gearshape"),
            ("Reading", "book"),
            ("Workspace", "folder"),
            ("Index", "doc.text.magnifyingglass"),
            ("Appearance", "paintbrush"),
            ("Advanced", "slider.horizontal.3"),
            ("Updates", "arrow.triangle.2.circlepath")
        ]

        tabButtons.removeAll()
        for (idx, def) in tabDefs.enumerated() {
            let btn = SettingsTabButton()
            btn.title = def.title
            btn.target = self
            btn.action = #selector(tabButtonClicked(_:))
            btn.setAccessibilityLabel(def.title)
            btn.setAccessibilityIdentifier("settings.tab.\(idx)")
            btn.tag = idx
            if let img = NSImage(systemSymbolName: def.symbol, accessibilityDescription: def.title) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 15.5, weight: .medium)
                btn.tabSymbol = img.withSymbolConfiguration(cfg) ?? img
            }
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.heightAnchor.constraint(equalToConstant: 54.0),
                btn.widthAnchor.constraint(greaterThanOrEqualToConstant: 80.0)
            ])
            tabButtons.append(btn)
            tabBar.addArrangedSubview(btn)
        }

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = ReaderAppearance.hairline.cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false

        let contentHost = NSView()
        contentHost.translatesAutoresizingMaskIntoConstraints = false

        let footerBar = SettingsFooterView()
        footerBar.translatesAutoresizingMaskIntoConstraints = false

        let footerHint = NSTextField(labelWithString: "Changes apply immediately")
        footerHint.font = .systemFont(ofSize: 11.5, weight: .regular)
        footerHint.textColor = .tertiaryLabelColor
        footerHint.translatesAutoresizingMaskIntoConstraints = false

        let restoreBtn = MonochromeActionButton(
            title: "Restore Defaults",
            target: self,
            action: #selector(restoreDefaultsClicked(_:))
        )
        restoreBtn.translatesAutoresizingMaskIntoConstraints = false

        footerBar.addSubview(footerHint)
        footerBar.addSubview(restoreBtn)

        tabPanes = [
            buildGeneralPane(),
            buildReadingPane(),
            buildWorkspacePane(),
            buildIndexPane(),
            buildAppearancePane(),
            buildAdvancedPane(),
            buildUpdatesPane()
        ]

        for pane in tabPanes {
            pane.translatesAutoresizingMaskIntoConstraints = false
            contentHost.addSubview(pane)
            NSLayoutConstraint.activate([
                pane.topAnchor.constraint(equalTo: contentHost.topAnchor, constant: 18.0),
                pane.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor, constant: 24.0),
                pane.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor, constant: -24.0),
                pane.bottomAnchor.constraint(lessThanOrEqualTo: contentHost.bottomAnchor, constant: -14.0)
            ])
        }

        rootEffect.addSubview(tabBar)
        rootEffect.addSubview(divider)
        rootEffect.addSubview(contentHost)
        rootEffect.addSubview(footerBar)

        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: rootEffect.topAnchor, constant: 42.0),
            tabBar.centerXAnchor.constraint(equalTo: rootEffect.centerXAnchor),
            tabBar.leadingAnchor.constraint(greaterThanOrEqualTo: rootEffect.leadingAnchor, constant: 20.0),
            tabBar.trailingAnchor.constraint(lessThanOrEqualTo: rootEffect.trailingAnchor, constant: -20.0),

            divider.topAnchor.constraint(equalTo: tabBar.bottomAnchor, constant: 10.0),
            divider.leadingAnchor.constraint(equalTo: rootEffect.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: rootEffect.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1.0),

            contentHost.topAnchor.constraint(equalTo: divider.bottomAnchor),
            contentHost.leadingAnchor.constraint(equalTo: rootEffect.leadingAnchor),
            contentHost.trailingAnchor.constraint(equalTo: rootEffect.trailingAnchor),
            contentHost.bottomAnchor.constraint(equalTo: footerBar.topAnchor),

            footerBar.leadingAnchor.constraint(equalTo: rootEffect.leadingAnchor),
            footerBar.trailingAnchor.constraint(equalTo: rootEffect.trailingAnchor),
            footerBar.bottomAnchor.constraint(equalTo: rootEffect.bottomAnchor),
            footerBar.heightAnchor.constraint(equalToConstant: 48.0),

            footerHint.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor, constant: 24.0),
            footerHint.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),

            restoreBtn.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor, constant: -20.0),
            restoreBtn.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor)
        ])

        win.contentView = rootEffect
        self.window = win
        if !isObservingState {
            isObservingState = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(updateStateDidChange(_:)),
                name: .iridescenceUpdateStateDidChange,
                object: SoftwareUpdateManager.shared
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(indexStateDidChange(_:)),
                name: .iridescenceIndexStateDidChange,
                object: WorkspaceIndex.shared
            )
        }
        selectTab(index: 0)
    }

    public func selectTab(index: Int) {
        let clamped = min(max(index, 0), max(0, tabPanes.count - 1))
        activeTabIndex = clamped
        for (i, pane) in tabPanes.enumerated() {
            pane.isHidden = (i != clamped)
        }
        for (i, btn) in tabButtons.enumerated() {
            let selected = (i == clamped)
            btn.contentTintColor = selected ? .labelColor : .secondaryLabelColor
            btn.font = .systemFont(ofSize: 11.0, weight: selected ? .semibold : .medium)
            btn.isSelectedTab = selected
            btn.setAccessibilityValue(selected ? 1 : 0)
        }
        if clamped == SettingsTab.index.rawValue {
            WorkspaceIndex.shared.refreshCacheMetrics(workspaceRoot: activeWorkspaceRootProvider?())
            syncIndexControls()
        }
    }

    @objc private func tabButtonClicked(_ sender: NSButton) {
        selectTab(index: sender.tag)
    }

    // MARK: - Row & Section Builders

    private func makeSectionHeader(_ title: String) -> NSTextField {
        let lbl = NSTextField(labelWithString: title)
        lbl.font = .systemFont(ofSize: 12.0, weight: .semibold)
        lbl.textColor = .secondaryLabelColor
        return lbl
    }

    private func makeDescriptionLabel(_ text: String) -> NSTextField {
        let lbl = NSTextField(wrappingLabelWithString: text)
        lbl.font = .systemFont(ofSize: 11.5, weight: .regular)
        lbl.textColor = .tertiaryLabelColor
        lbl.preferredMaxLayoutWidth = 560.0
        return lbl
    }

    private func makeToggleRow(_ title: String) -> (row: NSView, button: NSButton) {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: 13.0, weight: .regular)
        titleLbl.textColor = .labelColor
        titleLbl.lineBreakMode = .byTruncatingTail
        titleLbl.translatesAutoresizingMaskIntoConstraints = false

        let toggle = SettingsToggleSwitch(frame: .zero)
        toggle.target = self
        toggle.action = #selector(settingChanged(_:))
        toggle.setAccessibilityIdentifier(title)
        toggle.setAccessibilityLabel(title)
        toggle.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(titleLbl)
        row.addSubview(toggle)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 42.0),
            titleLbl.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14.0),
            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -12.0),
            titleLbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            toggle.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14.0),
            toggle.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])

        return (row, toggle)
    }

    private func makeControlRow(_ title: String, control: NSView) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: 13.0, weight: .regular)
        titleLbl.textColor = .labelColor
        titleLbl.translatesAutoresizingMaskIntoConstraints = false

        control.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(titleLbl)
        row.addSubview(control)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 44.0),
            titleLbl.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14.0),
            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -12.0),
            titleLbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            control.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14.0),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])

        return row
    }

    private func makeCard(rows: [NSView]) -> SettingsCardView {
        let card = SettingsCardView(frame: .zero)
        card.translatesAutoresizingMaskIntoConstraints = false
        for (idx, row) in rows.enumerated() {
            card.addRow(row, isLast: idx == rows.count - 1)
        }
        return card
    }

    private func makePaneStack() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10.0
        return stack
    }

    // MARK: - Tab Pane Builders

    private func buildGeneralPane() -> NSView {
        let stack = makePaneStack()
        stack.addArrangedSubview(makeSectionHeader("Startup & Documents"))

        let r1 = makeToggleRow("Restore previous session on launch")
        let r2 = makeToggleRow("Remember recent files and workspaces")
        let r3 = makeToggleRow("Allow reopening recently closed tabs (⇧⌘T)")
        let r4 = makeToggleRow("Open documents in a new tab by default")

        chkRestoreSession = r1.button
        chkRememberRecents = r2.button
        chkReopenClosed = r3.button
        chkOpenNewTab = r4.button

        let card = makeCard(rows: [r1.row, r2.row, r3.row, r4.row])
        stack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(makeDescriptionLabel("Workspace reopening and tab restoration can be configured in Workspace."))
        return stack
    }

    private func buildReadingPane() -> NSView {
        let stack = makePaneStack()
        stack.addArrangedSubview(makeSectionHeader("Default PDF Layout & Markup"))

        let segDM = MonochromeSegmentedControl(labels: ["Single Page", "Continuous", "Two-Up"], target: self, action: #selector(settingChanged(_:)))
        segDisplayMode = segDM
        let dmRow = makeControlRow("Default Display Mode", control: segDM)

        let segZM = MonochromeSegmentedControl(labels: ["Fit Width", "Actual Size (100%)"], target: self, action: #selector(settingChanged(_:)))
        segZoomMode = segZM
        let zmRow = makeControlRow("Default Zoom", control: segZM)

        let segHL = MonochromeSegmentedControl(labels: ["Yellow", "Green", "Blue", "Pink", "Orange"], target: self, action: #selector(settingChanged(_:)))
        segHighlightColor = segHL
        let hlRow = makeControlRow("Highlight Color", control: segHL)

        let rPos = makeToggleRow("Restore last reading page and zoom factor per document")
        chkRestorePos = rPos.button

        let card = makeCard(rows: [dmRow, zmRow, hlRow, rPos.row])
        stack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        return stack
    }

    private func buildWorkspacePane() -> NSView {
        let stack = makePaneStack()
        stack.addArrangedSubview(makeSectionHeader("Workspace Explorer"))

        let r1 = makeToggleRow("Automatically reveal active PDF in Workspace sidebar")
        let r2 = makeToggleRow("Show hidden files and dot-directories in Explorer")

        chkAutoReveal = r1.button
        chkShowHidden = r2.button

        let explorerCard = makeCard(rows: [r1.row, r2.row])
        stack.addArrangedSubview(explorerCard)
        explorerCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.setCustomSpacing(16.0, after: explorerCard)
        stack.addArrangedSubview(makeSectionHeader("Session Restoration"))

        let r4 = makeToggleRow("Reopen the last PDF in each workspace")
        let r5 = makeToggleRow("Restore previously open workspace tabs")
        chkRestoreWorkspaceDocument = r4.button
        chkRestoreWorkspaceTabs = r5.button

        let sessionCard = makeCard(rows: [r4.row, r5.row])
        stack.addArrangedSubview(sessionCard)
        sessionCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(makeDescriptionLabel("Workspace full-text indexing, live progress, and cache controls can be configured in Index."))
        return stack
    }

    private func buildIndexPane() -> NSView {
        let stack = makePaneStack()
        stack.addArrangedSubview(makeSectionHeader("Workspace Search Index"))

        // Row 1: Live indexing status, phase badge, progress bar, and detail line
        let statusRow = NSView()
        statusRow.translatesAutoresizingMaskIntoConstraints = false

        let statusLbl = NSTextField(labelWithString: "No workspace open")
        statusLbl.font = .systemFont(ofSize: 13.0, weight: .regular)
        statusLbl.textColor = .labelColor
        statusLbl.lineBreakMode = .byTruncatingTail
        statusLbl.setAccessibilityIdentifier("settings.index.status")
        statusLbl.translatesAutoresizingMaskIntoConstraints = false
        lblIndexStatus = statusLbl

        let phaseBadge = MetadataBadge(text: "Idle", style: .neutral, showsBackground: false, showsBorder: true)
        phaseBadge.setAccessibilityIdentifier("settings.index.badge")
        badgeIndexPhase = phaseBadge

        let progressBar = MonochromeProgressBar(frame: .zero)
        progressBar.setAccessibilityIdentifier("settings.index.progress")
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressIndexBar = progressBar

        let detailLbl = NSTextField(labelWithString: "Open a workspace folder to index PDFs for full-text search.")
        detailLbl.font = .systemFont(ofSize: 11.5, weight: .regular)
        detailLbl.textColor = .tertiaryLabelColor
        detailLbl.lineBreakMode = .byTruncatingMiddle
        detailLbl.setAccessibilityIdentifier("settings.index.detail")
        detailLbl.translatesAutoresizingMaskIntoConstraints = false
        lblIndexDetail = detailLbl

        statusRow.addSubview(statusLbl)
        statusRow.addSubview(phaseBadge)
        statusRow.addSubview(progressBar)
        statusRow.addSubview(detailLbl)

        NSLayoutConstraint.activate([
            statusRow.heightAnchor.constraint(equalToConstant: 72.0),

            statusLbl.topAnchor.constraint(equalTo: statusRow.topAnchor, constant: 10.0),
            statusLbl.leadingAnchor.constraint(equalTo: statusRow.leadingAnchor, constant: 14.0),
            statusLbl.trailingAnchor.constraint(lessThanOrEqualTo: phaseBadge.leadingAnchor, constant: -10.0),

            phaseBadge.centerYAnchor.constraint(equalTo: statusLbl.centerYAnchor),
            phaseBadge.trailingAnchor.constraint(equalTo: statusRow.trailingAnchor, constant: -14.0),

            progressBar.topAnchor.constraint(equalTo: statusLbl.bottomAnchor, constant: 9.0),
            progressBar.leadingAnchor.constraint(equalTo: statusRow.leadingAnchor, constant: 14.0),
            progressBar.trailingAnchor.constraint(equalTo: statusRow.trailingAnchor, constant: -14.0),
            progressBar.heightAnchor.constraint(equalToConstant: 6.0),

            detailLbl.topAnchor.constraint(equalTo: progressBar.bottomAnchor, constant: 7.0),
            detailLbl.leadingAnchor.constraint(equalTo: statusRow.leadingAnchor, constant: 14.0),
            detailLbl.trailingAnchor.constraint(equalTo: statusRow.trailingAnchor, constant: -14.0)
        ])

        // Row 2: Metrics summary + Rebuild / Stop and Clear Cache buttons
        let actionsRow = NSView()
        actionsRow.translatesAutoresizingMaskIntoConstraints = false

        let metricsLbl = NSTextField(labelWithString: "0 docs · 0 pages · 0 bytes cache")
        metricsLbl.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        metricsLbl.textColor = .secondaryLabelColor
        metricsLbl.lineBreakMode = .byTruncatingTail
        metricsLbl.setAccessibilityIdentifier("settings.index.metrics")
        lblIndexMetrics = metricsLbl

        let secondaryLbl = NSTextField(labelWithString: "Total cache on disk: 0 bytes")
        secondaryLbl.font = .systemFont(ofSize: 11.0, weight: .regular)
        secondaryLbl.textColor = .tertiaryLabelColor
        secondaryLbl.lineBreakMode = .byTruncatingTail
        secondaryLbl.setAccessibilityIdentifier("settings.index.secondaryMetrics")
        lblIndexSecondaryMetrics = secondaryLbl

        let metricsStack = NSStackView(views: [metricsLbl, secondaryLbl])
        metricsStack.orientation = .vertical
        metricsStack.alignment = .leading
        metricsStack.spacing = 2.0
        metricsStack.translatesAutoresizingMaskIntoConstraints = false

        let rebuildBtn = MonochromeActionButton(
            title: "Rebuild Index",
            target: self,
            action: #selector(rebuildOrStopIndexClicked(_:))
        )
        rebuildBtn.setAccessibilityIdentifier("settings.index.rebuildButton")
        rebuildBtn.setAccessibilityLabel("Rebuild Index")
        btnRebuildIndex = rebuildBtn

        let clearBtn = MonochromeActionButton(
            title: "Clear Cache",
            target: self,
            action: #selector(clearIndexCacheClicked(_:))
        )
        clearBtn.setAccessibilityIdentifier("settings.index.clearCacheButton")
        clearBtn.setAccessibilityLabel("Clear Cache")
        btnClearIndexCache = clearBtn

        let buttonsStack = NSStackView(views: [rebuildBtn, clearBtn])
        buttonsStack.orientation = .horizontal
        buttonsStack.alignment = .centerY
        buttonsStack.spacing = 8.0
        buttonsStack.translatesAutoresizingMaskIntoConstraints = false

        actionsRow.addSubview(metricsStack)
        actionsRow.addSubview(buttonsStack)

        NSLayoutConstraint.activate([
            actionsRow.heightAnchor.constraint(equalToConstant: 52.0),
            metricsStack.leadingAnchor.constraint(equalTo: actionsRow.leadingAnchor, constant: 14.0),
            metricsStack.trailingAnchor.constraint(lessThanOrEqualTo: buttonsStack.leadingAnchor, constant: -12.0),
            metricsStack.centerYAnchor.constraint(equalTo: actionsRow.centerYAnchor),
            buttonsStack.trailingAnchor.constraint(equalTo: actionsRow.trailingAnchor, constant: -14.0),
            buttonsStack.centerYAnchor.constraint(equalTo: actionsRow.centerYAnchor)
        ])

        let statusCard = makeCard(rows: [statusRow, actionsRow])
        stack.addArrangedSubview(statusCard)
        statusCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.setCustomSpacing(14.0, after: statusCard)
        stack.addArrangedSubview(makeSectionHeader("Indexing Parameters"))

        let rEnabled = makeToggleRow("Index workspace PDFs for text search")
        rEnabled.button.setAccessibilityIdentifier("settings.index.enabled")
        chkDeepSearch = rEnabled.button

        let segEngine = MonochromeSegmentedControl(
            labels: ["Auto", "Helper", "In-Process"],
            target: self,
            action: #selector(settingChanged(_:))
        )
        segEngine.setAccessibilityIdentifier("settings.index.engine")
        segIndexEngine = segEngine
        let engineRow = makeControlRow("Indexing Engine", control: segEngine)

        let segSpeed = MonochromeSegmentedControl(
            labels: ["Adaptive", "Eco", "Balanced", "Max"],
            target: self,
            action: #selector(settingChanged(_:))
        )
        segSpeed.setAccessibilityIdentifier("settings.index.speed")
        segIndexSpeed = segSpeed
        let speedRow = makeControlRow("Indexing Speed", control: segSpeed)

        let segMaxSize = MonochromeSegmentedControl(
            labels: ["Unlimited", "25 MB", "100 MB", "250 MB"],
            target: self,
            action: #selector(settingChanged(_:))
        )
        segMaxSize.setAccessibilityIdentifier("settings.index.maxSize")
        segIndexMaxSize = segMaxSize
        let maxSizeRow = makeControlRow("Max File Size", control: segMaxSize)

        let paramsCard = makeCard(rows: [rEnabled.row, engineRow, speedRow, maxSizeRow])
        stack.addArrangedSubview(paramsCard)
        paramsCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(makeDescriptionLabel("Indexes run in the background and skip iCloud-only files without triggering downloads. Engine and speed settings apply on the next indexing pass."))
        return stack
    }

    private func buildAppearancePane() -> NSView {
        let stack = makePaneStack()
        stack.addArrangedSubview(makeSectionHeader("Theme"))

        let segApp = MonochromeSegmentedControl(labels: ["System", "Light", "Dark"], target: self, action: #selector(settingChanged(_:)))
        segAppearance = segApp
        let appRow = makeControlRow("Appearance", control: segApp)

        let card = makeCard(rows: [appRow])
        stack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        return stack
    }

    private func buildAdvancedPane() -> NSView {
        let stack = makePaneStack()
        stack.addArrangedSubview(makeSectionHeader("Vision OCR & Diagnostics"))

        let rOcr = makeToggleRow("Automatically copy extracted OCR text to clipboard")
        chkAutoCopyOcr = rOcr.button

        let openIndexBtn = MonochromeActionButton(
            title: "Open Index Settings…",
            target: self,
            action: #selector(openIndexTabClicked(_:))
        )
        let cacheRow = makeControlRow("Workspace Search Index", control: openIndexBtn)

        let card = makeCard(rows: [rOcr.row, cacheRow])
        stack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(makeDescriptionLabel("Safety Invariant: /Documents/MASTER read-only protection is permanently active."))
        return stack
    }

    private func buildUpdatesPane() -> NSView {
        let stack = makePaneStack()
        stack.addArrangedSubview(makeSectionHeader("Software Update"))

        // Row 1: Current version, build number, and active update channel badge
        let versionRow = NSView()
        versionRow.translatesAutoresizingMaskIntoConstraints = false
        let versionTitle = NSTextField(labelWithString: "Current Version")
        versionTitle.font = .systemFont(ofSize: 13.0, weight: .regular)
        versionTitle.textColor = .labelColor
        versionTitle.translatesAutoresizingMaskIntoConstraints = false

        let versionValue = NSTextField(labelWithString: "")
        versionValue.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        versionValue.textColor = .secondaryLabelColor
        versionValue.setAccessibilityIdentifier("settings.updates.version")
        versionValue.translatesAutoresizingMaskIntoConstraints = false
        lblUpdateVersion = versionValue

        let channelBadge = MetadataBadge(text: "Stable", style: .neutral, showsBackground: false, showsBorder: true)
        channelBadge.setAccessibilityIdentifier("settings.updates.channel")
        badgeUpdateChannel = channelBadge

        let versionTrail = NSStackView(views: [versionValue, channelBadge])
        versionTrail.orientation = .horizontal
        versionTrail.alignment = .centerY
        versionTrail.spacing = 8.0
        versionTrail.translatesAutoresizingMaskIntoConstraints = false

        versionRow.addSubview(versionTitle)
        versionRow.addSubview(versionTrail)
        NSLayoutConstraint.activate([
            versionRow.heightAnchor.constraint(equalToConstant: 44.0),
            versionTitle.leadingAnchor.constraint(equalTo: versionRow.leadingAnchor, constant: 14.0),
            versionTitle.trailingAnchor.constraint(lessThanOrEqualTo: versionTrail.leadingAnchor, constant: -12.0),
            versionTitle.centerYAnchor.constraint(equalTo: versionRow.centerYAnchor),
            versionTrail.trailingAnchor.constraint(equalTo: versionRow.trailingAnchor, constant: -14.0),
            versionTrail.centerYAnchor.constraint(equalTo: versionRow.centerYAnchor)
        ])

        // Row 2: Update status, last successful check, and Check for Updates… action button
        let statusRow = NSView()
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        let statusLbl = NSTextField(labelWithString: "You're up to date.")
        statusLbl.font = .systemFont(ofSize: 13.0, weight: .regular)
        statusLbl.textColor = .labelColor
        statusLbl.lineBreakMode = .byTruncatingTail
        statusLbl.setAccessibilityIdentifier("settings.updates.status")
        lblUpdateStatus = statusLbl

        let lastCheckedLbl = NSTextField(labelWithString: "Last checked: Never")
        lastCheckedLbl.font = .systemFont(ofSize: 11.5, weight: .regular)
        lastCheckedLbl.textColor = .tertiaryLabelColor
        lastCheckedLbl.lineBreakMode = .byTruncatingTail
        lastCheckedLbl.setAccessibilityIdentifier("settings.updates.lastChecked")
        lblUpdateLastChecked = lastCheckedLbl

        let statusTextStack = NSStackView(views: [statusLbl, lastCheckedLbl])
        statusTextStack.orientation = .vertical
        statusTextStack.alignment = .leading
        statusTextStack.spacing = 2.0
        statusTextStack.translatesAutoresizingMaskIntoConstraints = false

        let checkBtn = MonochromeActionButton(
            title: "Check for Updates…",
            target: self,
            action: #selector(checkForUpdatesClicked(_:))
        )
        checkBtn.setAccessibilityIdentifier("settings.updates.checkButton")
        checkBtn.setAccessibilityLabel("Check for Updates…")
        checkBtn.translatesAutoresizingMaskIntoConstraints = false
        btnCheckForUpdates = checkBtn

        statusRow.addSubview(statusTextStack)
        statusRow.addSubview(checkBtn)
        NSLayoutConstraint.activate([
            statusRow.heightAnchor.constraint(equalToConstant: 54.0),
            statusTextStack.leadingAnchor.constraint(equalTo: statusRow.leadingAnchor, constant: 14.0),
            statusTextStack.trailingAnchor.constraint(lessThanOrEqualTo: checkBtn.leadingAnchor, constant: -12.0),
            statusTextStack.centerYAnchor.constraint(equalTo: statusRow.centerYAnchor),
            checkBtn.trailingAnchor.constraint(equalTo: statusRow.trailingAnchor, constant: -14.0),
            checkBtn.centerYAnchor.constraint(equalTo: statusRow.centerYAnchor)
        ])

        // Row 3 & Row 4: Automatic checks & Pre-release channel toggles
        let rAuto = makeToggleRow("Automatically check for updates")
        rAuto.button.action = #selector(updatePreferenceChanged(_:))
        rAuto.button.setAccessibilityIdentifier("settings.updates.autoCheck")
        chkAutoCheckUpdates = rAuto.button

        let rBeta = makeToggleRow("Receive pre-release updates")
        rBeta.button.action = #selector(updatePreferenceChanged(_:))
        rBeta.button.setAccessibilityIdentifier("settings.updates.prerelease")
        chkPrereleaseUpdates = rBeta.button

        let card = makeCard(rows: [versionRow, statusRow, rAuto.row, rBeta.row])
        stack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(makeDescriptionLabel("Get early access to upcoming features and improvements. Pre-release versions may be less stable."))
        return stack
    }

    // MARK: - Sync & Callbacks

    public func syncControlsFromSettings() {
        let s = SettingsManager.shared
        chkRestoreSession?.state = s.restoreSession ? .on : .off
        chkRememberRecents?.state = s.rememberRecents ? .on : .off
        chkReopenClosed?.state = s.reopenClosedTabs ? .on : .off
        chkOpenNewTab?.state = s.openInNewTab ? .on : .off

        segDisplayMode?.selectedSegment = s.defaultDisplayMode
        segZoomMode?.selectedSegment = s.defaultZoomMode
        segHighlightColor?.selectedSegment = s.defaultHighlightColorIndex
        chkRestorePos?.state = s.restoreReadingPos ? .on : .off

        chkAutoReveal?.state = s.autoRevealSidebar ? .on : .off
        chkShowHidden?.state = s.showHiddenFiles ? .on : .off
        chkDeepSearch?.state = s.deepWorkspaceSearch ? .on : .off
        chkRestoreWorkspaceDocument?.state = s.restoreWorkspaceDocument ? .on : .off
        chkRestoreWorkspaceTabs?.state = s.restoreWorkspaceTabs ? .on : .off

        segAppearance?.selectedSegment = s.appearanceMode
        chkAutoCopyOcr?.state = s.autoCopyOcr ? .on : .off
        syncIndexControls()
        syncUpdateControls()
    }

    public func syncIndexControls() {
        let s = SettingsManager.shared
        let enabled = s.deepWorkspaceSearch
        chkDeepSearch?.state = enabled ? .on : .off
        segIndexEngine?.selectedSegment = s.indexingEngineMode
        segIndexSpeed?.selectedSegment = s.indexingPerformanceMode
        segIndexMaxSize?.selectedSegment = Self.maxSizeSegmentIndex(forMB: s.indexMaxFileSizeMB)

        segIndexEngine?.isEnabled = enabled
        segIndexSpeed?.isEnabled = enabled
        segIndexMaxSize?.isEnabled = enabled

        let snap = WorkspaceIndex.shared.snapshot
        let activeRoot = activeWorkspaceRootProvider?() ?? snap.workspaceRoot
        let rootName = activeRoot.map { UIConstants.fastLastPathComponent($0) }

        let statusText: String
        let badgeText: String
        let badgeStyle: MetadataBadge.Style
        var progressValue = snap.progressFraction
        var indeterminate = false

        if !enabled {
            statusText = "Workspace indexing is disabled"
            badgeText = "Disabled"
            badgeStyle = .neutral
            progressValue = 0.0
        } else {
            switch snap.phase {
            case .disabled:
                statusText = "Workspace indexing is disabled"
                badgeText = "Disabled"
                badgeStyle = .neutral
                progressValue = 0.0
            case .idle:
                statusText = activeRoot == nil ? "No workspace open" : "Ready to index"
                badgeText = "Idle"
                badgeStyle = .neutral
                progressValue = 0.0
            case .scanning:
                statusText = "Scanning workspace PDFs…"
                badgeText = "Scanning"
                badgeStyle = .neutral
                indeterminate = true
            case .loadingCache:
                statusText = "Loading index cache…"
                badgeText = "Loading"
                badgeStyle = .neutral
                indeterminate = snap.totalFiles == 0
            case .indexing:
                if snap.totalFiles > 0 {
                    let pct = Int(round(snap.progressFraction * 100.0))
                    statusText = "Indexing \(snap.processedFiles) of \(snap.totalFiles) PDFs (\(pct)%)"
                } else {
                    statusText = "Indexing workspace PDFs…"
                    indeterminate = true
                }
                badgeText = snap.engine == .helper ? "Helper" : "Indexing"
                badgeStyle = .neutral
            case .finalizing:
                statusText = "Finalizing memory-mapped index…"
                badgeText = "Finalizing"
                badgeStyle = .neutral
                progressValue = 1.0
            case .ready:
                if let rootName, !rootName.isEmpty {
                    statusText = "\(rootName) indexed"
                } else {
                    statusText = "Workspace indexed"
                }
                badgeText = "Ready"
                badgeStyle = .neutral
                progressValue = snap.totalFiles > 0 ? 1.0 : 0.0
            case .cancelled:
                statusText = "Indexing stopped"
                badgeText = "Stopped"
                badgeStyle = .neutral
            case .failed:
                statusText = snap.errorMessage ?? "Indexing failed"
                badgeText = "Error"
                badgeStyle = .error
            }
        }

        lblIndexStatus?.stringValue = statusText
        badgeIndexPhase?.style = badgeStyle
        badgeIndexPhase?.stringValue = badgeText
        progressIndexBar?.isIndeterminate = indeterminate
        progressIndexBar?.progress = progressValue

        var detailParts: [String] = []
        if snap.isBusy, let fileName = snap.currentFileName, !fileName.isEmpty {
            detailParts.append("Current: \(fileName)")
        } else if let rootName, !rootName.isEmpty {
            detailParts.append("Workspace: \(rootName)")
        } else {
            detailParts.append("Open a workspace folder to index PDFs for full-text search.")
        }
        if snap.phase == .ready {
            detailParts.append("Engine: \(snap.engine.displayName)")
            if let completedAt = snap.lastCompletedAt {
                detailParts.append("Last indexed: \(Self.lastCheckDateFormatter.string(from: completedAt))")
            }
        }
        lblIndexDetail?.stringValue = detailParts.joined(separator: " · ")

        let wsCacheStr = Self.formatByteCount(snap.workspaceCacheBytes)
        lblIndexMetrics?.stringValue = "\(snap.indexedDocuments) docs · \(snap.indexedPages) pages · \(wsCacheStr) cache"

        var secondaryParts: [String] = ["Total cache on disk: \(Self.formatByteCount(snap.totalCacheBytes))"]
        if snap.cachedFiles > 0 || snap.parsedFiles > 0 {
            secondaryParts.append("\(snap.cachedFiles) cached, \(snap.parsedFiles) parsed")
        }
        if snap.skippedCloudFiles > 0 {
            secondaryParts.append("\(snap.skippedCloudFiles) iCloud skipped")
        }
        if snap.skippedOversizedFiles > 0 {
            secondaryParts.append("\(snap.skippedOversizedFiles) oversized skipped")
        }
        lblIndexSecondaryMetrics?.stringValue = secondaryParts.joined(separator: " · ")

        if snap.isBusy {
            btnRebuildIndex?.title = "Stop"
            btnRebuildIndex?.setAccessibilityLabel("Stop Indexing")
            btnRebuildIndex?.isEnabled = true
        } else {
            btnRebuildIndex?.title = "Rebuild Index"
            btnRebuildIndex?.setAccessibilityLabel("Rebuild Index")
            btnRebuildIndex?.isEnabled = enabled && activeRoot != nil
        }
        btnRebuildIndex?.invalidateIntrinsicContentSize()
        btnRebuildIndex?.needsLayout = true
        btnRebuildIndex?.needsDisplay = true

        btnClearIndexCache?.isEnabled = !snap.isBusy
    }

    private static func formatByteCount(_ bytes: UInt64) -> String {
        if bytes == 0 { return "0 bytes" }
        return ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .file)
    }

    private static func maxSizeSegmentIndex(forMB mb: Int) -> Int {
        switch mb {
        case 25: return 1
        case 100: return 2
        case 250: return 3
        default: return 0
        }
    }

    private static func maxSizeMB(forSegment index: Int) -> Int {
        switch index {
        case 1: return 25
        case 2: return 100
        case 3: return 250
        default: return 0
        }
    }

    public func syncUpdateControls() {
        let mgr = SoftwareUpdateManager.shared
        lblUpdateVersion?.stringValue = "\(mgr.appVersionString) (Build \(mgr.appBuildString))"
        badgeUpdateChannel?.stringValue = mgr.channel.displayName
        lblUpdateStatus?.stringValue = mgr.status.summaryText
        if let lastDate = mgr.lastUpdateCheckDate {
            lblUpdateLastChecked?.stringValue = "Last checked: \(Self.lastCheckDateFormatter.string(from: lastDate))"
        } else {
            lblUpdateLastChecked?.stringValue = "Last checked: Never"
        }
        let unavailable = mgr.status.isUnavailable
        btnCheckForUpdates?.isEnabled = mgr.canCheckForUpdates
        chkAutoCheckUpdates?.state = mgr.automaticallyChecksForUpdates ? .on : .off
        chkAutoCheckUpdates?.isEnabled = !unavailable
        chkPrereleaseUpdates?.state = (mgr.channel == .prerelease) ? .on : .off
        chkPrereleaseUpdates?.isEnabled = !unavailable
    }

    @objc private func updateStateDidChange(_ notification: Notification) {
        guard window?.isVisible == true else { return }
        syncUpdateControls()
    }

    @objc private func indexStateDidChange(_ notification: Notification) {
        guard window?.isVisible == true else { return }
        syncIndexControls()
    }

    @objc private func openIndexTabClicked(_ sender: Any?) {
        selectTab(index: SettingsTab.index.rawValue)
    }

    @objc private func rebuildOrStopIndexClicked(_ sender: Any?) {
        if WorkspaceIndex.shared.snapshot.isBusy {
            if let onCancelIndexRequested {
                onCancelIndexRequested()
            } else {
                WorkspaceIndex.shared.cancelActiveIndexing(workspaceRoot: activeWorkspaceRootProvider?())
            }
        } else {
            onRebuildIndexRequested?()
        }
        syncIndexControls()
    }

    @objc private func checkForUpdatesClicked(_ sender: Any?) {
        SoftwareUpdateManager.shared.checkForUpdates(sender)
    }

    @objc private func updatePreferenceChanged(_ sender: Any?) {
        let mgr = SoftwareUpdateManager.shared
        let autoOn = chkAutoCheckUpdates.map { $0.state == .on }
        let betaOn = chkPrereleaseUpdates.map { $0.state == .on }
        if let autoOn, mgr.automaticallyChecksForUpdates != autoOn {
            mgr.automaticallyChecksForUpdates = autoOn
        }
        if let betaOn {
            mgr.channel = betaOn ? .prerelease : .stable
        }
        syncUpdateControls()
    }

    @objc private func settingChanged(_ sender: Any?) {
        let s = SettingsManager.shared
        let previousIndexing = s.deepWorkspaceSearch
        let previousMaxSize = s.indexMaxFileSizeMB
        if let c = chkRestoreSession { s.restoreSession = (c.state == .on) }
        if let c = chkRememberRecents { s.rememberRecents = (c.state == .on) }
        if let c = chkReopenClosed { s.reopenClosedTabs = (c.state == .on) }
        if let c = chkOpenNewTab { s.openInNewTab = (c.state == .on) }

        if let seg = segDisplayMode, seg.selectedSegment >= 0 { s.defaultDisplayMode = seg.selectedSegment }
        if let seg = segZoomMode, seg.selectedSegment >= 0 { s.defaultZoomMode = seg.selectedSegment }
        if let seg = segHighlightColor, seg.selectedSegment >= 0 { s.defaultHighlightColorIndex = seg.selectedSegment }
        if let c = chkRestorePos { s.restoreReadingPos = (c.state == .on) }

        if let c = chkAutoReveal { s.autoRevealSidebar = (c.state == .on) }
        if let c = chkShowHidden { s.showHiddenFiles = (c.state == .on) }
        if let c = chkDeepSearch { s.deepWorkspaceSearch = (c.state == .on) }
        if let seg = segIndexEngine, seg.selectedSegment >= 0 { s.indexingEngineMode = seg.selectedSegment }
        if let seg = segIndexSpeed, seg.selectedSegment >= 0 { s.indexingPerformanceMode = seg.selectedSegment }
        if let seg = segIndexMaxSize, seg.selectedSegment >= 0 { s.indexMaxFileSizeMB = Self.maxSizeMB(forSegment: seg.selectedSegment) }
        if let c = chkRestoreWorkspaceDocument { s.restoreWorkspaceDocument = (c.state == .on) }
        if let c = chkRestoreWorkspaceTabs { s.restoreWorkspaceTabs = (c.state == .on) }

        if let seg = segAppearance, seg.selectedSegment >= 0 { s.appearanceMode = seg.selectedSegment }
        if let c = chkAutoCopyOcr { s.autoCopyOcr = (c.state == .on) }

        s.applySavedAppearance()
        onSettingsChanged?()
        if previousIndexing != s.deepWorkspaceSearch || previousMaxSize != s.indexMaxFileSizeMB {
            onIndexingChanged?()
        }
        syncIndexControls()
    }

    @objc private func restoreDefaultsClicked(_ sender: Any?) {
        let previousIndexing = SettingsManager.shared.deepWorkspaceSearch
        let previousMaxSize = SettingsManager.shared.indexMaxFileSizeMB
        SettingsManager.shared.restoreAllDefaults()
        SettingsManager.shared.applySavedAppearance()
        SoftwareUpdateManager.shared.resetPreferencesToDefaults()
        syncControlsFromSettings()
        onSettingsChanged?()
        if previousIndexing != SettingsManager.shared.deepWorkspaceSearch || previousMaxSize != SettingsManager.shared.indexMaxFileSizeMB {
            onIndexingChanged?()
        }
    }

    @objc private func clearIndexCacheClicked(_ sender: Any?) {
        if let onClearIndexCacheRequested {
            onClearIndexCacheRequested()
        } else {
            WorkspaceIndex.shared.clearAllCaches(
                workspaceRoot: activeWorkspaceRootProvider?(),
                isEnabled: SettingsManager.shared.deepWorkspaceSearch
            )
            AppLogger.shared.log(.workspace, "Cleared workspace search index cache")
            onIndexingChanged?()
        }
        syncIndexControls()
    }
}
