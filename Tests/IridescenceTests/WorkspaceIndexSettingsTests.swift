import AppKit
import Foundation
import PDFKit
import XCTest
@testable import IridescenceCore

@MainActor
final class WorkspaceIndexSettingsTests: XCTestCase {

    func testIndexingSettingsPersistenceAndRestoreDefaults() {
        let suite = "com.iridecence.tests.indexsettings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let mgr = SettingsManager(defaults: defaults)
        XCTAssertEqual(mgr.indexingEngineMode, 0)
        XCTAssertEqual(mgr.indexingPerformanceMode, 0)
        XCTAssertEqual(mgr.indexMaxFileSizeMB, 0)
        XCTAssertEqual(mgr.indexMaxFileSizeBytes, 0)

        mgr.indexingEngineMode = 2
        mgr.indexingPerformanceMode = 3
        mgr.indexMaxFileSizeMB = 100
        XCTAssertEqual(mgr.indexingEngineMode, 2)
        XCTAssertEqual(mgr.indexingPerformanceMode, 3)
        XCTAssertEqual(mgr.indexMaxFileSizeMB, 100)
        XCTAssertEqual(mgr.indexMaxFileSizeBytes, 100 * 1024 * 1024)

        // Clamping checks
        mgr.indexingEngineMode = 99
        mgr.indexingPerformanceMode = -4
        mgr.indexMaxFileSizeMB = -10
        XCTAssertEqual(mgr.indexingEngineMode, 2)
        XCTAssertEqual(mgr.indexingPerformanceMode, 0)
        XCTAssertEqual(mgr.indexMaxFileSizeMB, 0)

        mgr.restoreAllDefaults()
        XCTAssertEqual(mgr.indexingEngineMode, 0)
        XCTAssertEqual(mgr.indexingPerformanceMode, 0)
        XCTAssertEqual(mgr.indexMaxFileSizeMB, 0)
        XCTAssertTrue(mgr.deepWorkspaceSearch)
    }

    func testWorkspaceIndexProgressSnapshotRebuildAndClear() throws {
        let rootDir = FileManager.default.temporaryDirectory.appendingPathComponent("IndexTests-\(UUID().uuidString)")
        let wsDir = rootDir.appendingPathComponent("Papers")
        try FileManager.default.createDirectory(at: wsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let pdfA = wsDir.appendingPathComponent("Alpha.pdf").path
        let pdfB = wsDir.appendingPathComponent("Beta.pdf").path
        VisualQAHarness.ensureRichTestPDF(at: pdfA, title: "Alpha Paper", forceSynthetic: true)
        VisualQAHarness.ensureRichTestPDF(at: pdfB, title: "Beta Paper", forceSynthetic: true)

        let legacyCache = rootDir.appendingPathComponent("workspace_index.bin")
        let index = WorkspaceIndex()

        let gen1 = index.beginWorkspace()
        index.indexWorkspaceDirectory(
            wsDir.path,
            generation: gen1,
            legacyCache: legacyCache,
            engineModeOverride: 2,
            performanceModeOverride: 2,
            maxFileSizeBytesOverride: 0
        )

        let snap1 = index.snapshot
        XCTAssertEqual(snap1.phase, .ready)
        XCTAssertEqual(snap1.totalFiles, 2)
        XCTAssertEqual(snap1.processedFiles, 2)
        XCTAssertEqual(snap1.parsedFiles, 2)
        XCTAssertEqual(snap1.cachedFiles, 0)
        XCTAssertEqual(snap1.indexedDocuments, 2)
        XCTAssertGreaterThanOrEqual(snap1.indexedPages, 2)
        XCTAssertEqual(snap1.progressFraction, 1.0, accuracy: 0.0001)
        XCTAssertGreaterThan(snap1.workspaceCacheBytes, 0)
        XCTAssertGreaterThanOrEqual(snap1.totalCacheBytes, snap1.workspaceCacheBytes)
        XCTAssertNotNil(snap1.lastCompletedAt)
        XCTAssertEqual(snap1.engine, .inProcess)

        // Second pass with warm cache should load via mmap with 0 parsed files
        let gen2 = index.beginWorkspace()
        index.indexWorkspaceDirectory(
            wsDir.path,
            generation: gen2,
            legacyCache: legacyCache,
            engineModeOverride: 2,
            performanceModeOverride: 0,
            maxFileSizeBytesOverride: 0
        )
        let snap2 = index.snapshot
        XCTAssertEqual(snap2.phase, .ready)
        XCTAssertEqual(snap2.cachedFiles, 2)
        XCTAssertEqual(snap2.parsedFiles, 0)
        XCTAssertEqual(snap2.engine, .cached)

        // Removing workspace cache forces full re-parse on next pass
        index.removeWorkspaceCache(forRoot: wsDir.path, legacyCache: legacyCache)
        let gen3 = index.beginWorkspace()
        index.indexWorkspaceDirectory(
            wsDir.path,
            generation: gen3,
            legacyCache: legacyCache,
            engineModeOverride: 2,
            performanceModeOverride: 3,
            maxFileSizeBytesOverride: 0
        )
        let snap3 = index.snapshot
        XCTAssertEqual(snap3.phase, .ready)
        XCTAssertEqual(snap3.parsedFiles, 2)
        XCTAssertEqual(snap3.cachedFiles, 0)

        // Clear all caches drops documents, disk bytes, and deletes cache directory
        index.clearAllCaches(workspaceRoot: wsDir.path, isEnabled: true, legacyCache: legacyCache)
        let snapCleared = index.snapshot
        XCTAssertEqual(snapCleared.phase, .idle)
        XCTAssertEqual(snapCleared.indexedDocuments, 0)
        XCTAssertEqual(snapCleared.indexedPages, 0)
        XCTAssertEqual(snapCleared.workspaceCacheBytes, 0)
        XCTAssertEqual(snapCleared.totalCacheBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: WorkspaceIndex.workspaceCacheFileURL(forRoot: wsDir.path, legacyCache: legacyCache).path))
    }

    func testWorkspaceIndexMaxFileSizeFilter() throws {
        let rootDir = FileManager.default.temporaryDirectory.appendingPathComponent("IndexSizeTests-\(UUID().uuidString)")
        let wsDir = rootDir.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: wsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let smallURL = wsDir.appendingPathComponent("SmallDoc.pdf")
        let largeURL = wsDir.appendingPathComponent("LargeDoc.pdf")
        try createTextPDF(at: smallURL, pages: ["SmallNeedleToken page one"])
        let largePages = (0..<24).map { idx in
            "LargeNeedleToken page \(idx) " + String(repeating: "padding content block ", count: 25)
        }
        try createTextPDF(at: largeURL, pages: largePages)

        let smallSize = ((try FileManager.default.attributesOfItem(atPath: smallURL.path))[.size] as? NSNumber)?.uint64Value ?? 0
        let largeSize = ((try FileManager.default.attributesOfItem(atPath: largeURL.path))[.size] as? NSNumber)?.uint64Value ?? 0
        XCTAssertLessThan(smallSize, largeSize)

        let threshold = smallSize + 1
        let legacyCache = rootDir.appendingPathComponent("workspace_index.bin")
        let index = WorkspaceIndex()
        let gen = index.beginWorkspace()
        index.indexWorkspaceDirectory(
            wsDir.path,
            generation: gen,
            legacyCache: legacyCache,
            engineModeOverride: 2,
            performanceModeOverride: 0,
            maxFileSizeBytesOverride: threshold
        )

        let snap = index.snapshot
        XCTAssertEqual(snap.phase, .ready)
        XCTAssertEqual(snap.skippedOversizedFiles, 1)
        XCTAssertEqual(snap.indexedDocuments, 1)
        XCTAssertEqual(index.search("SmallNeedleToken").map(\.pdfPath), [smallURL.path])
        XCTAssertTrue(index.search("LargeNeedleToken").isEmpty)
    }

    func testSettingsIndexTabControlsAndLiveSync() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)

        let s = SettingsManager.shared
        let prevEnabled = s.deepWorkspaceSearch
        let prevEngine = s.indexingEngineMode
        let prevSpeed = s.indexingPerformanceMode
        let prevMaxSize = s.indexMaxFileSizeMB
        let prevSnapshot = WorkspaceIndex.shared.snapshot
        defer {
            s.deepWorkspaceSearch = prevEnabled
            s.indexingEngineMode = prevEngine
            s.indexingPerformanceMode = prevSpeed
            s.indexMaxFileSizeMB = prevMaxSize
            WorkspaceIndex.shared.setSnapshotForTesting(prevSnapshot)
        }

        s.deepWorkspaceSearch = true
        let controller = SettingsWindowController()
        var rebuildCalled = 0
        var cancelCalled = 0
        var clearCalled = 0
        controller.activeWorkspaceRootProvider = { "/tmp/SampleWorkspace" }
        controller.onRebuildIndexRequested = { rebuildCalled += 1 }
        controller.onCancelIndexRequested = { cancelCalled += 1 }
        controller.onClearIndexCacheRequested = { clearCalled += 1 }

        controller.showWindow(tabIndex: SettingsWindowController.SettingsTab.index.rawValue)
        let win = try XCTUnwrap(controller.window)
        win.orderOut(nil)
        defer { win.close() }

        let content = try XCTUnwrap(win.contentView)
        XCTAssertEqual(controller.activeTabIndex, SettingsWindowController.SettingsTab.index.rawValue)

        let statusLbl = try XCTUnwrap(findView(id: "settings.index.status", in: content) as? NSTextField)
        let badge = try XCTUnwrap(findView(id: "settings.index.badge", in: content) as? MetadataBadge)
        XCTAssertNotNil(findView(id: "settings.index.progress", in: content))
        XCTAssertNotNil(findView(id: "settings.index.detail", in: content))
        let metricsLbl = try XCTUnwrap(findView(id: "settings.index.metrics", in: content) as? NSTextField)
        XCTAssertNotNil(findView(id: "settings.index.secondaryMetrics", in: content))
        let rebuildBtn = try XCTUnwrap(findView(id: "settings.index.rebuildButton", in: content) as? NSButton)
        let clearBtn = try XCTUnwrap(findView(id: "settings.index.clearCacheButton", in: content) as? NSButton)
        let enabledToggle = try XCTUnwrap(findView(id: "settings.index.enabled", in: content) as? NSButton)
        XCTAssertNotNil(findView(id: "settings.index.engine", in: content))
        XCTAssertNotNil(findView(id: "settings.index.speed", in: content))
        XCTAssertNotNil(findView(id: "settings.index.maxSize", in: content))

        // Idle state triggers Rebuild
        WorkspaceIndex.shared.setSnapshotForTesting(WorkspaceIndexSnapshot(
            phase: .ready,
            workspaceRoot: "/tmp/SampleWorkspace",
            totalFiles: 10,
            processedFiles: 10,
            cachedFiles: 4,
            parsedFiles: 6,
            indexedDocuments: 10,
            indexedPages: 120,
            engine: .inProcess,
            workspaceCacheBytes: 4096,
            totalCacheBytes: 8192,
            lastCompletedAt: Date()
        ))
        controller.syncIndexControls()
        XCTAssertEqual(badge.stringValue, "Ready")
        XCTAssertEqual(rebuildBtn.title, "Rebuild Index")
        XCTAssertTrue(rebuildBtn.isEnabled)
        XCTAssertTrue(clearBtn.isEnabled)
        XCTAssertTrue(metricsLbl.stringValue.contains("10 docs · 120 pages"))
        rebuildBtn.performClick(nil)
        XCTAssertEqual(rebuildCalled, 1)

        clearBtn.performClick(nil)
        XCTAssertEqual(clearCalled, 1)

        // Busy state switches Rebuild button to Stop and disables Clear Cache
        WorkspaceIndex.shared.setSnapshotForTesting(WorkspaceIndexSnapshot(
            phase: .indexing,
            workspaceRoot: "/tmp/SampleWorkspace",
            totalFiles: 20,
            processedFiles: 10,
            indexedDocuments: 5,
            indexedPages: 50,
            currentFileName: "Chapter4.pdf",
            engine: .helper
        ))
        controller.syncIndexControls()
        XCTAssertEqual(badge.stringValue, "Helper")
        XCTAssertTrue(statusLbl.stringValue.contains("10 of 20 PDFs"))
        XCTAssertEqual(rebuildBtn.title, "Stop")
        XCTAssertTrue(rebuildBtn.isEnabled)
        XCTAssertFalse(clearBtn.isEnabled)
        rebuildBtn.performClick(nil)
        XCTAssertEqual(cancelCalled, 1)

        // Toggle indexing off updates SettingsManager and disables Rebuild
        WorkspaceIndex.shared.setSnapshotForTesting(.idle)
        enabledToggle.performClick(nil)
        XCTAssertFalse(s.deepWorkspaceSearch)
        XCTAssertEqual(badge.stringValue, "Disabled")
        XCTAssertFalse(rebuildBtn.isEnabled)
    }

    private func createTextPDF(at url: URL, pages: [String]) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "WorkspaceIndexSettingsTests", code: 1)
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.black
        ]
        for text in pages {
            ctx.beginPDFPage(nil)
            let nsGfx = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsGfx
            (text as NSString).draw(
                in: CGRect(x: 40, y: 40, width: 520, height: 700),
                withAttributes: attrs
            )
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private func findView(id: String, in view: NSView) -> NSView? {
        if view.accessibilityIdentifier() == id { return view }
        for child in view.subviews {
            if let found = findView(id: id, in: child) { return found }
        }
        return nil
    }
}
