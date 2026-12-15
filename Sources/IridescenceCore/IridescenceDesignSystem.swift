import AppKit
import Foundation

/// Neutral chrome colors for both appearances. Labels keep AppKit's semantic colors.
public enum ReaderAppearance {
    private static func color(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            color(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        }
    }

    public static let canvas = adaptive(light: 0xEBEBEB, dark: 0x191919)
    static let paneHeaderHeight: CGFloat = 40
    static let paneControlHeight: CGFloat = 28
    static let panel = adaptive(light: 0xF1F2F3, dark: 0x202020)
    static let activeTab = adaptive(light: 0xFFFFFF, dark: 0x2C2C2C)
    static let hairline = adaptive(light: 0xD6D6D6, dark: 0x333333)
    static let neutralControlFill = adaptive(light: 0xDEDEDE, dark: 0x353535)
    static let thumbnailOutline = adaptive(light: 0x343434, dark: 0xB6B6B6)
    static let thumbnailBadge = color(0x343434)
    static let railSurface = adaptive(light: 0xF1F2F3, dark: 0x262728)
    static let railBezel = adaptive(light: 0xFAFAFA, dark: 0x1E1F20)
    static let railBezelEdge = adaptive(light: 0xCACCCE, dark: 0x3A3B3D)
    static let railSelected = adaptive(light: 0xFFFFFF, dark: 0x4A4B4D)

    @MainActor
    static func drawRailBezel(in rect: NSRect, selected: Bool, pixel: CGFloat, circular: Bool = false) {
        guard rect.width > pixel, rect.height > pixel else { return }
        let inset = rect.insetBy(dx: pixel / 2, dy: pixel / 2)
        let radius = inset.height / 2
        let path: NSBezierPath
        if circular {
            let diameter = min(inset.width, inset.height)
            path = NSBezierPath(ovalIn: NSRect(x: inset.midX - diameter / 2, y: inset.midY - diameter / 2,
                                               width: diameter, height: diameter))
        } else {
            path = NSBezierPath(roundedRect: inset, xRadius: radius, yRadius: radius)
        }
        (selected ? railSelected : railBezel).setFill()
        path.fill()
        (NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? NSColor.secondaryLabelColor : railBezelEdge).setStroke()
        path.lineWidth = pixel
        path.stroke()
    }

    @MainActor
    static func drawActiveControl(in rect: NSRect, radius: CGFloat, pixel: CGFloat) {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: pixel / 2, dy: pixel / 2),
                               xRadius: radius, yRadius: radius)
        activeTab.setFill()
        path.fill()
        let border: NSColor = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            ? .secondaryLabelColor : hairline
        border.setStroke()
        path.lineWidth = pixel
        path.stroke()
    }

    @MainActor
    static func applyPanelBackground(to view: NSView, color: NSColor) {
        let surface = NSBox()
        surface.boxType = .custom
        surface.borderWidth = 0
        surface.fillColor = color
        surface.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(surface, positioned: .below, relativeTo: nil)
        NSLayoutConstraint.activate([
            surface.topAnchor.constraint(equalTo: view.topAnchor),
            surface.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            surface.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }

    @MainActor
    public static func drawSelection(in rect: NSRect, radius: CGFloat, emphasized: Bool = true) {
        guard rect.width > 4, rect.height > 4 else { return }
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let color: NSColor = emphasized ? .labelColor : .secondaryLabelColor
        color.withAlphaComponent(highContrast ? 0.28 : 0.14).setFill()
        path.fill()
        if highContrast {
            color.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }

    @MainActor
    public static func drawHover(in rect: NSRect, radius: CGFloat) {
        guard rect.width > 4, rect.height > 4 else { return }
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }
}

@MainActor
private final class ReaderChromeCell: NSButtonCell {
    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {
        isHighlighted = flag
        controlView.needsDisplay = true
        controlView.displayIfNeeded()
    }
}

/// A native button with the same neutral active treatment in the rail and inspector.
@MainActor
class ReaderChromeButton: NSButton {
    var isActive = false {
        didSet { needsDisplay = true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        cell = ReaderChromeCell(textCell: "")
        setButtonType(.momentaryChange)
        isBordered = false
        (cell as? NSButtonCell)?.highlightsBy = []
        (cell as? NSButtonCell)?.showsStateBy = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override var isHighlighted: Bool {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        if isActive {
            ReaderAppearance.drawActiveControl(in: bounds, radius: 5, pixel: pixel)
        }
        if isEnabled && isHighlighted {
            NSGraphicsContext.saveGraphicsState()
            if let group = superview as? ReaderRailGroup {
                let clip = convert(group.bounds, from: group).insetBy(dx: pixel + 1, dy: pixel + 1)
                NSBezierPath(roundedRect: clip, xRadius: clip.height / 2, yRadius: clip.height / 2).addClip()
            }
            NSColor.labelColor.withAlphaComponent(0.13).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 5, yRadius: 5).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        super.draw(dirtyRect)
    }

}

@MainActor
class ReaderPressControl: NSControl {
    override init(frame: NSRect) {
        super.init(frame: frame)
        // Keep native target/action and enabled state without NSButton's hover treatment.
        cell = NSActionCell()
        focusRingType = .none
        cell?.focusRingType = .none
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool {
        isEnabled
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            updatePressAppearance()
        }
    }

    func updatePressAppearance() {
        needsDisplay = true
        displayIfNeeded()
    }

    private(set) var showsKeyboardFocus = false

    override func becomeFirstResponder() -> Bool {
        let event = NSApp.currentEvent
        showsKeyboardFocus = event?.type == .keyDown && event?.modifierFlags.contains(.command) == false
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        showsKeyboardFocus = false
        needsDisplay = true
        return super.resignFirstResponder()
    }

    var hasKeyboardFocus: Bool {
        showsKeyboardFocus && window?.isKeyWindow == true && window?.firstResponder === self
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        trackMousePress {
            window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]).map { next in
                (next.type, convert(next.locationInWindow, from: nil))
            }
        }
    }

    func trackMousePress(nextEvent: () -> (type: NSEvent.EventType, location: NSPoint)?) {
        guard isEnabled else { return }
        showsKeyboardFocus = false
        isHighlighted = true
        defer { isHighlighted = false }
        while let next = nextEvent() {
            let inside = bounds.contains(next.location)
            if next.type == .leftMouseUp {
                isHighlighted = false
                if inside { performClick(nil) }
                return
            }
            isHighlighted = inside
        }
    }

    override func keyDown(with event: NSEvent) {
        showsKeyboardFocus = true
        needsDisplay = true
        if event.charactersIgnoringModifiers == " " || event.charactersIgnoringModifiers == "\r" {
            performClick(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    override func performClick(_ sender: Any?) {
        guard isEnabled, let action else { return }
        _ = sendAction(action, to: target)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, action != nil else { return false }
        performClick(nil)
        return true
    }
}

@MainActor
final class ReaderRailControl: ReaderPressControl {
    var isRound = false
    var symbol: NSImage? {
        didSet { needsDisplay = true }
    }
    var secondarySymbol: NSImage? {
        didSet { needsDisplay = true }
    }
    var title = "" {
        didSet { needsDisplay = true }
    }
    var isActive = false {
        didSet { needsDisplay = true }
    }

    var sidebarOpenSymbol: NSImage?
    var displayedSymbol: NSImage? { isActive ? sidebarOpenSymbol ?? symbol : symbol }
    private var sidebarTrackingArea: NSTrackingArea?
    private var isHoveringSidebar = false {
        didSet { if oldValue != isHoveringSidebar { needsDisplay = true } }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let sidebarTrackingArea { removeTrackingArea(sidebarTrackingArea) }
        guard sidebarOpenSymbol != nil else {
            sidebarTrackingArea = nil
            return
        }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        sidebarTrackingArea = area
        if let window, window.isKeyWindow {
            isHoveringSidebar = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        } else {
            isHoveringSidebar = false
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHoveringSidebar = true
    }

    override func mouseExited(with event: NSEvent) {
        isHoveringSidebar = false
    }

    override func updatePressAppearance() {
        guard let group = superview as? ReaderRailGroup else {
            super.updatePressAppearance()
            return
        }
        needsDisplay = true
        group.needsDisplay = true
        group.displayIfNeeded()
    }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        if isRound && sidebarOpenSymbol == nil {
            ReaderAppearance.drawRailBezel(in: bounds, selected: isActive, pixel: pixel, circular: true)
        }
        if (isHighlighted || isHoveringSidebar) && !(superview is ReaderRailGroup) {
            let diameter = max(0, min(bounds.width, bounds.height) - 2 * pixel)
            let circle = NSRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2,
                                width: diameter, height: diameter)
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.13 : 0.07).setFill()
            NSBezierPath(ovalIn: circle).fill()
        }
        if hasKeyboardFocus {
            let frame = bounds.insetBy(dx: 2, dy: 2)
            let path = isRound ? NSBezierPath(ovalIn: frame) : NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6)
            NSColor.secondaryLabelColor.setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        let tint: NSColor = !isEnabled ? .disabledControlTextColor
            : sidebarOpenSymbol != nil && !isActive && !isHighlighted && !isHoveringSidebar ? .secondaryLabelColor : .labelColor
        if let symbol = displayedSymbol {
            let images = [symbol, secondarySymbol].compactMap { $0 }
                .map { $0.withSymbolConfiguration(.init(paletteColors: [tint])) ?? $0 }
            let spacing: CGFloat = 4
            let width = images.reduce(0) { $0 + $1.size.width } + CGFloat(images.count - 1) * spacing
            var x = bounds.midX - width / 2
            for image in images {
                image.draw(in: NSRect(x: x, y: bounds.midY - image.size.height / 2,
                                     width: image.size.width, height: image.size.height))
                x += image.size.width + spacing
            }
        } else {
            let text = NSAttributedString(string: title, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: tint
            ])
            let size = text.size()
            text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
        }
    }
}

@MainActor
final class ReaderRailGroup: NSStackView {
    func segmentFrame(for control: ReaderRailControl) -> NSRect? {
        let children = arrangedSubviews
        guard let index = children.firstIndex(where: { $0 === control }) else { return nil }
        let leading = index > 0 ? children[index - 1].frame.maxX : bounds.minX
        let trailing = index < children.count - 1 ? children[index + 1].frame.minX : bounds.maxX
        return NSRect(x: leading, y: bounds.minY, width: max(0, trailing - leading), height: bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        ReaderAppearance.drawRailBezel(in: bounds, selected: false, pixel: pixel)
        if let pressed = arrangedSubviews.compactMap({ $0 as? ReaderRailControl }).first(where: \.isHighlighted),
           let segment = segmentFrame(for: pressed) {
            let interior = bounds.insetBy(dx: pixel, dy: pixel)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: interior, xRadius: interior.height / 2, yRadius: interior.height / 2).addClip()
            NSColor.labelColor.withAlphaComponent(0.13).setFill()
            segment.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        super.draw(dirtyRect)
    }
}

@MainActor
final class ReaderHairline: NSView {
    let vertical: Bool
    private let flushToTop: Bool

    init(vertical: Bool, flushToTop: Bool = false) {
        self.vertical = vertical
        self.flushToTop = flushToTop
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        ReaderAppearance.hairline.setFill()
        let y = flushToTop && !vertical ? bounds.maxY - pixel : bounds.minY
        NSRect(x: bounds.minX, y: y, width: vertical ? pixel : bounds.width,
               height: vertical ? bounds.height : pixel).fill()
    }
}

@MainActor
public final class DocumentEmblemView: NSImageView {
    public init(size: CGFloat = 40) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        translatesAutoresizingMaskIntoConstraints = false
        image = NSImage(systemSymbolName: "doc.richtext", accessibilityDescription: "PDF Reader")
        contentTintColor = .secondaryLabelColor
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: size * 0.75, weight: .regular)
        imageScaling = .scaleProportionallyUpOrDown
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Quiet, noninteractive metadata with monospaced digits for stable counters.
@MainActor
public final class MetadataBadge: NSView {
    public enum Style {
        case neutral
        case error
    }

    public let label: NSTextField
    private let showsBackground: Bool
    private let showsBorder: Bool
    private let monospaced: Bool
    public var style: Style = .neutral {
        didSet { needsDisplay = true; updateTextColor() }
    }

    public init(
        text: String = "",
        style: Style = .neutral,
        showsBackground: Bool = false,
        showsBorder: Bool = false,
        monospaced: Bool = false
    ) {
        self.label = NSTextField(labelWithString: text)
        self.style = style
        self.showsBackground = showsBackground
        self.showsBorder = showsBorder
        self.monospaced = monospaced
        super.init(frame: .zero)
        self.translatesAutoresizingMaskIntoConstraints = false
        setupLabel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        if showsBorder {
            let inset = bounds.insetBy(dx: pixel / 2, dy: pixel / 2)
            let path = NSBezierPath(roundedRect: inset, xRadius: 5, yRadius: 5)
            ReaderAppearance.activeTab.setFill()
            path.fill()
            ReaderAppearance.hairline.setStroke()
            path.lineWidth = pixel
            path.stroke()
        } else if showsBackground {
            ReaderAppearance.neutralControlFill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        }
    }

    private func setupLabel() {
        label.font = monospaced
            ? .monospacedSystemFont(ofSize: 11, weight: .medium)
            : .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7.0),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7.0),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2.0),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2.0)
        ])
        updateTextColor()
    }

    public var stringValue: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            isHidden = newValue.isEmpty
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    private func updateTextColor() {
        label.textColor = style == .error ? .systemRed : .secondaryLabelColor
    }
}
