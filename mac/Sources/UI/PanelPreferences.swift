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

    /// Set while Focus Mode hides the panels: their hidden modes are not the layout the next launch should open in.
    public static var suspended = false

    public static func save(_ panel: String, mode: PanelMode, size: CGFloat? = nil) {
        guard !suspended else { return }
        store?.set(mode.rawValue, forKey: "panels.\(panel).mode")
        if let size { store?.set(Double(size), forKey: "panels.\(panel).size") }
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
