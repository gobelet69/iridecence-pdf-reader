import AppKit
#if canImport(IridescenceCore)
import IridescenceCore
#endif

@MainActor
private func launchApplication() {
    let app = NSApplication.shared
    app.setActivationPolicy(VisualQAHarness.isProbe ? .prohibited : .regular)
    let delegate = AppDelegate()
    app.delegate = delegate
    if !VisualQAHarness.isProbe { app.activate(ignoringOtherApps: true) }
    app.run()
}

launchApplication()
