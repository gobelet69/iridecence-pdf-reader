import AppKit
import Foundation
#if canImport(Sparkle)
import Sparkle
#endif

public extension Notification.Name {
    static let iridescenceUpdateStateDidChange = Notification.Name("IridescenceUpdateStateDidChange")
}

/// Supported release update channels mapped to Sparkle 2 `<sparkle:channel>` tags.
public enum UpdateChannel: String, Sendable, Equatable, CaseIterable {
    case stable
    case prerelease

    public var displayName: String {
        switch self {
        case .stable:
            return "Stable"
        case .prerelease:
            return "Pre-release"
        }
    }

    /// Sparkle includes the default channel implicitly when returning an empty set.
    public var allowedSparkleChannels: Set<String> {
        switch self {
        case .stable:
            return []
        case .prerelease:
            return ["prerelease"]
        }
    }
}

/// Observable UI-facing state for software updates shown in Settings.
public enum UpdateStatus: Sendable, Equatable {
    case upToDate
    case checking
    case updateAvailable(version: String)
    case downloading
    case failed(message: String)
    case offline
    case unavailable(reason: String)

    public var summaryText: String {
        switch self {
        case .upToDate:
            return "You're up to date."
        case .checking:
            return "Checking for updates…"
        case .updateAvailable(let version):
            if version.isEmpty {
                return "Update available."
            }
            return "Update available (\(version))."
        case .downloading:
            return "Downloading update…"
        case .failed:
            return "Update check failed."
        case .offline:
            return "No internet connection."
        case .unavailable:
            return "Updates unavailable."
        }
    }

    public var isBusy: Bool {
        switch self {
        case .checking, .downloading:
            return true
        case .upToDate, .updateAvailable, .failed, .offline, .unavailable:
            return false
        }
    }

    public var isUnavailable: Bool {
        if case .unavailable = self { return true }
        return false
    }
}

/// Build-time & Info.plist configuration validator ensuring production builds never accept HTTP/test feeds or invalid keys.
public struct UpdateRuntimeConfiguration: Sendable, Equatable {
    public enum BuildMode: Sendable, Equatable {
        case debug
        case updateTesting
        case release
    }

    public let feedURL: URL?
    public let publicEdKey: String?
    public let shortVersion: String
    public let buildVersion: String
    public let bundleIdentifier: String
    public let isEnabled: Bool
    public let unavailableReason: String?

    public static var currentBuildMode: BuildMode {
        #if UPDATE_TESTING
        return .updateTesting
        #elseif DEBUG
        return .debug
        #else
        return .release
        #endif
    }

    public init(
        bundle: Bundle = .main,
        buildMode: BuildMode = UpdateRuntimeConfiguration.currentBuildMode
    ) {
        let info = bundle.infoDictionary ?? [:]
        self.init(infoDictionary: info, buildMode: buildMode)
    }

    public init(infoDictionary: [String: Any], buildMode: BuildMode) {
        let shortVer = (infoDictionary["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "2.5.0"
        let buildVer = (infoDictionary["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "250"
        let bundleID = (infoDictionary["CFBundleIdentifier"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "com.iridecence.pdfreader"
        let rawFeed = (infoDictionary["SUFeedURL"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawKey = (infoDictionary["SUPublicEDKey"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        self.shortVersion = shortVer.isEmpty ? "2.5.0" : shortVer
        self.buildVersion = buildVer.isEmpty ? "250" : buildVer
        self.bundleIdentifier = bundleID.isEmpty ? "com.iridecence.pdfreader" : bundleID
        self.publicEdKey = (rawKey?.isEmpty == false) ? rawKey : nil

        let parsedURL = rawFeed.flatMap { URL(string: $0) }
        self.feedURL = parsedURL

        switch buildMode {
        case .debug:
            self.isEnabled = false
            self.unavailableReason = "Disabled in Debug builds."
        case .updateTesting:
            guard let url = parsedURL, Self.isAllowedTestingFeedURL(url) else {
                self.isEnabled = false
                self.unavailableReason = "Missing or non-loopback update feed URL."
                return
            }
            guard let key = self.publicEdKey, Self.isValidEd25519PublicKey(key) else {
                self.isEnabled = false
                self.unavailableReason = "Missing or invalid Ed25519 public key."
                return
            }
            self.isEnabled = true
            self.unavailableReason = nil
        case .release:
            guard let url = parsedURL, Self.isAllowedProductionFeedURL(url) else {
                self.isEnabled = false
                self.unavailableReason = "Production feed URL is not configured."
                return
            }
            guard let key = self.publicEdKey, Self.isValidEd25519PublicKey(key) else {
                self.isEnabled = false
                self.unavailableReason = "Release signing key is not configured."
                return
            }
            self.isEnabled = true
            self.unavailableReason = nil
        }
    }

    public static func isValidEd25519PublicKey(_ base64String: String) -> Bool {
        let trimmed = base64String.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = Data(base64Encoded: trimmed) else {
            return false
        }
        return data.count == 32
    }

    public static func isAllowedProductionFeedURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let rawHost = url.host?.lowercased(), !rawHost.isEmpty else {
            return false
        }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host == "localhost"
            || host == "0.0.0.0"
            || host == "::1"
            || host.hasPrefix("127.")
            || host.hasPrefix("::ffff:127.")
            || host.hasSuffix(".local") {
            return false
        }
        return true
    }

    public static func isAllowedTestingFeedURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "127.0.0.1" || host == "::1"
    }
}

/// Deterministic SemVer-to-build-number mapping ensuring strictly monotonic CFBundleVersion ordering
/// across alpha, beta, rc, and stable releases.
public enum UpdateVersionOrdering {
    public enum Stage: Int, Sendable, Comparable {
        case alpha = 0
        case beta = 1
        case rc = 2
        case stable = 3

        public static func < (lhs: Stage, rhs: Stage) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    public struct ParsedVersion: Sendable, Equatable, Comparable {
        public let major: Int
        public let minor: Int
        public let patch: Int
        public let stage: Stage
        public let prereleaseNumber: Int

        public static func < (lhs: ParsedVersion, rhs: ParsedVersion) -> Bool {
            if lhs.major != rhs.major { return lhs.major < rhs.major }
            if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
            if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
            if lhs.stage != rhs.stage { return lhs.stage < rhs.stage }
            return lhs.prereleaseNumber < rhs.prereleaseNumber
        }
    }

    public static func parse(_ version: String) -> ParsedVersion? {
        var raw = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("v") || raw.hasPrefix("V") {
            raw.removeFirst()
        }
        let mainAndPre = raw.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreParts = mainAndPre[0].split(separator: ".", omittingEmptySubsequences: false)
        guard coreParts.count == 3,
              let major = Int(coreParts[0]), major >= 0,
              let minor = Int(coreParts[1]), minor >= 0,
              let patch = Int(coreParts[2]), patch >= 0 else {
            return nil
        }

        if mainAndPre.count == 1 {
            return ParsedVersion(major: major, minor: minor, patch: patch, stage: .stable, prereleaseNumber: 0)
        }

        let preParts = mainAndPre[1].split(separator: ".", omittingEmptySubsequences: false)
        guard preParts.count == 2, let num = Int(preParts[1]) else { return nil }
        switch preParts[0] {
        case "alpha":
            guard (1...19).contains(num) else { return nil }
            return ParsedVersion(major: major, minor: minor, patch: patch, stage: .alpha, prereleaseNumber: num)
        case "beta":
            guard (1...29).contains(num) else { return nil }
            return ParsedVersion(major: major, minor: minor, patch: patch, stage: .beta, prereleaseNumber: num)
        case "rc":
            guard (1...48).contains(num) else { return nil }
            return ParsedVersion(major: major, minor: minor, patch: patch, stage: .rc, prereleaseNumber: num)
        default:
            return nil
        }
    }

    public static func buildNumber(forSemVer version: String) -> Int? {
        guard let parsed = parse(version) else { return nil }
        let offset: Int
        switch parsed.stage {
        case .alpha: offset = parsed.prereleaseNumber
        case .beta: offset = 20 + parsed.prereleaseNumber
        case .rc: offset = 50 + parsed.prereleaseNumber
        case .stable: offset = 99
        }
        return parsed.major * 1_000_000 + parsed.minor * 10_000 + parsed.patch * 100 + offset
    }

    public static func isNewerCandidate(build candidateBuild: Int, thanCurrentBuild currentBuild: Int) -> Bool {
        candidateBuild > currentBuild
    }
}

/// Single-instance native software updater backed by Sparkle 2 (`SPUStandardUpdaterController`).
@MainActor
public final class SoftwareUpdateManager: NSObject {
    public static let shared = SoftwareUpdateManager()

    public private(set) var configuration: UpdateRuntimeConfiguration
    public private(set) var status: UpdateStatus
    public private(set) var isStarted: Bool = false
    public var onStateChanged: (() -> Void)?

    #if canImport(Sparkle)
    private var updaterController: SPUStandardUpdaterController?
    private var canCheckObservation: NSKeyValueObservation?
    private var sessionProgressObservation: NSKeyValueObservation?
    private var autoCheckObservation: NSKeyValueObservation?
    #endif

    private override init() {
        let config = UpdateRuntimeConfiguration()
        self.configuration = config
        if let reason = config.unavailableReason {
            self.status = .unavailable(reason: reason)
        } else {
            self.status = .upToDate
        }
        super.init()
    }

    public var appVersionString: String {
        configuration.shortVersion
    }

    public var appBuildString: String {
        configuration.buildVersion
    }

    public var channel: UpdateChannel {
        get {
            SettingsManager.shared.receivePrereleaseUpdates ? .prerelease : .stable
        }
        set {
            let wantsPrerelease = (newValue == .prerelease)
            guard SettingsManager.shared.receivePrereleaseUpdates != wantsPrerelease else { return }
            SettingsManager.shared.receivePrereleaseUpdates = wantsPrerelease
            AppLogger.shared.log(.updates, "Update channel changed to \(newValue.displayName)")
            #if canImport(Sparkle)
            updaterController?.updater.resetUpdateCycle()
            #endif
            notifyStateChanged()
        }
    }

    public var automaticallyChecksForUpdates: Bool {
        get {
            #if canImport(Sparkle)
            if let updater = updaterController?.updater {
                return updater.automaticallyChecksForUpdates
            }
            #endif
            return SettingsManager.shared.bool(forKey: SettingsKeys.automaticallyCheckForUpdates, default: true)
        }
        set {
            #if canImport(Sparkle)
            if let updater = updaterController?.updater {
                guard updater.automaticallyChecksForUpdates != newValue else { return }
                updater.automaticallyChecksForUpdates = newValue
                AppLogger.shared.log(.updates, "Automatic update checks set to \(newValue)")
                notifyStateChanged()
                return
            }
            #endif
            guard SettingsManager.shared.bool(forKey: SettingsKeys.automaticallyCheckForUpdates, default: true) != newValue else {
                return
            }
            SettingsManager.shared.set(newValue, forKey: SettingsKeys.automaticallyCheckForUpdates)
            notifyStateChanged()
        }
    }

    public var lastUpdateCheckDate: Date? {
        #if canImport(Sparkle)
        return updaterController?.updater.lastUpdateCheckDate
        #else
        return nil
        #endif
    }

    public var canCheckForUpdates: Bool {
        #if canImport(Sparkle)
        guard isStarted, configuration.isEnabled, !status.isUnavailable, let updater = updaterController?.updater else {
            return false
        }
        return updater.canCheckForUpdates && !status.isBusy
        #else
        return false
        #endif
    }

    public var isUpdateOperationInProgress: Bool {
        #if canImport(Sparkle)
        if let updater = updaterController?.updater, updater.sessionInProgress {
            return true
        }
        #endif
        return status.isBusy
    }

    public func startIfConfigured() {
        guard !isStarted else { return }

        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil
            || env["IRIDESCENCE_SWIFT_VISUAL_QA"] != nil
            || env["IRIDESCENCE_QA_FIX_SUITE"] != nil
            || env["IRIDESCENCE_VISUAL_QA"] != nil
            || env["IRIDESCENCE_VISUAL_QA_ANNOTATIONS"] != nil
            || env["IRIDESCENCE_VISUAL_QA_TABS"] != nil
            || env["IRIDESCENCE_VISUAL_QA_OCR"] != nil {
            return
        }

        configuration = UpdateRuntimeConfiguration()
        guard configuration.isEnabled else {
            let reason = configuration.unavailableReason ?? "Updates unavailable."
            status = .unavailable(reason: reason)
            AppLogger.shared.log(.updates, "Software updates inactive: \(reason)")
            notifyStateChanged()
            return
        }

        #if canImport(Sparkle)
        let controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: self,
            userDriverDelegate: self
        )
        self.updaterController = controller
        self.isStarted = true

        let updater = controller.updater
        canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.notifyStateChanged()
            }
        }
        sessionProgressObservation = updater.observe(\.sessionInProgress, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.notifyStateChanged()
            }
        }
        autoCheckObservation = updater.observe(\.automaticallyChecksForUpdates, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.notifyStateChanged()
            }
        }

        // Start Sparkle asynchronously after launch so initial window presentation and PDF rendering are never delayed.
        DispatchQueue.main.async { [weak self] in
            guard let self, let updater = self.updaterController?.updater else { return }
            do {
                try updater.start()
                AppLogger.shared.log(.updates, "Sparkle updater started (channel=\(self.channel.displayName))")
                #if UPDATE_TESTING
                let pid = ProcessInfo.processInfo.processIdentifier
                UserDefaults.standard.set(
                    "\(self.configuration.shortVersion)|\(self.configuration.buildVersion)|\(pid)",
                    forKey: "UpdateTestingLastStartedVersion"
                )
                self.recordTestEvent("updater_started", details: ["pid": String(pid)])
                self.scheduleUpdateTestingActionsIfNeeded()
                #endif
            } catch {
                let nsError = error as NSError
                self.isStarted = false
                self.canCheckObservation = nil
                self.sessionProgressObservation = nil
                self.autoCheckObservation = nil
                self.updaterController = nil
                self.status = .unavailable(reason: nsError.localizedDescription)
                AppLogger.shared.log(.error, "Failed to start Sparkle updater: \(nsError.localizedDescription)")
            }
            self.notifyStateChanged()
        }
        #else
        status = .unavailable(reason: "Sparkle framework not linked.")
        notifyStateChanged()
        #endif
    }

    @objc public func checkForUpdates(_ sender: Any?) {
        guard canCheckForUpdates else { return }
        #if canImport(Sparkle)
        guard let controller = updaterController else { return }
        status = .checking
        notifyStateChanged()
        AppLogger.shared.log(.updates, "Initiating manual update check (channel=\(channel.displayName))")
        controller.checkForUpdates(sender)
        #endif
    }

    public func resetPreferencesToDefaults() {
        let wasPrerelease = channel == .prerelease
        SettingsManager.shared.receivePrereleaseUpdates = false
        #if canImport(Sparkle)
        if let updater = updaterController?.updater {
            updater.automaticallyChecksForUpdates = true
            if wasPrerelease {
                updater.resetUpdateCycle()
            }
        } else {
            SettingsManager.shared.set(true, forKey: SettingsKeys.automaticallyCheckForUpdates)
        }
        #else
        _ = wasPrerelease
        SettingsManager.shared.set(true, forKey: SettingsKeys.automaticallyCheckForUpdates)
        #endif
        notifyStateChanged()
    }

    nonisolated public static func classifyUpdateError(_ error: NSError) -> UpdateStatus? {
        #if canImport(Sparkle)
        if error.domain == SUSparkleErrorDomain {
            if error.code == Int(SUError.noUpdateError.rawValue)
                || error.code == Int(SUError.installationCanceledError.rawValue) {
                return nil
            }
        }
        #endif

        if error.domain == NSURLErrorDomain {
            let offlineCodes: Set<Int> = [
                NSURLErrorNotConnectedToInternet,
                NSURLErrorNetworkConnectionLost,
                NSURLErrorCannotFindHost,
                NSURLErrorDNSLookupFailed,
                NSURLErrorCannotConnectToHost,
                NSURLErrorTimedOut,
                NSURLErrorInternationalRoamingOff,
                NSURLErrorDataNotAllowed
            ]
            if offlineCodes.contains(error.code) {
                return .offline
            }
        }

        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
           let classified = classifyUpdateError(underlying) {
            return classified
        }

        return .failed(message: error.localizedDescription)
    }

    private func notifyStateChanged() {
        onStateChanged?()
        NotificationCenter.default.post(name: .iridescenceUpdateStateDidChange, object: self)
    }

    #if UPDATE_TESTING
    private var hasScheduledTestTrigger = false

    private func recordTestEvent(_ event: String, details: [String: String] = [:]) {
        guard let logPath = ProcessInfo.processInfo.environment["IRIDESCENCE_UPDATE_TEST_LOG"],
              !logPath.isEmpty else {
            return
        }
        var payload: [String: String] = [
            "event": event,
            "timestamp": ISO8601DateFormatter().string(from: Date()),
            "shortVersion": configuration.shortVersion,
            "buildVersion": configuration.buildVersion,
            "bundleIdentifier": configuration.bundleIdentifier,
            "channel": channel.rawValue
        ]
        for (k, v) in details {
            payload[k] = v
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              var line = String(data: data, encoding: .utf8) else {
            return
        }
        line.append("\n")
        let url = URL(fileURLWithPath: logPath)
        if FileManager.default.fileExists(atPath: logPath),
           let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url, options: .atomic)
        }
    }

    private func scheduleUpdateTestingActionsIfNeeded() {
        guard !hasScheduledTestTrigger else { return }
        hasScheduledTestTrigger = true
        let env = ProcessInfo.processInfo.environment
        if env["IRIDESCENCE_UPDATE_TEST_TRIGGER_CHECK"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.checkForUpdates(nil)
            }
        }
    }

    private func handleUpdateTestingAlertShown(stage: String = "prompt", attempt: Int = 0) {
        let env = ProcessInfo.processInfo.environment
        let autoInstall = env["IRIDESCENCE_UPDATE_TEST_AUTO_INSTALL"] == "1"
        let exitAfterCycle = env["IRIDESCENCE_UPDATE_TEST_EXIT_AFTER_CYCLE"] == "1"
        let testAction = env["IRIDESCENCE_UPDATE_TEST_ACTION"] ?? ""
        let shotDir = env["IRIDESCENCE_UPDATE_TEST_SHOT_DIR"] ?? ""
        guard autoInstall || exitAfterCycle || !testAction.isEmpty || !shotDir.isEmpty else { return }

        let timer = Timer(timeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let candidateWindows = ([NSApp.modalWindow].compactMap { $0 }) + NSApp.windows.filter { $0.isVisible }
                if !shotDir.isEmpty {
                    for (idx, win) in candidateWindows.enumerated() where !(win is MainWindow) {
                        let out = "\(shotDir)/sparkle-\(stage)-\(idx).png"
                        _ = VisualQAHarness.captureWindowToPNG(win, outPath: out)
                    }
                }
                var clicked = false
                if testAction == "skip" {
                    for win in candidateWindows {
                        if let btn = self.findButton(titles: ["Skip This Version"], in: win.contentView) {
                            self.recordTestEvent("test_action_clicked", details: ["button": btn.title])
                            btn.performClick(nil)
                            clicked = true
                            break
                        }
                    }
                } else if testAction == "postpone" {
                    for win in candidateWindows {
                        if let btn = self.findButton(titles: ["Remind Me Later"], in: win.contentView) {
                            self.recordTestEvent("test_action_clicked", details: ["button": btn.title])
                            btn.performClick(nil)
                            clicked = true
                            break
                        }
                    }
                } else if autoInstall {
                    for win in candidateWindows {
                        if let btn = self.findButton(
                            titles: ["Install Update", "Install and Relaunch", "Download and Install"],
                            in: win.contentView
                        ) {
                            self.recordTestEvent("auto_install_clicked", details: ["button": btn.title])
                            btn.performClick(nil)
                            clicked = true
                            break
                        }
                    }
                }
                if !clicked && exitAfterCycle {
                    for win in candidateWindows {
                        if let btn = self.findButton(titles: ["OK", "Close", "Cancel", "Cancel Update"], in: win.contentView) {
                            self.recordTestEvent("modal_dismissed", details: ["button": btn.title])
                            btn.performClick(nil)
                            clicked = true
                            break
                        }
                    }
                }
                if !clicked, attempt < 6 {
                    self.handleUpdateTestingAlertShown(stage: stage, attempt: attempt + 1)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func findButton(titles: Set<String>, in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let btn = view as? NSButton, btn.isEnabled, titles.contains(btn.title) {
            return btn
        }
        for child in view.subviews {
            if let found = findButton(titles: titles, in: child) {
                return found
            }
        }
        return nil
    }
    #endif
}

#if canImport(Sparkle)
extension SoftwareUpdateManager: SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    nonisolated private func onMainSync(_ work: @MainActor @escaping () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated(work)
            }
        }
    }

    nonisolated public func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        let prerelease = SettingsManager.shared.receivePrereleaseUpdates
        return prerelease ? ["prerelease"] : []
    }

    nonisolated public func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let displayVersion = item.displayVersionString
        let buildVersion = item.versionString
        let itemChannel = item.channel ?? "stable"
        onMainSync { [weak self] in
            guard let self else { return }
            self.status = .updateAvailable(version: displayVersion)
            AppLogger.shared.log(.updates, "Found update \(displayVersion) (build \(buildVersion), channel=\(itemChannel))")
            #if UPDATE_TESTING
            self.recordTestEvent("did_find_valid_update", details: [
                "updateShortVersion": displayVersion,
                "updateBuildVersion": buildVersion,
                "updateChannel": itemChannel
            ])
            self.handleUpdateTestingAlertShown(stage: "available")
            #endif
            self.notifyStateChanged()
        }
    }

    nonisolated public func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        let nsError = error as NSError
        let reasonRaw = (nsError.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.intValue
        onMainSync { [weak self] in
            guard let self else { return }
            self.status = .upToDate
            AppLogger.shared.log(.updates, "No newer update available (reason=\(reasonRaw ?? -1))")
            #if UPDATE_TESTING
            self.recordTestEvent("did_not_find_update", details: ["reason": String(reasonRaw ?? -1)])
            #endif
            self.notifyStateChanged()
        }
    }

    nonisolated public func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        let displayVersion = item.displayVersionString
        onMainSync { [weak self] in
            guard let self else { return }
            self.status = .downloading
            AppLogger.shared.log(.updates, "Downloading update \(displayVersion)")
            #if UPDATE_TESTING
            self.recordTestEvent("will_download_update", details: ["updateShortVersion": displayVersion])
            #endif
            self.notifyStateChanged()
        }
    }

    nonisolated public func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        let displayVersion = item.displayVersionString
        onMainSync { [weak self] in
            guard let self else { return }
            AppLogger.shared.log(.updates, "Downloaded update \(displayVersion)")
            #if UPDATE_TESTING
            self.recordTestEvent("did_download_update", details: ["updateShortVersion": displayVersion])
            #endif
            self.notifyStateChanged()
        }
    }

    nonisolated public func updater(_ updater: SPUUpdater, didExtractUpdate item: SUAppcastItem) {
        let displayVersion = item.displayVersionString
        onMainSync { [weak self] in
            guard let self else { return }
            AppLogger.shared.log(.updates, "Extracted update \(displayVersion)")
            #if UPDATE_TESTING
            self.recordTestEvent("did_extract_update", details: ["updateShortVersion": displayVersion])
            self.handleUpdateTestingAlertShown(stage: "ready")
            #endif
        }
    }

    nonisolated public func updater(_ updater: SPUUpdater, failedToDownloadUpdate item: SUAppcastItem, error: any Error) {
        let nsError = error as NSError
        let domain = nsError.domain
        let code = nsError.code
        let desc = nsError.localizedDescription
        let classified = SoftwareUpdateManager.classifyUpdateError(nsError)
        onMainSync { [weak self] in
            guard let self else { return }
            self.status = classified ?? .failed(message: desc)
            AppLogger.shared.log(.error, "Failed to download update (\(domain):\(code)): \(desc)")
            #if UPDATE_TESTING
            self.recordTestEvent("failed_to_download_update", details: [
                "errorDomain": domain,
                "errorCode": String(code),
                "errorDescription": desc
            ])
            #endif
            self.notifyStateChanged()
        }
    }

    nonisolated public func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        onMainSync { [weak self] in
            guard let self else { return }
            AppLogger.shared.log(.updates, "Relaunching application to apply update")
            #if UPDATE_TESTING
            self.recordTestEvent("will_relaunch_application")
            #endif
        }
    }

    nonisolated public func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let nsError = error as NSError
        let domain = nsError.domain
        let code = nsError.code
        let desc = nsError.localizedDescription
        let classified = SoftwareUpdateManager.classifyUpdateError(nsError)
        onMainSync { [weak self] in
            guard let self else { return }
            if let classified {
                self.status = classified
                AppLogger.shared.log(.error, "Update aborted (\(domain):\(code)): \(desc)")
            } else {
                self.status = .upToDate
            }
            #if UPDATE_TESTING
            self.recordTestEvent("did_abort_with_error", details: [
                "errorDomain": domain,
                "errorCode": String(code),
                "errorDescription": desc
            ])
            #endif
            self.notifyStateChanged()
        }
    }

    nonisolated public func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: (any Error)?
    ) {
        let nsError = error as NSError?
        let classified = nsError.flatMap { SoftwareUpdateManager.classifyUpdateError($0) }
        #if UPDATE_TESTING
        let domain = nsError?.domain ?? ""
        let code = nsError?.code ?? 0
        let desc = nsError?.localizedDescription ?? ""
        #endif
        onMainSync { [weak self] in
            guard let self else { return }
            if let classified {
                self.status = classified
            } else if case .checking = self.status {
                self.status = .upToDate
            } else if case .downloading = self.status {
                self.status = .upToDate
            }
            #if UPDATE_TESTING
            self.recordTestEvent("did_finish_update_cycle", details: [
                "errorDomain": domain,
                "errorCode": String(code),
                "errorDescription": desc
            ])
            if ProcessInfo.processInfo.environment["IRIDESCENCE_UPDATE_TEST_EXIT_AFTER_CYCLE"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    NSApp.terminate(nil)
                }
            }
            #endif
            self.notifyStateChanged()
        }
    }

    nonisolated public func standardUserDriverWillShowModalAlert() {
        #if UPDATE_TESTING
        onMainSync { [weak self] in
            self?.handleUpdateTestingAlertShown(stage: "modal")
        }
        #endif
    }
}
#endif
