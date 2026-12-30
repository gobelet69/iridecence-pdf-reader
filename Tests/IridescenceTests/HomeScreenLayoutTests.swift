import AppKit
import PDFKit
import XCTest
@testable import IridescenceCore

@MainActor
final class HomeScreenLayoutTests: XCTestCase {
    func testHomeToolbarAndDocumentActionsAtStandardAndCompactWidths() throws {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        let defaults = UserDefaults.standard
        let keys = [SettingsKeys.recentFiles, SettingsKeys.recentItems, SettingsKeys.recentWorkspaces, SettingsKeys.favoriteFiles, SettingsKeys.homeFavorites]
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
        defaults.removeObject(forKey: SettingsKeys.homeFavorites)
        let positionKey = "PDFPos_\(UIConstants.canonicalPath(documents[0].path))"
        defer { defaults.removeObject(forKey: positionKey) }
        defaults.set(["PageIndex": 1, "TotalPages": 3, "LastReadTime": 1.0], forKey: positionKey)

        let app = AppDelegate()
        app.buildMainWindowAndViews()
        app.configureCallbacks()
        let window = try XCTUnwrap(app.window)
        window.orderOut(nil)
        defer { window.close() }

        XCTAssertNil(app.loadedPalette)
        let home = try XCTUnwrap(app.homeScreenController)
        XCTAssertEqual(window.toolbarStyle, .unified)
        XCTAssertTrue(home.filterField.isDescendant(of: app.homeRail))
        let settingsButton = try XCTUnwrap(findControl("home.rail.settings", in: app.homeRail))
        XCTAssertEqual(settingsButton.action, #selector(AppDelegate.openSettings(_:)))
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
            let sidebar = try XCTUnwrap(home.splitViewController.splitViewItems.first?.viewController.view)
            let sidebarFrame = hierarchy.convert(sidebar.bounds, from: sidebar)
            XCTAssertTrue(sidebarFrame.contains(pdf))
            XCTAssertTrue(sidebarFrame.contains(folder))
            XCTAssertLessThan(title.minY, hierarchy.bounds.maxY)
            XCTAssertGreaterThanOrEqual(pdf.minY, folder.maxY)
            XCTAssertEqual(folder.minY - sidebarFrame.minY, 12, accuracy: 1)
        }

        home.toggleFavorite(forPath: workspaces[0].path, isWorkspace: true)
        XCTAssertEqual(HomeFavorite.load().map(\.isWorkspace), [true, false])
        for item in workspaces.dropFirst() { home.toggleFavorite(forPath: item.path, isWorkspace: true) }
        for item in documents where item != documents[1] { home.toggleFavorite(forPath: item.path) }
        for index in 1...2 {
            let item = folder.appendingPathComponent("Appendix \(index).pdf")
            VisualQAHarness.ensureRichTestPDF(at: item.path, title: "Appendix \(index)")
            home.toggleFavorite(forPath: item.path)
        }
        XCTAssertEqual(HomeFavorite.load().count, 10)
        XCTAssertTrue(home.moveFavorite(path: workspaces[0].path, relativeTo: HomeFavorite.load()[0].path, after: false))
        XCTAssertEqual(HomeFavorite.load().first?.path, workspaces[0].path)
        window.contentView?.layoutSubtreeIfNeeded()
        home.favoriteGrid.layoutSubtreeIfNeeded()
        XCTAssertEqual(home.favoriteGrid.numberOfItems(inSection: 0), 9)
        let gridLayout = try XCTUnwrap(home.favoriteGrid.collectionViewLayout)
        let tiles = try (0...3).map {
            try XCTUnwrap(gridLayout.layoutAttributesForItem(at: IndexPath(item: $0, section: 0))).frame
        }
        XCTAssertEqual(tiles[0].midY, tiles[2].midY, accuracy: 0.5)
        XCTAssertLessThan(tiles[0].midX, tiles[2].midX)
        XCTAssertEqual(tiles[0].midX, tiles[3].midX, accuracy: 0.5)
        XCTAssertLessThan(tiles[0].midY, tiles[3].midY)
        let homeSidebar = try XCTUnwrap(findControl("home.rail.sidebar", in: app.homeRail) as? ReaderRailControl)
        XCTAssertTrue(window.makeFirstResponder(homeSidebar))
        XCTAssertFalse(homeSidebar.showsKeyboardFocus)
        XCTAssertNotNil(homeSidebar.sidebarOpenSymbol)
        XCTAssertTrue(homeSidebar.displayedSymbol === homeSidebar.sidebarOpenSymbol)
        XCTAssertEqual(homeSidebar.cell?.focusRingType, NSFocusRingType.none)
        let homeTitle = try XCTUnwrap(findControl("home.rail.title", in: app.homeRail))
        for view in [homeSidebar, homeTitle, home.filterField, settingsButton] {
            assertCentered(view, on: app.homeRail)
        }
        try assertWindowControls(in: window, rail: app.homeRail)
        try assertClickable(home.filterField, in: window)
        try assertClickable(settingsButton, in: window)
        try capture(window, named: "home")
        let frameBeforeCollapse = window.frame
        let recentTop = hierarchy.convert(home.sectionTitleLabel.bounds, from: home.sectionTitleLabel).maxY
        app.toggleLeftSidebar(nil)
        hierarchy.layoutSubtreeIfNeeded()
        home.favoriteGrid.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.frame, frameBeforeCollapse)
        XCTAssertTrue(homeSidebar.displayedSymbol === homeSidebar.symbol)
        XCTAssertEqual(hierarchy.convert(home.sectionTitleLabel.bounds, from: home.sectionTitleLabel).maxY, recentTop, accuracy: 1)
        let wideTile = try XCTUnwrap(gridLayout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
        XCTAssertGreaterThan(wideTile.frame.width, tiles[0].width)
        let clip = home.documentScrollView.contentView
        let col = try XCTUnwrap(home.documentTableView.tableColumns.first)
        XCTAssertEqual(col.width, clip.bounds.width, accuracy: 2)
        try capture(window, named: "home-collapsed")
        app.toggleLeftSidebar(nil)
        let more = try XCTUnwrap(findButton("home.favorites.more", in: hierarchy))
        more.performClick(nil)
        XCTAssertEqual(home.activeCategory, .favorites)
        XCTAssertEqual(home.displayedEntries.count, 10)
        XCTAssertEqual(home.displayedEntries.first?.path, workspaces[0].path)
        home.sidebarOutlineView.selectRowIndexes(IndexSet(integer: HomeSidebarItem.home.rawValue), byExtendingSelection: false)

        home.filterField.stringValue = "Survey"
        home.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertEqual(home.displayedEntries.map(\.title), ["Acoustic Survey"])
        app.toggleLeftSidebar(nil)
        XCTAssertTrue(home.splitViewController.splitViewItems.first?.isCollapsed == true)
        app.toggleLeftSidebar(nil)
        XCTAssertTrue(home.splitViewController.splitViewItems.first?.isCollapsed == false)

        app.openFile(at: documents[0])
        XCTAssertEqual(window.toolbarStyle, .unified)
        let rail = app.readerRail
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(rail.bounds.height, 52, accuracy: 0.5)
        let names = ["explorer", "home", "previous", "next", "minus", "zoom", "plus", "markup", "tabs", "inspector"]
        let buttons = try names.map { try XCTUnwrap(findControl("reader.rail.\($0)", in: rail)) }
        let explorer = try XCTUnwrap(buttons[0] as? ReaderRailControl)
        let homeButton = buttons[1]
        let inspector = try XCTUnwrap(buttons[9] as? ReaderRailControl)
        try assertWindowControls(in: window, rail: rail)
        let titleBlock = try XCTUnwrap(findControl("reader.rail.title", in: rail)?.superview)
        assertCentered(titleBlock, on: rail)
        for button in buttons { assertCentered(button, on: rail) }
        let panes = try XCTUnwrap((window.contentViewController?.children.first as? NSSplitViewController)?.splitViewItems)
        XCTAssertTrue(panes[0].isCollapsed && panes[2].isCollapsed)
        XCTAssertTrue(explorer.displayedSymbol === explorer.symbol)
        XCTAssertTrue(inspector.displayedSymbol === inspector.symbol)
        XCTAssertEqual((explorer.accessibilityValue() as? NSNumber)?.boolValue, false)
        try click(explorer, releaseInside: false)
        XCTAssertTrue(panes[0].isCollapsed)
        XCTAssertFalse(explorer.isHighlighted)
        try click(explorer)
        XCTAssertFalse(panes[0].isCollapsed)
        XCTAssertEqual((explorer.accessibilityValue() as? NSNumber)?.boolValue, true)
        XCTAssertTrue(panes[2].isCollapsed)
        inspector.performClick(nil)
        XCTAssertFalse(panes[0].isCollapsed)
        XCTAssertFalse(panes[2].isCollapsed)
        XCTAssertTrue(explorer.displayedSymbol === explorer.sidebarOpenSymbol)
        XCTAssertTrue(inspector.displayedSymbol === inspector.sidebarOpenSymbol)
        XCTAssertEqual((inspector.accessibilityValue() as? NSNumber)?.boolValue, true)
        XCTAssertTrue(inspector.toolTip?.hasPrefix("Hide PDF Inspector") == true)
        let pages = try XCTUnwrap(findButton("reader.inspector.mode.0", in: panes[2].viewController.view))
        pages.performClick(nil)
        XCTAssertEqual(app.inspectorModeIndex, 0)
        XCTAssertEqual(app.rightSidebarModeLabel.alignment, .center)
        XCTAssertEqual(app.rightSidebarModeLabel.stringValue, "Pages · \(app.pdfView.document?.pageCount ?? 0)")
        for width: CGFloat in [740, 1280] {
            window.setContentSize(NSSize(width: width, height: 720))
            window.contentView?.layoutSubtreeIfNeeded()
            let positions = buttons.map { rail.convert($0.bounds, from: $0) }
            XCTAssertEqual(positions.map(\.minX), positions.map(\.minX).sorted())
            XCTAssertTrue(positions.allSatisfy { rail.bounds.insetBy(dx: -1, dy: -1).contains($0) })
            XCTAssertEqual(positions[0].width, 38, accuracy: 0.5)
            for index in [0, 8, 9] {
                XCTAssertEqual(positions[index].width, positions[index].height, accuracy: 0.01)
            }
            let tabBottom = rail.convert(app.tabBarView.bounds, from: app.tabBarView).minY
            let workspaceButton = try XCTUnwrap(app.workspaceController.headerLabel.superview)
            for control in [workspaceButton, pages] {
                XCTAssertEqual(control.bounds.height, ReaderAppearance.paneControlHeight, accuracy: 0.01)
                XCTAssertEqual(rail.convert(control.bounds, from: control).midY,
                               rail.convert(app.tabBarView.bounds, from: app.tabBarView).midY, accuracy: 0.5)
            }
            for header in [workspaceButton.superview, pages.superview?.superview] {
                let header = try XCTUnwrap(header)
                XCTAssertEqual(rail.convert(header.bounds, from: header).minY, tabBottom, accuracy: 0.01)
            }
            XCTAssertEqual(positions.map(\.width), [38, 36, 36, 36, 36, 45, 36, 46, 38, 38])
            XCTAssertEqual(positions[1].minX - positions[0].maxX, 7, accuracy: 0.5)
            let markupFrame = try XCTUnwrap(buttons[7].superview.map { rail.convert($0.bounds, from: $0) })
            XCTAssertEqual(positions[8].minX - markupFrame.maxX, 9, accuracy: 0.5)
            XCTAssertEqual(positions[9].minX - positions[8].maxX, 9, accuracy: 0.5)
            XCTAssertEqual(rail.bounds.maxX - positions[9].maxX, 12, accuracy: 0.5)
            XCTAssertEqual(positions[0].midY, positions[8].midY, accuracy: 0.5)
        }
        for button in buttons where button.isEnabled {
            try assertClickable(button, in: window)
        }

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
        try click(buttons[3])
        XCTAssertEqual(app.pdfView.currentPage.map { document.index(for: $0) }, 2)
        try click(buttons[2])
        XCTAssertEqual(app.pdfView.currentPage.map { document.index(for: $0) }, 1)
        buttons[5].performClick(nil)
        XCTAssertEqual((buttons[5] as? ReaderRailControl)?.title, "100%")
        try capture(window, named: "reader")
        for button in buttons where button.isEnabled {
            button.isHighlighted = true
            XCTAssertTrue(button.isHighlighted)
            button.isHighlighted = false
            XCTAssertFalse(button.isHighlighted)
        }
        let next = try XCTUnwrap(buttons[3] as? ReaderRailControl)
        let navigation = try XCTUnwrap(next.superview as? ReaderRailGroup)
        let navigationSegment = try XCTUnwrap(navigation.segmentFrame(for: next))
        XCTAssertEqual(navigationSegment.maxX, navigation.bounds.maxX, accuracy: 0.01)
        XCTAssertLessThan(navigationSegment.minX, next.frame.minX)
        let markup = try XCTUnwrap(buttons[7] as? ReaderRailControl)
        let markupGroup = try XCTUnwrap(markup.superview as? ReaderRailGroup)
        XCTAssertEqual(markupGroup.bounds.width, 52, accuracy: 0.5)
        XCTAssertEqual(markupGroup.segmentFrame(for: markup), markupGroup.bounds)
        next.isHighlighted = true
        markup.isHighlighted = true
        try capture(window, named: "reader-pressed")
        next.isHighlighted = false
        markup.isHighlighted = false
        for button in [explorer, inspector] {
            XCTAssertEqual(button.focusRingType, .none)
            XCTAssertFalse(button.cell is NSButtonCell)
            button.isHighlighted = true
        }
        try capture(window, named: "reader-sidebar-pressed")
        explorer.isHighlighted = false
        inspector.isHighlighted = false
        let firstTab = try XCTUnwrap(findControl("reader.tab.0", in: app.tabBarView))
        XCTAssertFalse(firstTab.cell is NSButtonCell)
        firstTab.isHighlighted = true
        try capture(window, named: "reader-tab-pressed")
        firstTab.isHighlighted = false
        window.setContentSize(NSSize(width: 740, height: 720))
        try capture(window, named: "reader-compact")
        window.setContentSize(NSSize(width: 1280, height: 720))
        app.switchSidebarToIndex(0)
        try capture(window, named: "reader-thumbnails")
        let normalHeight = app.pdfView.bounds.height
        app.togglePresentationMode(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(app.pdfView.bounds.height, normalHeight)
        XCTAssertEqual(app.tabBarView.bounds.height, TabBarView.barHeight)
        XCTAssertTrue(app.tabBarView.isHidden)
        XCTAssertTrue(rail.isHidden)
        XCTAssertEqual(window.toolbar?.isVisible, false)
        app.togglePresentationMode(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(app.pdfView.bounds.height, normalHeight, accuracy: 1)
        XCTAssertTrue(!rail.isHidden)
        XCTAssertEqual(window.toolbar?.isVisible, true)
        homeButton.performClick(nil)
        XCTAssertFalse(rail.isDescendant(of: try XCTUnwrap(window.contentView)))
        XCTAssertTrue(app.homeRail.isDescendant(of: try XCTUnwrap(window.contentView)))
        XCTAssertEqual(home.filterField.stringValue, "Survey")
        XCTAssertEqual(home.displayedEntries.map(\.title), ["Acoustic Survey"])

        app.openFile(at: documents[1])
        app.openFile(at: documents[2])
        window.contentView?.layoutSubtreeIfNeeded()
        let secondTab = try XCTUnwrap(findControl("reader.tab.1", in: app.tabBarView))
        try click(secondTab)
        XCTAssertEqual(app.tabManager.activeIndex, 1)
        app.switchToTab(at: 2)
        let tabMenu = app.tabBarView.tabActionsMenu(keeping: app.tabManager.activeIndex)
        XCTAssertEqual(tabMenu.items.map(\.title), ["Close Other Tabs", "Close All Tabs"])
        let closeOthers = try XCTUnwrap(tabMenu.item(at: 0))
        XCTAssertTrue(application.sendAction(try XCTUnwrap(closeOthers.action), to: closeOthers.target, from: closeOthers))
        XCTAssertEqual(app.tabManager.tabs.map(\.path), [documents[2].path])
        let closeAllMenu = app.tabBarView.tabActionsMenu(keeping: 0)
        let closeAll = try XCTUnwrap(closeAllMenu.item(at: 1))
        XCTAssertTrue(application.sendAction(try XCTUnwrap(closeAll.action), to: closeAll.target, from: closeAll))
        XCTAssertEqual(app.tabManager.tabCount, 0)
        XCTAssertEqual(app.contentMode, .home)

        app.openFolder(at: workspaces[0])
        XCTAssertEqual(app.contentMode, .workspace)
        XCTAssertFalse(app.tabBarView.isHidden)
        let workspacePDF = workspaces[0].appendingPathComponent("Fieldwork.pdf")
        VisualQAHarness.ensureRichTestPDF(at: workspacePDF.path, title: "Fieldwork")
        app.openFile(at: workspacePDF, fromWorkspaceSidebar: true)
        if app.inspectorSplitItem.isCollapsed { app.toggleRightSidebar(nil) }
        window.contentView?.layoutSubtreeIfNeeded()
        let liveWorkspaceHeader = try XCTUnwrap(app.workspaceController.headerLabel.superview?.superview)
        let inspectorHeader = try XCTUnwrap(pages.superview?.superview)
        let tabBaseline = rail.convert(app.tabBarView.bounds, from: app.tabBarView).minY
        for header in [liveWorkspaceHeader, inspectorHeader] {
            XCTAssertEqual(rail.convert(header.bounds, from: header).minY, tabBaseline, accuracy: 0.01)
        }
        try capture(window, named: "workspace")
        XCTAssertNil(app.loadedPalette)
        let palette = app.commandPaletteController
        XCTAssertTrue(palette === app.commandPaletteController)
        XCTAssertEqual(palette.workspaceRootProvider?(), app.workspaceController.rootNode?.path)
        XCTAssertNotNil(palette.onTriggerAction)
    }

    func testSingleDocumentModeReleasesTabsAndRestoresOnlyTheActivePDF() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let defaults = UserDefaults.standard
        let keys = [SettingsKeys.documentTabsEnabled, SettingsKeys.openInNewTab,
                    SettingsKeys.restoreWorkspaceDocument, SettingsKeys.restoreWorkspaceTabs,
                    SettingsKeys.workspaceSessions, SettingsKeys.deepWorkspaceSearch,
                    SettingsKeys.recentFiles, SettingsKeys.recentItems, SettingsKeys.recentWorkspaces]
        let previous = keys.map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in previous { defaults.set(value, forKey: key) }
        }
        let settings = SettingsManager.shared
        settings.documentTabsEnabled = true
        settings.openInNewTab = true
        settings.restoreWorkspaceDocument = true
        settings.restoreWorkspaceTabs = true
        settings.deepWorkspaceSearch = false

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ["First", "Second", "Third"].map { root.appendingPathComponent($0 + ".pdf") }
        for file in files {
            VisualQAHarness.ensureRichTestPDF(at: file.path, title: file.lastPathComponent, forceSynthetic: true)
        }

        let app = AppDelegate()
        app.buildMainWindowAndViews()
        app.window.orderOut(nil)
        defer { app.window.close() }
        app.openFolder(at: root)
        app.openFile(at: files[0], fromWorkspaceSidebar: true)
        app.openFile(at: files[1], fromWorkspaceSidebar: true, pageIndex: 1)
        XCTAssertEqual(app.tabManager.tabCount, 2)
        let closedTab = { [weak tab = app.tabManager.tabs.first] in tab }
        let current = try XCTUnwrap(app.pdfView.document)
        XCTAssertEqual(current.pageCount, 3)
        let page = app.pdfView.currentPage
        let zoom = app.pdfView.scaleFactor

        let toggle = try XCTUnwrap(findControl("reader.rail.tabs", in: app.readerRail))
        toggle.performClick(nil)
        XCTAssertFalse(settings.documentTabsEnabled)
        XCTAssertFalse(SettingsManager(defaults: defaults).documentTabsEnabled)
        XCTAssertEqual((toggle.accessibilityValue() as? NSNumber)?.boolValue, false)
        XCTAssertTrue(app.tabBarView.isHidden)
        XCTAssertEqual(app.tabManager.tabCount, 1)
        XCTAssertNil(closedTab())
        XCTAssertTrue(app.pdfView.document === current)
        XCTAssertTrue(app.pdfView.currentPage === page)
        XCTAssertEqual(app.pdfView.scaleFactor, zoom)

        let editedPage = try XCTUnwrap(current.page(at: 0))
        let note = PDFAnnotation(bounds: NSRect(x: 100, y: 120, width: 20, height: 20), forType: .text, withProperties: nil)
        note.contents = "Save before switching"
        editedPage.addAnnotation(note)
        app.markDocumentEdited(true)
        app.openFile(at: files[2], fromWorkspaceSidebar: true, pageIndex: 2)
        XCTAssertTrue(app.pdfView.document === current)
        for _ in 0..<100 where app.tabManager.activeTab?.path != files[2].path {
            try await Task.sleep(for: .milliseconds(20))
        }
        let saved = try XCTUnwrap(PDFDocument(url: files[1]))
        XCTAssertTrue(saved.page(at: 0)?.annotations.contains { $0.contents == note.contents } == true)
        XCTAssertEqual(app.tabManager.tabs.map(\.path), [files[2].path])
        let third = try XCTUnwrap(app.pdfView.document)
        XCTAssertEqual(app.pdfView.currentPage.map { third.index(for: $0) }, 2)
        app.reopenClosedTab(nil)
        XCTAssertEqual(app.tabManager.tabs.map(\.path), [files[2].path])

        // Use a saved session from an earlier multi-tab run.
        app.closeAllTabs()
        settings.saveWorkspaceSession(root: root.path, paths: files.map(\.path), active: files[1].path)
        app.openFolder(at: root)
        XCTAssertEqual(app.tabManager.tabs.map(\.path), [files[1].path])
        XCTAssertTrue(app.tabBarView.isHidden)

        toggle.performClick(nil)
        XCTAssertTrue(settings.documentTabsEnabled)
        XCTAssertFalse(app.tabBarView.isHidden)
        app.openFile(at: files[2], fromWorkspaceSidebar: true)
        XCTAssertEqual(app.tabManager.tabs.map(\.path), [files[1].path, files[2].path])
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
        for index in 0..<SettingsWindowController.SettingsTab.allCases.count {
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

    private func assertCentered(_ view: NSView, on rail: NSView) {
        XCTAssertEqual(rail.convert(view.bounds, from: view).midY, rail.bounds.midY, accuracy: 0.5)
    }

    private func assertWindowControls(in window: NSWindow, rail: NSView) throws {
        for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            let button = try XCTUnwrap(window.standardWindowButton(kind))
            assertCentered(button, on: rail)
            try assertClickable(button, in: window)
        }
    }

    private func assertClickable(_ view: NSView, in window: NSWindow) throws {
        let chrome = try XCTUnwrap(window.contentView?.superview)
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: chrome.superview)
        let hit = chrome.hitTest(point)
        XCTAssertTrue(hit === view || hit?.isDescendant(of: view) == true, "Hit: \(String(describing: hit))")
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

    private func click(_ control: NSControl, releaseInside: Bool = true) throws {
        let control = try XCTUnwrap(control as? ReaderPressControl)
        let center = NSPoint(x: control.bounds.midX, y: control.bounds.midY)
        let outside = NSPoint(x: control.bounds.maxX + 6, y: center.y)
        // Deliver the release to this control without relying on the runner's shared event queue.
        control.trackMousePress { (.leftMouseUp, releaseInside ? center : outside) }
    }

    private func findControl(_ id: String, in view: NSView) -> NSControl? {
        if let control = view as? NSControl, control.accessibilityIdentifier() == id { return control }
        return view.subviews.lazy.compactMap { self.findControl(id, in: $0) }.first
    }

    private func findButton(_ id: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.accessibilityIdentifier() == id || button.title == id { return button }
        for child in view.subviews {
            if let button = findButton(id, in: child) { return button }
        }
        return nil
    }
}
