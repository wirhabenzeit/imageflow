import CoreGraphics
import Foundation

/// The panels' modes and sizes across launches. UI checks (`IMAGEFLOW_TEST_CONTROL=1`) neither read nor write
/// them, so every check starts from the defaults and never leaves the user's own layout changed.
@MainActor
public enum PanelPreferences {
    private static let store: UserDefaults? =
        ProcessInfo.processInfo.environment["IMAGEFLOW_TEST_CONTROL"] == "1" ? nil : .standard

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

    public static func flag(_ key: String) -> Bool { store?.bool(forKey: key) ?? false }
    public static func setFlag(_ key: String, _ value: Bool) { store?.set(value, forKey: key) }
}
