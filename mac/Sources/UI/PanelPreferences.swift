import CoreGraphics
import Foundation

/// What the app itself remembers of its windows, beside what macOS keeps of each (`BookWindowLayout`): how a new window opens, and choices that are the same in every window or go with a
/// book (`BookFlag`). The app makes one of the user's defaults, for all its windows. One without defaults remembers for as long as it is there, and neither reads nor changes what the user chose.
@MainActor
public final class PanelPreferences {
    private let store: UserDefaults?
    private var own: [String: Any] = [:]

    public init(_ store: UserDefaults? = nil) { self.store = store }

    public func object(_ key: String) -> Any? { if let store { store.object(forKey: key) } else { own[key] } }
    /// nil: it is as if it had never been chosen.
    public func set(_ value: Any?, _ key: String) { if let store { store.set(value, forKey: key) } else { own[key] = value } }
    /// Only of one without defaults: it begins anew.
    public func forget() { own = [:] }

    /// The name by which AppKit keeps where a window was left; nil where that is not to be kept.
    public func frameName(_ name: String) -> String? { store == nil ? nil : name }

    /// How the next new window opens: as the one that the user arranged last. A window that is open, or that macOS opens again, has a layout of its own.
    public var layout: BookWindowLayout {
        get {
            func mode(_ panel: String) -> PanelMode { (object("panels.\(panel).mode") as? String).flatMap(PanelMode.init(rawValue:)) ?? .expanded }
            func size(_ panel: String) -> Double? { (object("panels.\(panel).size") as? Double).flatMap { $0.isFinite ? $0 : nil } }
            return BookWindowLayout(modes: PanelModes(sidebar: mode("sidebar"), assets: mode("assets"), inspector: mode("inspector")),
                                    sidebarWidth: size("sidebar"), inspectorWidth: size("inspector"), assetsHeight: size("assets"),
                                    canvas: CanvasLayout(isGrid: flag("canvas.grid"), columns: (1...4).first { flag("canvas.columns.\($0)") } ?? 2))
        }
        set {
            for (panel, mode) in [("sidebar", newValue.modes.sidebar), ("assets", newValue.modes.assets), ("inspector", newValue.modes.inspector)] { set(mode.rawValue, "panels.\(panel).mode") }
            // One without a size has the usual one, and not that of the window before.
            for (panel, size) in [("sidebar", newValue.sidebarWidth), ("inspector", newValue.inspectorWidth), ("assets", newValue.assetsHeight)] { set(size, "panels.\(panel).size") }
            set(newValue.canvas.isGrid, "canvas.grid")
            for count in 1...4 { set(count == newValue.canvas.columns, "canvas.columns.\(count)") }
        }
    }

    /// The size the user gave a book's window last, for the next one. nil before that.
    public var windowSize: CGSize? {
        get {
            guard let width = object("window.width") as? Double, let height = object("window.height") as? Double, width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
            return CGSize(width: width, height: height)
        }
        set {
            set(newValue.map { Double($0.width) }, "window.width")
            set(newValue.map { Double($0.height) }, "window.height")
        }
    }

    public func flag(_ key: String) -> Bool { if let store { store.bool(forKey: key) } else { own[key] as? Bool ?? false } }
    /// Whether the user, or this app, ever set it.
    public func hasFlag(_ key: String) -> Bool { object(key) != nil }
    public func setFlag(_ key: String, _ value: Bool) { set(value, key) }
}

/// A choice about one book, on this Mac: every window of the book opens with it. It goes by the book's ID, so it stays when the book is renamed or moved. A book without one, as before
/// its first edit by ImageFlow 1.2, has only its folder; what was chosen then is found once more when it has its ID.
@MainActor
public struct BookFlag {
    private let preferences: PanelPreferences, key: String, byFolder: String

    public init(_ name: String, book id: String?, folder: String, in preferences: PanelPreferences) {
        self.preferences = preferences
        byFolder = name + "." + folder
        key = id.map { name + "." + $0.lowercased() } ?? byFolder
    }

    public var value: Bool { preferences.flag(preferences.hasFlag(key) ? key : byFolder) }
    public func set(_ value: Bool) {
        preferences.setFlag(key, value)
        // Else another book that comes to this place would have it.
        if key != byFolder { preferences.set(nil, byFolder) }
    }
    /// What was chosen for the folder is the book's from now on.
    public func adopt() { if preferences.hasFlag(byFolder) { set(value) } }
}
