import AppKit
import XCTest
@testable import IridescenceCore

@MainActor
final class HomeScreenLayoutTests: XCTestCase {
    func testHomeToolbarAndDocumentActionsAtStandardAndCompactWidths() throws {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        let defaults = UserDefaults.standard
        let keys = [SettingsKeys.recentFiles, SettingsKeys.recentItems, SettingsKeys.recentWorkspaces, SettingsKeys.favoriteFiles]
        let previous = keys.map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in previous { defaults.set(value, forKey: key) }
        }

        let folder = URL(fileURLWithPath: "/tmp/Reader Demo \(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let workspaces = ["Field Notes", "Reference Desk", "Course Archive", "Review Set"]
            .map { folder.appendingPathComponent($0, isDirectory: true) }
        for workspace in workspaces {
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        }
        let documents = ["Acoustic Survey", "A long annotated reader file name for testing truncation", "Materials Handbook", "Project Notes"]
            .map { folder.appendingPathComponent("\($0).pdf") }
        for document in documents {
            VisualQAHarness.ensureRichTestPDF(at: document.path, title: document.deletingPathExtension().lastPathComponent)
        }
        defaults.set(documents.map(\.path), forKey: SettingsKeys.recentFiles)
        defaults.set(workspaces.map(\.path), forKey: SettingsKeys.recentWorkspaces)
        defaults.set([documents[1].path], forKey: SettingsKeys.favoriteFiles)
        let positionKey = "PDFPos_\(UIConstants.canonicalPath(documents[0].path))"
        defer { defaults.removeObject(forKey: positionKey) }
        defaults.set(["PageIndex": 1, "TotalPages": 3, "LastReadTime": 1.0], forKey: positionKey)

        let app = AppDelegate()
        app.buildMainWindowAndViews()
        let window = try XCTUnwrap(app.window)
        window.orderOut(nil)
        defer { window.close() }

        let home = try XCTUnwrap(app.homeScreenController)
        XCTAssertEqual(window.toolbar?.identifier, "IridescenceHomeToolbar")
        let toolbarItems = try XCTUnwrap(window.toolbar?.items)
        XCTAssertTrue(toolbarItems.contains { ($0 as? NSSearchToolbarItem)?.searchField === home.filterField })
        XCTAssertTrue(toolbarItems.contains { $0.action == #selector(AppDelegate.openSettings(_:)) })
        XCTAssertEqual(home.sectionTitleLabel.stringValue, "Recent Activity")
        XCTAssertEqual(home.displayedEntries.count, documents.count + workspaces.count)
        XCTAssertEqual(home.displayedEntries.first?.title, "Field Notes")
        XCTAssertTrue(home.displayedEntries.contains { $0.isFavorite })

        let hierarchy = home.viewController.view
        let openPDF = try XCTUnwrap(findButton("home.openPDF", in: hierarchy))
        let openFolder = try XCTUnwrap(findButton("home.openFolder", in: hierarchy))
        var opened: [String] = []
        home.onOpenPDF = { opened.append("PDF") }
        home.onOpenFolder = { opened.append("Folder") }
        openPDF.performClick(nil)
        openFolder.performClick(nil)
        XCTAssertEqual(opened, ["PDF", "Folder"])

        for width: CGFloat in [740, 1280] {
            window.setContentSize(NSSize(width: width, height: 720))
            hierarchy.layoutSubtreeIfNeeded()
            let pdf = hierarchy.convert(openPDF.bounds, from: openPDF)
            let folder = hierarchy.convert(openFolder.bounds, from: openFolder)
            let title = hierarchy.convert(home.sectionTitleLabel.bounds, from: home.sectionTitleLabel)
            XCTAssertGreaterThanOrEqual(title.width, floor(home.sectionTitleLabel.intrinsicContentSize.width))
            XCTAssertLessThan(title.maxX, pdf.minX)
            XCTAssertLessThan(pdf.maxX, folder.minX)
            XCTAssertLessThanOrEqual(folder.maxX, hierarchy.bounds.maxX)
            XCTAssertEqual(title.midY, pdf.midY, accuracy: 1)
        }

        try capture(window, named: "home")

        home.filterField.stringValue = "Survey"
        home.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertEqual(home.displayedEntries.map(\.title), ["Acoustic Survey"])
        app.toggleLeftSidebar(nil)
        XCTAssertTrue(home.splitViewController.splitViewItems.first?.isCollapsed == true)
        app.toggleLeftSidebar(nil)
        XCTAssertTrue(home.splitViewController.splitViewItems.first?.isCollapsed == false)

        app.openFile(at: documents[0])
        XCTAssertNil(window.toolbar)
        let rail = app.readerRail
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(rail.bounds.height, 40, accuracy: 1)
        let names = ["explorer", "home", "previous", "next", "minus", "zoom", "plus", "markup", "inspector"]
        let buttons = try names.map { try XCTUnwrap(findButton("reader.rail.\($0)", in: rail)) }
        let explorer = buttons[0]
        let homeButton = buttons[1]
        let inspector = buttons[8]
        let panes = try XCTUnwrap((window.contentViewController?.children.first as? NSSplitViewController)?.splitViewItems)
        XCTAssertTrue(panes[0].isCollapsed && panes[2].isCollapsed)
        explorer.performClick(nil)
        XCTAssertFalse(panes[0].isCollapsed)
        XCTAssertTrue(panes[2].isCollapsed)
        inspector.performClick(nil)
        XCTAssertFalse(panes[0].isCollapsed)
        XCTAssertFalse(panes[2].isCollapsed)
        XCTAssertEqual((inspector.accessibilityValue() as? NSNumber)?.boolValue, true)
        XCTAssertTrue(inspector.toolTip?.hasPrefix("Hide PDF Inspector") == true)
        let pages = try XCTUnwrap(findButton("reader.inspector.mode.0", in: panes[2].viewController.view))
        pages.performClick(nil)
        XCTAssertEqual(app.inspectorModeIndex, 0)
        XCTAssertEqual(app.rightSidebarModeLabel.alignment, .center)
        XCTAssertEqual(app.rightSidebarModeLabel.stringValue, "Pages · \(app.pdfView.document?.pageCount ?? 0)")
        for width: CGFloat in [740, 1280] {
            window.setContentSize(NSSize(width: width, height: 720))
            rail.layoutSubtreeIfNeeded()
            let positions = buttons.map { rail.convert($0.bounds, from: $0) }
            XCTAssertEqual(positions.map(\.minX), positions.map(\.minX).sorted())
            XCTAssertTrue(positions.allSatisfy { rail.bounds.insetBy(dx: -1, dy: -1).contains($0) })
            XCTAssertEqual(positions[0].width, 24, accuracy: 0.5)
            XCTAssertEqual(positions[1].width, 24, accuracy: 0.5)
        }
        let chrome = try XCTUnwrap(window.contentView?.superview)
        let point = inspector.convert(NSPoint(x: inspector.bounds.midX, y: inspector.bounds.midY), to: chrome.superview)
        let hit = chrome.hitTest(point)
        XCTAssertTrue(hit === inspector || hit?.isDescendant(of: inspector) == true, "Hit: \(String(describing: hit))")

        let thumbnails = app.pdfPageThumbnailController.tableView
        let pageCell = try XCTUnwrap(thumbnails.view(atColumn: 0, row: 1, makeIfNecessary: true))
        let thumbnail = try XCTUnwrap(pageCell.subviews.compactMap { $0 as? NSImageView }.first)
        let caption = try XCTUnwrap(pageCell.subviews.compactMap { $0 as? NSTextField }.first)
        pageCell.layoutSubtreeIfNeeded()
        let inspectorCenter = panes[2].viewController.view.bounds.midX
        let inspectorView = panes[2].viewController.view
        XCTAssertEqual(inspectorView.convert(thumbnail.bounds, from: thumbnail).midX, inspectorCenter, accuracy: 1)
        XCTAssertEqual(inspectorView.convert(caption.bounds, from: caption).midX, inspectorCenter, accuracy: 1)
        let document = try XCTUnwrap(app.pdfView.document)
        let originalPage = try XCTUnwrap(document.page(at: 1))
        app.pdfView.go(to: originalPage)
        buttons[3].performClick(nil)
        XCTAssertEqual(app.pdfView.currentPage.map { document.index(for: $0) }, 2)
        buttons[2].performClick(nil)
        XCTAssertEqual(app.pdfView.currentPage.map { document.index(for: $0) }, 1)
        buttons[5].performClick(nil)
        XCTAssertEqual(buttons[5].title, "100%")
        try capture(window, named: "reader")
        window.setContentSize(NSSize(width: 740, height: 720))
        try capture(window, named: "reader-compact")
        window.setContentSize(NSSize(width: 1280, height: 720))
        app.switchSidebarToIndex(0)
        try capture(window, named: "reader-thumbnails")
        app.togglePresentationMode(nil)
        XCTAssertTrue(rail.isHidden)
        app.togglePresentationMode(nil)
        XCTAssertTrue(!rail.isHidden)
        homeButton.performClick(nil)
        XCTAssertFalse(rail.isDescendant(of: try XCTUnwrap(window.contentView)))
        XCTAssertEqual(window.toolbar?.identifier, "IridescenceHomeToolbar")
        XCTAssertEqual(home.filterField.stringValue, "Survey")
        XCTAssertEqual(home.displayedEntries.map(\.title), ["Acoustic Survey"])
    }

    func testSettingsTabsAndWorkspaceCheckbox() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let controller = SettingsWindowController()
        let settings = SettingsManager.shared
        let previous = settings.showHiddenFiles
        defer { settings.showHiddenFiles = previous }
        controller.showWindow()
        let window = try XCTUnwrap(controller.window)
        window.orderOut(nil)
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        for index in 0..<5 {
            let tab = try XCTUnwrap(findButton("settings.tab.\(index)", in: content))
            tab.performClick(nil)
            XCTAssertEqual(controller.activeTabIndex, index)
            XCTAssertEqual(tab.accessibilityValue() as? Int, 1)
        }
        let responder = window.firstResponder
        controller.selectTab(index: 2)
        XCTAssertTrue(window.firstResponder === responder)
        let checkbox = try XCTUnwrap(findButton("Show hidden files and dot-directories in Explorer", in: content))
        XCTAssertEqual(checkbox.accessibilityRole(), .checkBox)
        XCTAssertEqual(checkbox.state == .on, previous)
        try capture(window, named: "settings")
        checkbox.performClick(nil)
        XCTAssertEqual(settings.showHiddenFiles, !previous)
        controller.syncControlsFromSettings()
        XCTAssertEqual(checkbox.state == .on, !previous)
    }

    private func capture(_ window: NSWindow, named name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["IRIDESCENCE_HOME_QA_DIR"] else { return }
        for appearance: NSAppearance.Name in [.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            VisualQAHarness.pumpRunLoop(0.15)
            let chrome = try XCTUnwrap(window.contentView?.superview)
            chrome.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(chrome.bitmapImageRepForCachingDisplay(in: chrome.bounds))
            chrome.cacheDisplay(in: chrome.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            let theme = appearance == .darkAqua ? "dark" : "light"
            try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(theme).png"))
        }
    }

    private func findButton(_ id: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.accessibilityIdentifier() == id || button.title == id { return button }
        for child in view.subviews {
            if let button = findButton(id, in: child) { return button }
        }
        return nil
    }
}
