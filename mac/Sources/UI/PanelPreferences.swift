import CoreGraphics
import Foundation
import ImageFlowBookCore

/// The panels' modes and sizes across launches. UI checks (`IMAGEFLOW_TEST_CONTROL=1`) neither read nor write
/// them, so every check starts from the defaults and never leaves the user's own layout changed.
@MainActor
public enum PanelPreferences {
    private static let store: UserDefaults? =
        CheckMode.isOn ? nil : .standard

    /// What the Electron app had. nil in a check.
    public static let electron = store.map { ElectronViews($0) }

    public static func mode(_ panel: String) -> PanelMode? {
        store?.string(forKey: "panels.\(panel).mode").flatMap(PanelMode.init(rawValue:))
    }

    public static func size(_ panel: String) -> CGFloat? {
        guard let value = store?.object(forKey: "panels.\(panel).size") as? Double, value.isFinite else { return nil }
        return CGFloat(value)
    }

    /// `persists`: false for a window in Focus Mode, which hides its panels: those modes are not the layout the next window should open in.
    /// Each window says so for itself.
    public static func save(_ panel: String, mode: PanelMode, size: CGFloat? = nil, persists: Bool) {
        guard persists else { return }
        store?.set(mode.rawValue, forKey: "panels.\(panel).mode")
        if let size { store?.set(Double(size), forKey: "panels.\(panel).size") }
    }

    /// The size the user gave a book's window last, for the next one. nil before that, and in a check.
    public static var windowSize: CGSize? {
        get {
            guard let width = store?.object(forKey: "window.width") as? Double, let height = store?.object(forKey: "window.height") as? Double,
                  width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
            return CGSize(width: width, height: height)
        }
        set {
            store?.set(newValue.map { Double($0.width) }, forKey: "window.width")
            store?.set(newValue.map { Double($0.height) }, forKey: "window.height")
        }
    }

    /// Checks write nothing to the user's settings. Flags still last while the app runs, so that a book they open again finds its own.
    nonisolated(unsafe) private static var checked: [String: Bool] = [:]

    public static func flag(_ key: String) -> Bool { store?.bool(forKey: key) ?? checked[key] ?? false }
    /// Whether the user, or this app, ever set it.
    public static func hasFlag(_ key: String) -> Bool { store.map { $0.object(forKey: key) != nil } ?? (checked[key] != nil) }
    public static func setFlag(_ key: String, _ value: Bool) {
        if let store { store.set(value, forKey: key) } else { checked[key] = value }
    }
}
