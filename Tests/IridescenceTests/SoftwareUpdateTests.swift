import AppKit
import CryptoKit
import Foundation
#if canImport(Sparkle)
import Sparkle
#endif
import XCTest
@testable import IridescenceCore

@MainActor
final class SoftwareUpdateTests: XCTestCase {

    func testSemVerToBuildNumberMonotonicOrdering() throws {
        let versions = [
            "1.0.0-alpha.1",
            "1.0.0-alpha.2",
            "1.0.0-beta.1",
            "1.0.0-beta.2",
            "1.0.0-rc.1",
            "1.0.0",
            "1.0.1",
            "1.1.0-alpha.1",
            "1.1.0-beta.1",
            "1.1.0-rc.1",
            "1.1.0",
            "2.5.0",
            "2.5.1"
        ]
        let builds = try versions.map { try XCTUnwrap(UpdateVersionOrdering.buildNumber(forSemVer: $0)) }
        for idx in 1..<builds.count {
            XCTAssertGreaterThan(builds[idx], builds[idx - 1], "\(versions[idx]) must exceed \(versions[idx - 1])")
            XCTAssertTrue(UpdateVersionOrdering.isNewerCandidate(build: builds[idx], thanCurrentBuild: builds[idx - 1]))
            XCTAssertFalse(UpdateVersionOrdering.isNewerCandidate(build: builds[idx - 1], thanCurrentBuild: builds[idx]))
            XCTAssertFalse(UpdateVersionOrdering.isNewerCandidate(build: builds[idx], thanCurrentBuild: builds[idx]))
        }

        let build250 = try XCTUnwrap(UpdateVersionOrdering.buildNumber(forSemVer: "2.5.0"))
        XCTAssertEqual(build250, 2_050_099)
        XCTAssertGreaterThan(build250, 250) // Strictly newer than legacy v2.5.0 CFBundleVersion=250

        XCTAssertNil(UpdateVersionOrdering.buildNumber(forSemVer: "not-a-version"))
        XCTAssertNil(UpdateVersionOrdering.buildNumber(forSemVer: "1.0"))
        XCTAssertNil(UpdateVersionOrdering.buildNumber(forSemVer: "1.0.0-alpha.0"))
        XCTAssertNil(UpdateVersionOrdering.buildNumber(forSemVer: "1.0.0-nightly.1"))
    }

    func testRuntimeConfigurationSecurityGuards() {
        let validKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()

        let validProd = UpdateRuntimeConfiguration(
            infoDictionary: [
                "CFBundleShortVersionString": "2.6.0",
                "CFBundleVersion": "2060099",
                "CFBundleIdentifier": "com.iridecence.pdfreader",
                "SUFeedURL": "https://gobelet69.github.io/iridecence-pdf-reader/appcast.xml",
                "SUPublicEDKey": validKey
            ],
            buildMode: .release
        )
        XCTAssertTrue(validProd.isEnabled)
        XCTAssertNil(validProd.unavailableReason)

        // Release must reject HTTP, localhost, loopback, missing key, or invalid key
        for badFeed in [
            "http://gobelet69.github.io/iridecence-pdf-reader/appcast.xml",
            "https://localhost:8080/appcast.xml",
            "https://localhost.:8080/appcast.xml",
            "https://127.0.0.1:8080/appcast.xml",
            "https://127.0.0.2/appcast.xml",
            "https://0.0.0.0/appcast.xml",
            "https://[::ffff:127.0.0.1]/appcast.xml",
            "https://myhost.local/appcast.xml",
            ""
        ] {
            let cfg = UpdateRuntimeConfiguration(
                infoDictionary: ["SUFeedURL": badFeed, "SUPublicEDKey": validKey],
                buildMode: .release
            )
            XCTAssertFalse(cfg.isEnabled, "Release must reject feed: \(badFeed)")
        }

        for badKey in ["", "not-base64!", Data(repeating: 1, count: 16).base64EncodedString()] {
            let cfg = UpdateRuntimeConfiguration(
                infoDictionary: [
                    "SUFeedURL": "https://gobelet69.github.io/iridecence-pdf-reader/appcast.xml",
                    "SUPublicEDKey": badKey
                ],
                buildMode: .release
            )
            XCTAssertFalse(cfg.isEnabled, "Release must reject invalid Ed25519 key")
        }

        // UpdateTesting allows 127.0.0.1 HTTP only with a valid key
        let validTest = UpdateRuntimeConfiguration(
            infoDictionary: [
                "CFBundleIdentifier": "com.iridecence.pdfreader.updatetesting",
                "SUFeedURL": "http://127.0.0.1:8080/appcast.xml",
                "SUPublicEDKey": validKey
            ],
            buildMode: .updateTesting
        )
        XCTAssertTrue(validTest.isEnabled)

        let badRemoteTest = UpdateRuntimeConfiguration(
            infoDictionary: [
                "SUFeedURL": "https://example.com/appcast.xml",
                "SUPublicEDKey": validKey
            ],
            buildMode: .updateTesting
        )
        XCTAssertFalse(badRemoteTest.isEnabled)

        // Debug builds always keep updates inactive
        let debugCfg = UpdateRuntimeConfiguration(
            infoDictionary: [
                "SUFeedURL": "https://gobelet69.github.io/iridecence-pdf-reader/appcast.xml",
                "SUPublicEDKey": validKey
            ],
            buildMode: .debug
        )
        XCTAssertFalse(debugCfg.isEnabled)
    }

    func testUpdateChannelAndPreferencePersistence() {
        XCTAssertEqual(UpdateChannel.stable.allowedSparkleChannels, [])
        XCTAssertEqual(UpdateChannel.prerelease.allowedSparkleChannels, ["prerelease"])

        let suite = "com.iridecence.tests.updates.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = SettingsManager(defaults: defaults)
        XCTAssertFalse(settings.receivePrereleaseUpdates)
        settings.receivePrereleaseUpdates = true
        XCTAssertTrue(settings.receivePrereleaseUpdates)
        settings.restoreAllDefaults()
        XCTAssertFalse(settings.receivePrereleaseUpdates)

        let previousAuto = UserDefaults.standard.object(forKey: SettingsKeys.automaticallyCheckForUpdates)
        let previousBeta = UserDefaults.standard.object(forKey: SettingsKeys.receivePrereleaseUpdates)
        defer {
            UserDefaults.standard.set(previousAuto, forKey: SettingsKeys.automaticallyCheckForUpdates)
            UserDefaults.standard.set(previousBeta, forKey: SettingsKeys.receivePrereleaseUpdates)
        }
        UserDefaults.standard.set(false, forKey: SettingsKeys.automaticallyCheckForUpdates)
        SettingsManager.shared.receivePrereleaseUpdates = true
        SoftwareUpdateManager.shared.resetPreferencesToDefaults()
        XCTAssertTrue(SettingsManager.shared.bool(forKey: SettingsKeys.automaticallyCheckForUpdates, default: false))
        XCTAssertFalse(SettingsManager.shared.receivePrereleaseUpdates)
    }

    func testUpdateErrorClassification() {
        let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        XCTAssertEqual(SoftwareUpdateManager.classifyUpdateError(offline), .offline)

        let wrappedOffline = NSError(
            domain: "SUSparkleErrorDomain",
            code: 1002,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)]
        )
        XCTAssertEqual(SoftwareUpdateManager.classifyUpdateError(wrappedOffline), .offline)

        let generic = NSError(domain: "TestDomain", code: 42, userInfo: [NSLocalizedDescriptionKey: "Bad signature"])
        XCTAssertEqual(SoftwareUpdateManager.classifyUpdateError(generic), .failed(message: "Bad signature"))

        #if canImport(Sparkle)
        let noUpdate = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue))
        XCTAssertNil(SoftwareUpdateManager.classifyUpdateError(noUpdate))
        let cancelled = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.installationCanceledError.rawValue))
        XCTAssertNil(SoftwareUpdateManager.classifyUpdateError(cancelled))
        #endif
    }

    func testSettingsUpdatesTabAndMenuBarValidation() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)

        let controller = SettingsWindowController()
        let updatesIndex = SettingsWindowController.SettingsTab.updates.rawValue
        controller.showWindow(tabIndex: updatesIndex)
        let win = try XCTUnwrap(controller.window)
        win.orderOut(nil)
        defer { win.close() }

        let content = try XCTUnwrap(win.contentView)
        XCTAssertEqual(controller.activeTabIndex, updatesIndex)
        for idx in 0..<SettingsWindowController.SettingsTab.allCases.count {
            XCTAssertNotNil(findView(id: "settings.tab.\(idx)", in: content), "Missing settings tab \(idx)")
        }

        let versionLabel = try XCTUnwrap(findView(id: "settings.updates.version", in: content) as? NSTextField)
        XCTAssertFalse(versionLabel.stringValue.isEmpty)

        let statusLabel = try XCTUnwrap(findView(id: "settings.updates.status", in: content) as? NSTextField)
        XCTAssertEqual(statusLabel.stringValue, "Updates unavailable.")

        let lastChecked = try XCTUnwrap(findView(id: "settings.updates.lastChecked", in: content) as? NSTextField)
        XCTAssertTrue(lastChecked.stringValue.hasPrefix("Last checked:"))

        let checkBtn = try XCTUnwrap(findView(id: "settings.updates.checkButton", in: content) as? NSButton)
        XCTAssertEqual(checkBtn.title, "Check for Updates…")
        XCTAssertFalse(checkBtn.isEnabled)

        let autoToggle = try XCTUnwrap(findView(id: "settings.updates.autoCheck", in: content) as? NSButton)
        let betaToggle = try XCTUnwrap(findView(id: "settings.updates.prerelease", in: content) as? NSButton)
        XCTAssertFalse(autoToggle.isEnabled)
        XCTAssertFalse(betaToggle.isEnabled)

        // Verify clicking the pre-release toggle updates SettingsManager even when auto-check is unchanged
        let prevBeta = SettingsManager.shared.receivePrereleaseUpdates
        defer { SettingsManager.shared.receivePrereleaseUpdates = prevBeta }
        betaToggle.isEnabled = true
        betaToggle.performClick(nil)
        XCTAssertEqual(SettingsManager.shared.receivePrereleaseUpdates, !prevBeta)
        betaToggle.isEnabled = true
        betaToggle.performClick(nil)
        XCTAssertEqual(SettingsManager.shared.receivePrereleaseUpdates, prevBeta)
        betaToggle.isEnabled = false

        XCTAssertTrue(
            containsLabelText(
                "Get early access to upcoming features and improvements. Pre-release versions may be less stable.",
                in: content
            )
        )

        // Verify AppDelegate menu bar integration and validation
        let app = AppDelegate()
        app.buildMainWindowAndViews()
        defer { app.window.close() }
        // buildMainMenu() runs in applicationDidFinishLaunching; verify checkForUpdates validation directly
        let menuItem = NSMenuItem(title: "Check for Updates…", action: #selector(AppDelegate.checkForUpdates(_:)), keyEquivalent: "")
        menuItem.target = app
        XCTAssertEqual(app.validateMenuItem(menuItem), SoftwareUpdateManager.shared.canCheckForUpdates)

        let otherItem = NSMenuItem(title: "Open PDF…", action: #selector(AppDelegate.openDocument(_:)), keyEquivalent: "o")
        XCTAssertTrue(app.validateMenuItem(otherItem))

        // Idempotent under XCTest
        SoftwareUpdateManager.shared.startIfConfigured()
        SoftwareUpdateManager.shared.startIfConfigured()
        XCTAssertFalse(SoftwareUpdateManager.shared.isStarted)
    }

    func testWorkspaceIndexCachePathFollowsBundleIdentifier() {
        let url = WorkspaceIndex.defaultCacheURL()
        if ProcessInfo.processInfo.environment["IRIDESCENCE_QA_CACHE_DIR"] == nil {
            let expectedBundle = Bundle.main.bundleIdentifier ?? "com.iridecence.pdfreader"
            XCTAssertTrue(url.path.contains(expectedBundle), "Cache path \(url.path) should isolate by \(expectedBundle)")
        }
    }

    private func findView(id: String, in view: NSView) -> NSView? {
        if view.accessibilityIdentifier() == id { return view }
        for child in view.subviews {
            if let found = findView(id: id, in: child) { return found }
        }
        return nil
    }

    private func containsLabelText(_ text: String, in view: NSView) -> Bool {
        if let tf = view as? NSTextField, tf.stringValue == text { return true }
        return view.subviews.contains { containsLabelText(text, in: $0) }
    }
}
