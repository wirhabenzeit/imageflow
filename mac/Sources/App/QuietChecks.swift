import AppKit

/// The checks launch the app many times while somebody works at the Mac. Under the test control the app therefore keeps to the background: no icon in the
/// Dock, never the active app, and its windows lie one level below those of all other apps, where bringing one to the front covers nothing.
/// They are still on the screen, because macOS draws no hidden window. `IMAGEFLOW_VISIBLE=1` shows a check as a person would see the app.
@MainActor
enum QuietChecks {
    static let isOn: Bool = {
        let environment = ProcessInfo.processInfo.environment
        return environment["IMAGEFLOW_TEST_CONTROL"] == "1" && environment["IMAGEFLOW_VISIBLE"] != "1"
    }()
    /// macOS slows the timers of an app that is in the background and whose windows are covered.
    private static var awake: (any NSObjectProtocol)?
    private static var alerts: (any NSObjectProtocol)?

    static func begin(_ application: NSApplication) {
        application.setActivationPolicy(isOn ? .accessory : .regular)
        guard isOn else { return }
        awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "A check drives the app")
        // AppKit puts an alert without a window above all others as it runs it.
        alerts = NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let window = note.object as? NSWindow, window.level == .modalPanel else { return }
                keepBack(window)
            }
        }
    }

    /// For every window that opens by itself; a sheet takes the level of its window.
    static func keepBack(_ window: NSWindow?) {
        if isOn { window?.level = NSWindow.Level(NSWindow.Level.normal.rawValue - 1) }
    }

    static func activate() {
        if !isOn { NSApp.activate(ignoringOtherApps: true) }
    }
}
