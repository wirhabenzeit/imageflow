import AppKit
import ImageFlowBookCore

/// The checks launch the app many times while somebody works at the Mac. Under the test control the app therefore keeps to the background: no icon in the
/// Dock, never the active app, and every window it opens, also those of AppKit such as sheets, Quick Look and menus, is as good as transparent and lets clicks through.
/// They are still on the screen, one level below those of all other apps, because macOS draws no hidden window. `IMAGEFLOW_VISIBLE=1` shows a check as a person would see the app.
@MainActor
enum QuietChecks {
    static let isOn = CheckMode.isOn && CheckMode.environment["IMAGEFLOW_VISIBLE"] != "1"
    /// macOS slows the timers of an app that is in the background and whose windows are covered.
    private static var awake: (any NSObjectProtocol)?
    private static var alerts: (any NSObjectProtocol)?

    static func begin(_ application: NSApplication) {
        application.setActivationPolicy(isOn ? .accessory : .regular)
        guard isOn else { return }
        hideEveryWindow()
        // A sheet moves in and out while the main thread waits for it, a quarter of a second each time.
        UserDefaults.standard.register(defaults: ["NSWindowResizeTime": 0.001])
        awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "A check drives the app")
        // AppKit puts an alert without a window above all others as it runs it, and window open/close
        // animations (`_NSWindowTransformAnimation`) run on GCD worker threads waiting for display vsync,
        // leaking a thread per closed window while the display sleeps until GCD hits its 70-thread soft limit.
        alerts = NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: nil) { note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                if window.animationBehavior != .none { window.animationBehavior = .none }
                hide(window)
                if window.level == .modalPanel { keepBack(window) }
            }
        }
    }

    /// Not zero: macOS would take the window for hidden, and draw nothing in it.
    private static let faint: CGFloat = 0.001
    private static func hide(_ window: NSWindow) {
        if window.alphaValue > faint { window.alphaValue = faint }
        if !window.ignoresMouseEvents { window.ignoresMouseEvents = true }
    }
    /// Before a window is on the screen for the first time: `didUpdateNotification` comes only after that.
    private static func hideEveryWindow() {
        typealias Order = @convention(c) (NSWindow, Selector, Int, Int) -> Void
        let selector = #selector(NSWindow.order(_:relativeTo:))
        guard let method = class_getInstanceMethod(NSWindow.self, selector) else { return }
        let order = unsafeBitCast(method_getImplementation(method), to: Order.self)
        let quiet: @convention(block) (NSWindow, Int, Int) -> Void = { window, place, other in
            MainActor.assumeIsolated { hide(window) }
            order(window, selector, place, other)
        }
        method_setImplementation(method, imp_implementationWithBlock(quiet))
    }

    /// For every window that opens by itself; a sheet takes the level of its window.
    static func keepBack(_ window: NSWindow?) {
        guard isOn, let window else { return }
        window.level = NSWindow.Level(NSWindow.Level.normal.rawValue - 1)
        window.animationBehavior = .none
        hide(window)
    }

    static func activate() {
        if !isOn { NSApp.activate() }
    }

    /// Plays the system alert sound for a user, staying silent during automated checks.
    static func beep() {
        if !isOn { NSSound.beep() }
    }
}
