import AppKit
import XCTest
@testable import IridescenceCore

@MainActor
final class WorkspaceHeaderTests: XCTestCase {
    func testWorkspaceHeaderRoutesEveryPointToTheSameButton() throws {
        _ = NSApplication.shared
        let controller = WorkspaceOutlineController()
        let button = try XCTUnwrap(controller.headerLabel.superview as? NSButton)
        let parent = try XCTUnwrap(button.superview)
        controller.containerView.layoutSubtreeIfNeeded()

        XCTAssertGreaterThan(button.bounds.width, 100)
        XCTAssertEqual(button.bounds.width, parent.bounds.width, accuracy: 1)
        XCTAssertEqual(button.accessibilityRole(), .button)
        XCTAssertEqual(button.accessibilityLabel(), "Switch Workspace")
        XCTAssertTrue(button.target === controller)
        XCTAssertEqual(button.action, NSSelectorFromString("showWorkspaces:"))

        for fraction in [0.02, 0.1, 0.3, 0.6, 0.95] {
            let point = NSPoint(x: button.bounds.width * fraction, y: button.bounds.midY)
            XCTAssertTrue(button.hitTest(button.convert(point, to: parent)) === button,
                          "The workspace button should receive clicks across the entire header")
        }

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Workspace Header \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        controller.loadWorkspace(rootURL: folder)

        XCTAssertEqual(controller.headerLabel.stringValue, folder.lastPathComponent)
        XCTAssertEqual(button.accessibilityValue() as? String, folder.lastPathComponent)
    }

    func testWorkspaceMenuShowsCurrentFolderOnceAndUpdatesAfterSwitching() throws {
        let app = NSApplication.shared
        let controller = WorkspaceOutlineController()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = root.appendingPathComponent("First Workspace")
        let second = root.appendingPathComponent("Second Workspace")
        for folder in [first, second] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }

        controller.loadWorkspace(rootURL: first)
        XCTAssertEqual(controller.workspaceMenu(recent: []).items.first?.title, first.lastPathComponent)
        let recents = [second.path, first.path + "/."]
        let menu = controller.workspaceMenu(recent: recents)
        let items = menu.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(items.map(\.title), [first.lastPathComponent, second.lastPathComponent, "Open Workspace…"])
        XCTAssertEqual(items.map(\.state), [.on, .off, .off])

        var switched: [URL] = []
        controller.onOpenFolderAsWorkspace = { switched.append($0) }
        for item in items.prefix(2) {
            XCTAssertTrue(app.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }
        XCTAssertEqual(switched.map(\.path), [second.path])

        controller.loadWorkspace(rootURL: second)
        let updated = controller.workspaceMenu(recent: recents).items
        XCTAssertEqual(updated.first?.title, second.lastPathComponent)
        XCTAssertEqual(updated.first?.state, .on)
    }
}
