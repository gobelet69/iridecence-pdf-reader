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
    static let panel = adaptive(light: 0xF1F2F3, dark: 0x202020)
    static let activeTab = adaptive(light: 0xFFFFFF, dark: 0x2C2C2C)
    static let hairline = adaptive(light: 0xD6D6D6, dark: 0x333333)
    static let neutralControlFill = adaptive(light: 0xDEDEDE, dark: 0x353535)
    static let thumbnailOutline = adaptive(light: 0x343434, dark: 0xB6B6B6)
    static let thumbnailBadge = color(0x343434)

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

/// A native button with the same neutral active treatment in the rail and inspector.
@MainActor
final class ReaderChromeButton: NSButton {
    var isActive = false {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isActive {
            ReaderAppearance.drawActiveControl(in: bounds, radius: 4, pixel: 1 / (window?.backingScaleFactor ?? 1))
        } else if isHighlighted {
            ReaderAppearance.drawHover(in: bounds, radius: 4)
        }
        super.draw(dirtyRect)
    }
}

@MainActor
final class ReaderHairline: NSView {
    let vertical: Bool

    init(vertical: Bool) {
        self.vertical = vertical
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        ReaderAppearance.hairline.setFill()
        NSRect(x: 0, y: 0, width: vertical ? pixel : bounds.width,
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
    public var style: Style = .neutral {
        didSet { needsDisplay = true; updateTextColor() }
    }

    public init(text: String = "", style: Style = .neutral, showsBackground: Bool = false) {
        self.label = NSTextField(labelWithString: text)
        self.style = style
        self.showsBackground = showsBackground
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
        if showsBackground {
            ReaderAppearance.neutralControlFill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        }
    }

    private func setupLabel() {
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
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
