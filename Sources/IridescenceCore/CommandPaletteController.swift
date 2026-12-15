import AppKit
import Foundation

public enum PaletteItemAction: Sendable, Equatable {
    case openFile(String)
    case openFileAtPage(String, Int)
    case goToPage(Int) // 1-based page number
    case searchInPDF(String)
    case executeCommand(String)
}

public struct PaletteItem: Sendable, Equatable {
    public let title: String
    public let subtitle: String
    public let badge: String
    public let iconName: String
    public let action: PaletteItemAction
    public let score: Int

    public init(
        title: String,
        subtitle: String,
        badge: String = "",
        iconName: String = "doc.richtext",
        action: PaletteItemAction,
        score: Int = 0
    ) {
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.iconName = iconName
        self.action = action
        self.score = score
    }
}

/// Spotlight / Raycast-grade borderless floating `NSPanel` for the Command Palette (`Cmd+P` / `Cmd+Shift+P`).
@MainActor
public final class FloatingPalettePanel: NSPanel {
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public init() {
        let frame = WindowGeometry.initialFrame(for: .palette)
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isFloatingPanel = true
        self.level = .floating
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.hidesOnDeactivate = true
        self.isMovableByWindowBackground = false
    }
}

/// Coordinates the Spotlight/Raycast-style Command Palette (`Cmd+P`, `Cmd+Shift+P`),
/// prefix routing (`>`, `/`, `//`, `@`, `#`, `p:`/`:`), fuzzy scoring, and cursor placement.
@MainActor
public final class CommandPaletteController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSWindowDelegate {
    public let panel: FloatingPalettePanel
    public let effectView: NSVisualEffectView
    public let searchField: NSTextField
    public let modePillBadge = MetadataBadge(text: "RECENT", style: .neutral, showsBackground: true, showsBorder: true, monospaced: true)
    public let separator: NSView
    public let scrollView: NSScrollView
    public let tableView: NSTableView
    public let footerBar: NSView
    public let footerLabel: NSTextField

    public private(set) var items: [PaletteItem] = []

    /// Providers supplied by the main application coordinator
    public var workspaceFilesProvider: (() -> [String])?
    public var workspaceRootProvider: (() -> String?)?
    public var recentFilesProvider: (() -> [String])?
    public var outlineEntriesProvider: (() -> [(title: String, pageIndex: Int)])?
    public var currentDocumentBookmarksProvider: (() -> [BookmarkEntry])?
    public var onTriggerAction: ((PaletteItemAction) -> Void)?

    private let hoverCoordinator = HoverCoordinator()
    private var queryGeneration = UUID()
    private var queryTask: Task<Void, Never>?

    private struct PreindexedPaletteFile: Sendable {
        let path: String
        let canonPath: String
        let title: String
        let lowerTitleUTF8: [UInt8]
        let titleIsASCII: Bool
        let subtitle: String
    }

    private final class PaletteFileIndexCache: @unchecked Sendable {
        private let lock = NSLock()
        private var cachedRawFiles: [String] = []
        private var cachedEntries: [PreindexedPaletteFile] = []

        func entries(for rawFiles: [String]) -> [PreindexedPaletteFile] {
            lock.lock()
            if rawFiles == cachedRawFiles {
                let res = cachedEntries
                lock.unlock()
                return res
            }
            lock.unlock()

            var seen = Set<String>()
            seen.reserveCapacity(rawFiles.count)
            var out: [PreindexedPaletteFile] = []
            out.reserveCapacity(rawFiles.count)
            for path in rawFiles {
                let canon = UIConstants.fastStandardizedLogicalPath(path)
                guard seen.insert(canon).inserted else { continue }
                let title = UIConstants.fastFileStem(path)
                var ascii = true
                var lowerBytes: [UInt8] = []
                lowerBytes.reserveCapacity(title.utf8.count)
                for b in title.utf8 {
                    if b >= 0x80 { ascii = false; break }
                    lowerBytes.append((b >= 65 && b <= 90) ? (b | 32) : b)
                }
                out.append(PreindexedPaletteFile(
                    path: path,
                    canonPath: canon,
                    title: title,
                    lowerTitleUTF8: lowerBytes,
                    titleIsASCII: ascii,
                    subtitle: CommandPaletteController.formatPathSubtitle(path)
                ))
            }

            lock.lock()
            cachedRawFiles = rawFiles
            cachedEntries = out
            lock.unlock()
            return out
        }
    }

    private let fileIndexCache = PaletteFileIndexCache()
    nonisolated private static let cachedHomePath: String = FileManager.default.homeDirectoryForCurrentUser.path
    private static var maskImageCache: [String: NSImage] = [:]
    private static let cellReuseID = NSUserInterfaceItemIdentifier("PaletteResultCell")
    private static let rowReuseID = NSUserInterfaceItemIdentifier("PaletteRowView")
    private static var iconCache: [String: NSImage] = [:]

    public override init() {
        self.panel = FloatingPalettePanel()
        self.effectView = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: UIConstants.paletteWidth, height: UIConstants.paletteCollapsedHeight))
        self.searchField = NSTextField(string: "")
        self.separator = NSView()
        self.scrollView = NSScrollView()
        self.tableView = NSTableView()
        self.footerBar = NSView()
        self.footerLabel = NSTextField(labelWithString: "↑↓ Navigate   ↵ Open / Execute   ⇥ Mode: > Commands  / PDF  // Workspace  @ Outline  # Bookmarks   ⎋ Close")
        super.init()
        setupViews()
    }

    private func setupViews() {
        panel.delegate = self

        effectView.material = .sidebar
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.backgroundColor = ReaderAppearance.panel.withAlphaComponent(0.92).cgColor
        effectView.layer?.cornerRadius = UIConstants.radiusPanel
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 1.0
        effectView.layer?.borderColor = ReaderAppearance.hairline.cgColor
        effectView.autoresizingMask = [.width, .height]


        let magIcon = NSImageView()
        magIcon.translatesAutoresizingMaskIntoConstraints = false
        if let img = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 15.0, weight: .medium)
            magIcon.image = img.withSymbolConfiguration(cfg) ?? img
            magIcon.contentTintColor = NSColor.secondaryLabelColor
        }

        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 14.5, weight: .regular)
        searchField.textColor = .labelColor
        searchField.placeholderString = "Search files or type > for commands…"
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        separator.wantsLayer = true
        separator.layer?.backgroundColor = ReaderAppearance.hairline.cgColor
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.isHidden = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("PaletteColumn"))
        col.width = UIConstants.paletteWidth - 36.0
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.rowHeight = UIConstants.rowHeightPalette
        tableView.style = .inset
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.delegate = self
        tableView.dataSource = self
        tableView.target = self
        tableView.action = #selector(rowClicked(_:))
        tableView.doubleAction = #selector(rowDoubleClicked(_:))

        let trackingArea = NSTrackingArea(
            rect: tableView.bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        tableView.addTrackingArea(trackingArea)

        scrollView.hasVerticalScroller = true
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.isHidden = true
        scrollView.contentView.postsBoundsChangedNotifications = true

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollBoundsChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        footerBar.wantsLayer = true
        footerBar.layer?.backgroundColor = ReaderAppearance.canvas.withAlphaComponent(0.88).cgColor
        footerBar.translatesAutoresizingMaskIntoConstraints = false
        footerBar.isHidden = true

        let footerTopBorder = NSView()
        footerTopBorder.wantsLayer = true
        footerTopBorder.layer?.backgroundColor = ReaderAppearance.hairline.cgColor
        footerTopBorder.translatesAutoresizingMaskIntoConstraints = false

        footerLabel.isHidden = true
        footerLabel.translatesAutoresizingMaskIntoConstraints = false

        let leftShortcuts = Self.makeFooterLeftShortcuts()
        let rightModes = Self.makeFooterRightModes()

        footerBar.addSubview(footerTopBorder)
        footerBar.addSubview(footerLabel)
        footerBar.addSubview(leftShortcuts)
        footerBar.addSubview(rightModes)

        effectView.addSubview(magIcon)
        effectView.addSubview(searchField)
        effectView.addSubview(modePillBadge)
        effectView.addSubview(separator)
        effectView.addSubview(scrollView)
        effectView.addSubview(footerBar)

        NSLayoutConstraint.activate([

            magIcon.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 16.0),
            magIcon.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 15.0),
            magIcon.widthAnchor.constraint(equalToConstant: 18.0),
            magIcon.heightAnchor.constraint(equalToConstant: 18.0),

            searchField.leadingAnchor.constraint(equalTo: magIcon.trailingAnchor, constant: 10.0),
            searchField.trailingAnchor.constraint(equalTo: modePillBadge.leadingAnchor, constant: -10.0),
            searchField.centerYAnchor.constraint(equalTo: magIcon.centerYAnchor),

            modePillBadge.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -16.0),
            modePillBadge.centerYAnchor.constraint(equalTo: magIcon.centerYAnchor),

            separator.topAnchor.constraint(equalTo: effectView.topAnchor, constant: UIConstants.paletteCollapsedHeight),
            separator.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1.0),

            scrollView.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 4.0),
            scrollView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footerBar.topAnchor),

            footerBar.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            footerBar.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            footerBar.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),
            footerBar.heightAnchor.constraint(equalToConstant: UIConstants.paletteFooterHeight),

            footerTopBorder.topAnchor.constraint(equalTo: footerBar.topAnchor),
            footerTopBorder.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor),
            footerTopBorder.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor),
            footerTopBorder.heightAnchor.constraint(equalToConstant: 1.0),

            leftShortcuts.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor, constant: 14.0),
            leftShortcuts.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),

            rightModes.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor, constant: -14.0),
            rightModes.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),
            rightModes.leadingAnchor.constraint(greaterThanOrEqualTo: leftShortcuts.trailingAnchor, constant: 12.0)
        ])

        panel.contentView = effectView
    }

    // MARK: - Show / Hide & Cursor Placement (Rule 6.4)

    public func present(prefill: String = "") {
        hoverCoordinator.clear(in: tableView)
        positionPanelRelativeToMainWindow()
        panel.makeKeyAndOrderFront(nil)
        searchField.stringValue = prefill
        panel.makeFirstResponder(searchField)
        placeCursorAtEnd()
        updateSearch(prefill)
    }

    public func dismiss() {
        queryGeneration = UUID()
        queryTask?.cancel()
        hoverCoordinator.clear(in: tableView)
        panel.orderOut(nil)
    }

    /// Explicitly places the insertion point at the end of `searchField` with a zero-length selection range
    /// so prefilled prefixes (`>`, `p:`) never display AppKit's full-text blue selection highlight (Rule 6.4).
    public func placeCursorAtEnd() {
        if let editor = searchField.currentEditor() as? NSTextView {
            editor.insertionPointColor = .labelColor
            let length = (searchField.stringValue as NSString).length
            editor.selectedRange = NSRange(location: length, length: 0)
        } else if let editor = searchField.currentEditor() {
            let length = (searchField.stringValue as NSString).length
            editor.selectedRange = NSRange(location: length, length: 0)
        }
    }

    private func positionPanelRelativeToMainWindow() {
        let width = UIConstants.paletteWidth
        let height = panel.frame.height
        if let mainWin = NSApp.mainWindow {
            let mf = mainWin.frame
            let x = mf.origin.x + (mf.width - width) * 0.5
            let topY = mf.origin.y + mf.height - 90.0
            let y = topY - height
            panel.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height), display: true)
        } else {
            let initFrame = WindowGeometry.initialFrame(for: .palette)
            panel.setFrame(initFrame, display: true)
        }
    }

    private func resizePanelForItemCount(_ count: Int) {
        let currentFrame = panel.frame
        let topEdge = currentFrame.origin.y + currentFrame.height

        let newHeight: CGFloat
        if count == 0 {
            newHeight = UIConstants.paletteCollapsedHeight
            separator.isHidden = true
            scrollView.isHidden = true
            footerBar.isHidden = true
        } else {
            let visibleRows = min(count, UIConstants.paletteMaxVisibleRows)
            let listHeight = CGFloat(visibleRows) * (UIConstants.rowHeightPalette + 2.0) + 12.0
            newHeight = UIConstants.paletteCollapsedHeight + 1.0 + listHeight + UIConstants.paletteFooterHeight
            separator.isHidden = false
            scrollView.isHidden = false
            footerBar.isHidden = false
        }

        let newOriginY = topEdge - newHeight
        let targetRect = NSRect(x: currentFrame.origin.x, y: newOriginY.rounded(), width: UIConstants.paletteWidth, height: newHeight.rounded())
        let clamped = WindowGeometry.sanitizeRect(targetRect, for: .palette, in: WindowGeometry.activeVisibleFrame(for: panel))
        if panel.frame != clamped {
            panel.setFrame(clamped, display: true)
        }
        let maskKey = "\(Int(clamped.size.width))x\(Int(clamped.size.height))"
        if let cachedMask = Self.maskImageCache[maskKey] {
            if effectView.maskImage !== cachedMask { effectView.maskImage = cachedMask }
        } else if let mask = Self.roundedMaskImage(size: clamped.size, radius: UIConstants.radiusPanel) {
            Self.maskImageCache[maskKey] = mask
            effectView.maskImage = mask
        }
    }

    private static func roundedMaskImage(size: NSSize, radius: CGFloat) -> NSImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let img = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            NSColor.black.setFill()
            path.fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        return img
    }

    // MARK: - Search & Prefix Routing

    nonisolated public static func scoreQueryMatch(candidate: String, query: String) -> Int? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return 10 }
        let c = candidate.lowercased()

        if c == q { return 1000 }
        if c.hasPrefix(q) { return 800 - min(c.count, 100) }
        if c.contains(" " + q) || c.contains("_" + q) || c.contains("-" + q) {
            return 650 - min(c.count, 100)
        }
        if c.contains(q) {
            return 500 - min(c.count, 100)
        }

        // Subsequence fuzzy match
        var qIdx = q.startIndex
        var cIdx = c.startIndex
        var matched = 0
        while qIdx < q.endIndex && cIdx < c.endIndex {
            if q[qIdx] == c[cIdx] {
                matched += 1
                qIdx = q.index(after: qIdx)
            }
            cIdx = c.index(after: cIdx)
        }
        if qIdx == q.endIndex && matched >= 2 {
            return 200 + matched * 10 - min(c.count, 100)
        }
        return nil
    }

    nonisolated public static func formatPathSubtitle(_ fullPath: String) -> String {
        var display = UIConstants.stripPrivatePrefix(fullPath)
        let home = cachedHomePath
        if display.hasPrefix(home) {
            display = "~" + String(display.dropFirst(home.count))
        }
        if let lastSlash = display.utf8.lastIndex(of: UInt8(ascii: "/")), lastSlash != display.startIndex {
            return String(display[..<lastSlash])
        }
        let parent = (display as NSString).deletingLastPathComponent
        return parent.isEmpty ? display : parent
    }

    nonisolated private static func scoreASCIIBytes(candidateLower: [UInt8], queryLower: [UInt8]) -> Int? {
        let qLen = queryLower.count
        if qLen == 0 { return 10 }
        let cLen = candidateLower.count
        let clampedLen = min(cLen, 100)
        if cLen == qLen && candidateLower == queryLower { return 1000 }
        if cLen >= qLen && candidateLower.starts(with: queryLower) { return 800 - clampedLen }

        // Word-boundary (" ", "_", "-") + substring check in one pass
        if cLen >= qLen {
            var foundSub = false
            let limit = cLen - qLen
            let first = queryLower[0]
            var i = 0
            while i <= limit {
                if candidateLower[i] == first {
                    var match = true
                    var j = 1
                    while j < qLen {
                        if candidateLower[i + j] != queryLower[j] { match = false; break }
                        j += 1
                    }
                    if match {
                        if i > 0 {
                            let prev = candidateLower[i - 1]
                            if prev == 32 || prev == 95 || prev == 45 {
                                return 650 - clampedLen
                            }
                        }
                        foundSub = true
                    }
                }
                i += 1
            }
            if foundSub { return 500 - clampedLen }
        }

        // Subsequence fuzzy match
        var qIdx = 0
        var cIdx = 0
        while qIdx < qLen && cIdx < cLen {
            if queryLower[qIdx] == candidateLower[cIdx] {
                qIdx += 1
            }
            cIdx += 1
        }
        if qIdx == qLen && qLen >= 2 {
            return 200 + qLen * 10 - clampedLen
        }
        return nil
    }

    private func ensurePreindexedFiles(rawFiles: [String]) -> [PreindexedPaletteFile] {
        fileIndexCache.entries(for: rawFiles)
    }

    nonisolated private static func topKInsert(_ item: PaletteItem, into top: inout [PaletteItem], k: Int = 50) {
        if top.count < k {
            top.append(item)
            if top.count == k {
                top.sort { $0.score > $1.score }
            }
            return
        }
        guard item.score > top[k - 1].score else { return }
        var pos = k - 1
        while pos > 0 && item.score > top[pos - 1].score {
            pos -= 1
        }
        top.insert(item, at: pos)
        top.removeLast()
    }

    public func updateSearch(_ rawInput: String) {
        queryGeneration = UUID()
        queryTask?.cancel()
        hoverCoordinator.clear(in: tableView)
        if searchField.stringValue != rawInput {
            searchField.stringValue = rawInput
            placeCursorAtEnd()
        }

        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        var built: [PaletteItem] = []

        if trimmed.isEmpty {
            modePillBadge.stringValue = "RECENT"
        } else if trimmed.hasPrefix(">") {
            modePillBadge.stringValue = "COMMANDS"
        } else if trimmed.hasPrefix("//") {
            modePillBadge.stringValue = "WORKSPACE"
        } else if trimmed.hasPrefix("/") {
            modePillBadge.stringValue = "IN PDF"
        } else if trimmed.hasPrefix("@") {
            modePillBadge.stringValue = "OUTLINE"
        } else if trimmed.hasPrefix("#") {
            modePillBadge.stringValue = "BOOKMARKS"
        } else if trimmed.lowercased().hasPrefix("p:") || trimmed.hasPrefix(":") {
            modePillBadge.stringValue = "PAGE JUMP"
        } else {
            modePillBadge.stringValue = "SEARCH"
        }

        if trimmed.isEmpty {
            // Empty state: show recent files (or keep collapsed if none)
            let recents = recentFilesProvider?() ?? []
            if !recents.isEmpty {
                for path in recents.prefix(6) {
                    let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                    built.append(PaletteItem(
                        title: name.isEmpty ? path : name,
                        subtitle: Self.formatPathSubtitle(path),
                        badge: "Recent",
                        iconName: "clock",
                        action: .openFile(path),
                        score: 100
                    ))
                }
            }
        } else if trimmed.hasPrefix(">") {
            let cmdQuery = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            for cmd in Self.allBuiltInCommands() {
                if let s1 = Self.scoreQueryMatch(candidate: cmd.title, query: cmdQuery) {
                    built.append(PaletteItem(
                        title: cmd.title,
                        subtitle: cmd.subtitle,
                        badge: cmd.shortcut,
                        iconName: cmd.icon,
                        action: .executeCommand(cmd.commandId),
                        score: s1
                    ))
                } else if let s2 = Self.scoreQueryMatch(candidate: cmd.subtitle, query: cmdQuery) {
                    built.append(PaletteItem(
                        title: cmd.title,
                        subtitle: cmd.subtitle,
                        badge: cmd.shortcut,
                        iconName: cmd.icon,
                        action: .executeCommand(cmd.commandId),
                        score: s2 - 50
                    ))
                }
            }
            built.sort { $0.score > $1.score }
        } else if trimmed.hasPrefix("//") {
            let wsQuery = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            if wsQuery.isEmpty {
                built.append(PaletteItem(
                    title: "Type a keyword after // to search the current workspace",
                    subtitle: "Full-text workspace index search",
                    badge: "Workspace",
                    iconName: "doc.text.magnifyingglass",
                    action: .executeCommand("noop"),
                    score: 100
                ))
            } else if SettingsManager.shared.deepWorkspaceSearch, let root = workspaceRootProvider?() {
                let matches = WorkspaceIndex.shared.search(wsQuery, maxResults: 30, within: root)
                for m in matches {
                    built.append(PaletteItem(
                        title: m.snippet,
                        subtitle: "\(m.fileName) — Page \(m.pageIndex + 1)",
                        badge: "p.\(m.pageIndex + 1)",
                        iconName: "doc.text.magnifyingglass",
                        action: .openFileAtPage(m.pdfPath, m.pageIndex),
                        score: 500
                    ))
                }
            }
        } else if trimmed.hasPrefix("/") {
            let pdfQuery = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            if !pdfQuery.isEmpty {
                built.append(PaletteItem(
                    title: "Search in current PDF for “\(pdfQuery)”",
                    subtitle: "Opens the Search inspector and highlights all matches",
                    badge: "↵ Find",
                    iconName: "magnifyingglass",
                    action: .searchInPDF(pdfQuery),
                    score: 1000
                ))
            }
        } else if trimmed.hasPrefix("@") {
            let outlineQuery = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            let entries = outlineEntriesProvider?() ?? []
            for entry in entries {
                if let score = Self.scoreQueryMatch(candidate: entry.title, query: outlineQuery) {
                    built.append(PaletteItem(
                        title: entry.title,
                        subtitle: "Document Outline Section",
                        badge: "p.\(entry.pageIndex + 1)",
                        iconName: "list.bullet.indent",
                        action: .goToPage(entry.pageIndex + 1),
                        score: score
                    ))
                }
            }
            if outlineQuery.isEmpty {
                // Keep natural document order when query is just "@"
            } else {
                built.sort { $0.score > $1.score }
            }
        } else if trimmed.hasPrefix("#") {
            let bmQuery = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            let bookmarks = currentDocumentBookmarksProvider?() ?? BookmarksManager.shared.loadAllBookmarks()
            for bm in bookmarks {
                if let score = Self.scoreQueryMatch(candidate: bm.label, query: bmQuery) {
                    let docName = URL(fileURLWithPath: bm.pdfPath).lastPathComponent
                    built.append(PaletteItem(
                        title: bm.label,
                        subtitle: docName,
                        badge: "p.\(bm.pageIndex + 1)",
                        iconName: "bookmark.fill",
                        action: .openFileAtPage(bm.pdfPath, bm.pageIndex),
                        score: score
                    ))
                }
            }
            built.sort { $0.score > $1.score }
        } else if trimmed.lowercased().hasPrefix("p:") || trimmed.hasPrefix(":") {
            let numStr = trimmed.lowercased().hasPrefix("p:")
                ? String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                : String(trimmed.dropFirst(1)).trimmingCharacters(in: .whitespaces)
            if let pageNum = Int(numStr), pageNum >= 1 {
                built.append(PaletteItem(
                    title: "Go to Page \(pageNum)",
                    subtitle: "Jump directly to page \(pageNum) in the active PDF",
                    badge: "p.\(pageNum)",
                    iconName: "arrow.right.doc.on.clipboard",
                    action: .goToPage(pageNum),
                    score: 1000
                ))
            } else {
                built.append(PaletteItem(
                    title: "Type a page number (e.g. p:12)",
                    subtitle: "Jump directly to a page in the active PDF",
                    badge: "Page Jump",
                    iconName: "number",
                    action: .executeCommand("noop"),
                    score: 100
                ))
            }
        } else {
            // Standard file & command search
            if let pageNum = Int(trimmed), pageNum >= 1 {
                built.append(PaletteItem(
                    title: "Go to Page \(pageNum)",
                    subtitle: "Jump directly to page \(pageNum)",
                    badge: "p.\(pageNum)",
                    iconName: "arrow.right.doc.on.clipboard",
                    action: .goToPage(pageNum),
                    score: 950
                ))
            }

            let allFiles = (workspaceFilesProvider?() ?? []) + (recentFilesProvider?() ?? [])
            let preindexed = ensurePreindexedFiles(rawFiles: allFiles)
            var qLowerBytes: [UInt8] = []
            var qIsASCII = true
            for b in trimmed.utf8 {
                if b >= 0x80 { qIsASCII = false; break }
                qLowerBytes.append((b >= 65 && b <= 90) ? (b | 32) : b)
            }

            var topMatches = built
            for entry in preindexed {
                let scoreOpt: Int? = (qIsASCII && entry.titleIsASCII)
                    ? Self.scoreASCIIBytes(candidateLower: entry.lowerTitleUTF8, queryLower: qLowerBytes)
                    : Self.scoreQueryMatch(candidate: entry.title, query: trimmed)
                if let score = scoreOpt {
                    let candidateItem = PaletteItem(
                        title: entry.title,
                        subtitle: entry.subtitle,
                        badge: "PDF",
                        iconName: "doc.richtext",
                        action: .openFile(entry.path),
                        score: score
                    )
                    Self.topKInsert(candidateItem, into: &topMatches, k: 50)
                }
            }

            for cmd in Self.allBuiltInCommands() {
                if let score = Self.scoreQueryMatch(candidate: cmd.title, query: trimmed) {
                    let cmdItem = PaletteItem(
                        title: cmd.title,
                        subtitle: cmd.subtitle,
                        badge: cmd.shortcut,
                        iconName: cmd.icon,
                        action: .executeCommand(cmd.commandId),
                        score: score - 40
                    )
                    Self.topKInsert(cmdItem, into: &topMatches, k: 50)
                }
            }
            topMatches.sort { $0.score > $1.score }
            built = topMatches
        }

        items = Array(built.prefix(50))
        tableView.reloadData()
        resizePanelForItemCount(items.count)

        if !items.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
    }

    public static func allBuiltInCommands() -> [(commandId: String, title: String, subtitle: String, shortcut: String, icon: String)] {
        [
            ("open_pdf", "Open PDF Document…", "Choose a PDF file from disk", "⌘O", "doc.badge.plus"),
            ("open_folder", "Open Workspace Folder…", "Mount a directory tree in the Workspace Explorer", "⇧⌘O", "folder.badge.plus"),
            ("save", "Save Document", "Safely save annotations to disk", "⌘S", "square.and.arrow.down"),
            ("save_as", "Save Document As…", "Save a copy of the current PDF to a new location", "⇧⌘S", "doc.on.doc"),
            ("export_markdown", "Export Notes & Annotations as Markdown…", "Export all bookmarks and annotations to a .md file", "⇧⌘E", "arrow.up.doc"),
            ("highlight", "Highlight Selected Text", "Apply highlight markup to current text selection", "⌃⌘H", "highlighter"),
            ("underline", "Underline Selected Text", "Apply underline markup to current text selection", "⌃⌘U", "underline"),
            ("strikeout", "Strikeout Selected Text", "Apply strikethrough markup to current text selection", "⌃⌘S", "strikethrough"),
            ("add_note", "Add Text Note to Selection", "Attach a sticky note annotation to selected text", "⌃⌘N", "note.text.badge.plus"),
            ("bookmark_toggle", "Toggle Page Bookmark", "Add or remove a bookmark on the current page", "⌘D", "bookmark"),
            ("ocr_page", "OCR Current Page (Apple Vision)", "Extract text from scanned page using Vision framework", "⇧⌘O", "text.viewfinder"),
            ("zoom_in", "Zoom In", "Increase PDF magnification", "⌘+", "plus.magnifyingglass"),
            ("zoom_out", "Zoom Out", "Decrease PDF magnification", "⌘-", "minus.magnifyingglass"),
            ("zoom_actual", "Actual Size (100%)", "Reset PDF zoom to 100%", "⌘0", "1.magnifyingglass"),
            ("zoom_fit", "Zoom to Fit Width", "Automatically scale PDF to viewport width", "⌘9", "arrow.left.and.right.square"),
            ("mode_continuous", "Display Mode: Continuous Scroll", "Scroll seamlessly across pages", "", "rectangle.grid.1x2"),
            ("mode_single", "Display Mode: Single Page", "Show one page at a time", "", "doc"),
            ("mode_twoup", "Display Mode: Two-Up Spread", "Show two pages side by side", "", "book"),
            ("toggle_left_sidebar", "Toggle Left Sidebar", "Show or hide the Workspace Explorer", "⌘B", "sidebar.left"),
            ("toggle_right_sidebar", "Toggle Right Inspector", "Show or hide Pages, Outline, Search & Bookmarks", "⌥⌘B", "sidebar.right"),
            ("focus_mode", "Toggle Focus Mode", "Collapse both sidebars for distraction-free reading", "⇧⌘F", "arrow.up.left.and.arrow.down.right"),
            ("presentation_mode", "Toggle Presentation Mode", "Enter or exit fullscreen presentation mode", "⌃⌘F", "play.rectangle"),
            ("tab_next", "Switch to Next Tab", "Cycle forward through open document tabs", "⌃⇥", "arrow.right.square"),
            ("tab_prev", "Switch to Previous Tab", "Cycle backward through open document tabs", "⌃⇧⇥", "arrow.left.square"),
            ("tab_reopen", "Reopen Closed Tab", "Restore the most recently closed PDF tab", "⇧⌘T", "arrow.uturn.backward.square"),
            ("tab_close", "Close Active Tab", "Close the current PDF tab", "⌘W", "xmark.square"),
            ("doc_info", "Show Document Info", "Inspect PDF metadata, dimensions, and file path", "⌘I", "info.circle"),
            ("debug_console", "Open Live Debug Console", "Inspect diagnostic logs and runtime events", "⌥⌘L", "terminal"),
            ("settings", "Open Settings…", "Configure reading, workspace, and appearance preferences", "⌘,", "gearshape"),
            ("go_home", "Return to Home Screen", "Show Recent, Favorites, and Workspaces hub", "⇧⌘H", "house")
        ]
    }

    // MARK: - NSTableViewDataSource & Delegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    private static func cachedSymbol(named name: String) -> NSImage? {
        if let cached = iconCache[name] { return cached }
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        img.isTemplate = true
        iconCache[name] = img
        return img
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView: GlassTableRowView
        if let reused = tableView.makeView(withIdentifier: Self.rowReuseID, owner: self) as? GlassTableRowView {
            rowView = reused
        } else {
            rowView = GlassTableRowView()
            rowView.identifier = Self.rowReuseID
        }
        rowView.usesActiveBezelSelection = true
        rowView.isHovered = (row == hoverCoordinator.currentRow)
        return rowView
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        let selected = tableView.selectedRow
        let visible = tableView.rows(in: tableView.visibleRect)
        for row in visible.location..<(visible.location + visible.length) {
            if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) {
                for sub in cell.subviews {
                    if let stack = sub as? NSStackView,
                       let returnBadge = stack.arrangedSubviews.first(where: { $0.identifier?.rawValue == "palette.returnBadge" }) {
                        returnBadge.isHidden = (row != selected)
                    }
                }
            }
        }
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < items.count else { return nil }
        let item = items[row]

        let cell: PaletteResultCellView
        if let reused = tableView.makeView(withIdentifier: Self.cellReuseID, owner: self) as? PaletteResultCellView {
            cell = reused
        } else {
            cell = PaletteResultCellView(frame: NSRect(x: 0, y: 0, width: UIConstants.paletteWidth - 20.0, height: UIConstants.rowHeightPalette))
            cell.identifier = Self.cellReuseID
        }
        cell.iconView.image = Self.cachedSymbol(named: item.iconName)
        cell.titleField.stringValue = item.title
        cell.subtitleField.stringValue = item.subtitle
        cell.badgeField.stringValue = item.badge
        cell.returnBadge.isHidden = (row != tableView.selectedRow)
        return cell
    }

    // MARK: - NSTextFieldDelegate & Execution

    public func controlTextDidChange(_ obj: Notification) {
        queryTask?.cancel()
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        queryGeneration = UUID()
        let generation = queryGeneration
        if query.hasPrefix("//"), SettingsManager.shared.deepWorkspaceSearch, let root = workspaceRootProvider?() {
            let term = String(query.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !term.isEmpty {
                modePillBadge.stringValue = "WORKSPACE"
                items = []
                tableView.reloadData()
                queryTask = Task.detached(priority: .userInitiated) { [weak self] in
                    let matches = WorkspaceIndex.shared.search(term, maxResults: 30, within: root)
                    guard !Task.isCancelled else { return }
                    let found = matches.map { PaletteItem(title: $0.snippet, subtitle: "\($0.fileName) — Page \($0.pageIndex + 1)", badge: "p.\($0.pageIndex + 1)", iconName: "doc.text.magnifyingglass", action: .openFileAtPage($0.pdfPath, $0.pageIndex), score: 500) }
                    await MainActor.run {
                        guard let self, self.queryGeneration == generation,
                              self.workspaceRootProvider?() == root, SettingsManager.shared.deepWorkspaceSearch else { return }
                        self.items = found
                        self.tableView.reloadData()
                        self.resizePanelForItemCount(found.count)
                        if !found.isEmpty { self.tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
                    }
                }
                return
            }
        }
        guard !query.isEmpty, !query.hasPrefix(">"), !query.hasPrefix("/"), !query.hasPrefix("@"), !query.hasPrefix("#"), !query.hasPrefix(":"), !query.lowercased().hasPrefix("p:") else {
            updateSearch(searchField.stringValue)
            return
        }
        modePillBadge.stringValue = "SEARCH"
        if !items.isEmpty {
            items = []
            tableView.reloadData()
        }
        let rawFiles = (workspaceFilesProvider?() ?? []) + (recentFilesProvider?() ?? [])
        let cache = fileIndexCache
        let commands = Self.allBuiltInCommands().map { PaletteItem(title: $0.title, subtitle: $0.subtitle, badge: $0.shortcut, iconName: $0.icon, action: .executeCommand($0.commandId)) }
        queryTask = Task.detached(priority: .userInitiated) { [weak self] in
            let preindexed = cache.entries(for: rawFiles)
            var topMatches: [PaletteItem] = []
            if let number = Int(query), number >= 1 {
                topMatches.append(PaletteItem(title: "Go to Page \(number)", subtitle: "Jump directly to page \(number)", badge: "p.\(number)", iconName: "arrow.right.doc.on.clipboard", action: .goToPage(number), score: 950))
            }
            var qLowerBytes: [UInt8] = []
            var qIsASCII = true
            for b in query.utf8 {
                if b >= 0x80 { qIsASCII = false; break }
                qLowerBytes.append((b >= 65 && b <= 90) ? (b | 32) : b)
            }
            for entry in preindexed {
                if Task.isCancelled { return }
                let scoreOpt: Int? = (qIsASCII && entry.titleIsASCII)
                    ? Self.scoreASCIIBytes(candidateLower: entry.lowerTitleUTF8, queryLower: qLowerBytes)
                    : Self.scoreQueryMatch(candidate: entry.title, query: query)
                if let score = scoreOpt {
                    let candidateItem = PaletteItem(title: entry.title, subtitle: entry.subtitle, badge: "PDF", iconName: "doc.richtext", action: .openFile(entry.path), score: score)
                    Self.topKInsert(candidateItem, into: &topMatches, k: 50)
                }
            }
            for command in commands {
                if let score = Self.scoreQueryMatch(candidate: command.title, query: query) {
                    let cmdItem = PaletteItem(title: command.title, subtitle: command.subtitle, badge: command.badge, iconName: command.iconName, action: command.action, score: score - 40)
                    Self.topKInsert(cmdItem, into: &topMatches, k: 50)
                }
            }
            topMatches.sort { $0.score > $1.score }
            let matches = Array(topMatches.prefix(50))
            await MainActor.run {
                guard let self, self.queryGeneration == generation else { return }
                self.items = matches
                self.tableView.reloadData()
                self.resizePanelForItemCount(matches.count)
                if !matches.isEmpty { self.tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
            }
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            guard !items.isEmpty else { return true }
            let next = min(tableView.selectedRow + 1, items.count - 1)
            tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
            tableView.scrollRowToVisible(next)
            return true
        } else if commandSelector == #selector(NSResponder.moveUp(_:)) {
            guard !items.isEmpty else { return true }
            let prev = max(tableView.selectedRow - 1, 0)
            tableView.selectRowIndexes(IndexSet(integer: prev), byExtendingSelection: false)
            tableView.scrollRowToVisible(prev)
            return true
        } else if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            executeSelectedRow()
            return true
        } else if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            dismiss()
            return true
        } else if commandSelector == #selector(NSResponder.insertTab(_:)) {
            // Cycle prefixes smoothly on Tab when input is empty or a prefix
            let cur = searchField.stringValue
            let prefixes = [">", "/", "//", "@", "#", "p:", ""]
            if let idx = prefixes.firstIndex(of: cur) {
                let nextPrefix = prefixes[(idx + 1) % prefixes.count]
                updateSearch(nextPrefix)
                return true
            }
        }
        return false
    }

    @objc private func rowClicked(_ sender: Any?) {
        let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        guard row >= 0, row < items.count else { return }
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        executeSelectedRow()
    }

    @objc private func rowDoubleClicked(_ sender: Any?) {
        executeSelectedRow()
    }

    public func executeSelectedRow() {
        let row = tableView.selectedRow
        guard row >= 0, row < items.count else { return }
        let action = items[row].action
        if action == .executeCommand("noop") {
            return
        }
        dismiss()
        onTriggerAction?(action)
    }

    public func windowDidResignKey(_ notification: Notification) {
        dismiss()
    }

    // MARK: - Hover Tracking

    @objc private func scrollBoundsChanged(_ notification: Notification) {
        hoverCoordinator.clear(in: tableView)
    }

    @objc public func mouseMoved(with event: NSEvent) {
        hoverCoordinator.handleMouseMoved(with: event, in: tableView)
    }

    @objc public func mouseExited(with event: NSEvent) {
        hoverCoordinator.clear(in: tableView)
    }

    // MARK: - Footer Shortcut Builders

    private static func makeKeycapPair(key: String, label: String) -> NSView {
        let pair = NSStackView()
        pair.orientation = .horizontal
        pair.alignment = .centerY
        pair.spacing = 5.0
        pair.translatesAutoresizingMaskIntoConstraints = false

        let cap = MetadataBadge(text: key, style: .neutral, showsBackground: true, showsBorder: true, monospaced: true)
        cap.label.font = .monospacedSystemFont(ofSize: 10.0, weight: .medium)

        let text = NSTextField(labelWithString: label)
        text.font = .systemFont(ofSize: 11.0, weight: .regular)
        text.textColor = .secondaryLabelColor

        pair.addArrangedSubview(cap)
        pair.addArrangedSubview(text)
        return pair
    }

    private static func makeFooterLeftShortcuts() -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12.0
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(makeKeycapPair(key: "↑↓", label: "Navigate"))
        row.addArrangedSubview(makeKeycapPair(key: "↵", label: "Open"))
        row.addArrangedSubview(makeKeycapPair(key: "⇥", label: "Mode"))
        return row
    }

    private static func makeFooterRightModes() -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8.0
        row.translatesAutoresizingMaskIntoConstraints = false

        let modesLbl = NSTextField(labelWithString: "> Commands   / PDF   // Workspace   @ Outline   # Bookmarks")
        modesLbl.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        modesLbl.textColor = .tertiaryLabelColor
        modesLbl.lineBreakMode = .byTruncatingTail

        let vSep = NSView()
        vSep.wantsLayer = true
        vSep.layer?.backgroundColor = ReaderAppearance.hairline.cgColor
        vSep.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            vSep.widthAnchor.constraint(equalToConstant: 1.0),
            vSep.heightAnchor.constraint(equalToConstant: 14.0)
        ])

        row.addArrangedSubview(modesLbl)
        row.addArrangedSubview(vSep)
        row.addArrangedSubview(makeKeycapPair(key: "⎋", label: "Close"))
        return row
    }
}

@MainActor
private final class PaletteResultCellView: NSView {
    let iconView = NSImageView()
    let titleField = NSTextField(labelWithString: "")
    let subtitleField = NSTextField(labelWithString: "")
    let trailingStack = NSStackView()
    let badgeField = MetadataBadge(text: "", style: .neutral)
    let returnBadge = MetadataBadge(text: "↵", style: .neutral, showsBackground: true, showsBorder: true, monospaced: true)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentTintColor = .secondaryLabelColor

        titleField.font = .systemFont(ofSize: 13.0, weight: .medium)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 1
        titleField.usesSingleLineMode = true
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleField.translatesAutoresizingMaskIntoConstraints = false

        subtitleField.font = .monospacedSystemFont(ofSize: 11.0, weight: .regular)
        subtitleField.textColor = .secondaryLabelColor
        subtitleField.lineBreakMode = .byTruncatingMiddle
        subtitleField.maximumNumberOfLines = 1
        subtitleField.usesSingleLineMode = true
        subtitleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleField.translatesAutoresizingMaskIntoConstraints = false

        trailingStack.orientation = .horizontal
        trailingStack.alignment = .centerY
        trailingStack.spacing = 6.0
        trailingStack.translatesAutoresizingMaskIntoConstraints = false

        returnBadge.identifier = NSUserInterfaceItemIdentifier("palette.returnBadge")
        returnBadge.isHidden = true

        trailingStack.addArrangedSubview(badgeField)
        trailingStack.addArrangedSubview(returnBadge)

        addSubview(iconView)
        addSubview(titleField)
        addSubview(subtitleField)
        addSubview(trailingStack)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12.0),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16.0),
            iconView.heightAnchor.constraint(equalToConstant: 16.0),

            titleField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10.0),
            titleField.topAnchor.constraint(equalTo: topAnchor, constant: 5.0),
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: trailingStack.leadingAnchor, constant: -10.0),

            subtitleField.leadingAnchor.constraint(equalTo: titleField.leadingAnchor),
            subtitleField.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 1.0),
            subtitleField.trailingAnchor.constraint(lessThanOrEqualTo: trailingStack.leadingAnchor, constant: -10.0),

            trailingStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14.0),
            trailingStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
}
