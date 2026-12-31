import CoreGraphics
import Foundation
import ImageFlowBookCore

/// What the app itself remembers of its windows, beside what macOS keeps of each (`BookWindowLayout`): how a new window opens, and choices that are the same in every window or go with a
/// book (`BookFlag`). UI checks (`IMAGEFLOW_TEST_CONTROL=1`) neither read nor write them, so every check starts from the defaults and never leaves the user's own layout changed.
@MainActor
public enum PanelPreferences {
    private static let store: UserDefaults? =
        CheckMode.isOn ? nil : .standard

    /// How the next new window opens: as the one that the user arranged last. A window that is open, or that macOS opens again, has a layout of its own.
    public static var layout: BookWindowLayout {
        get { store.map(layout(in:)) ?? BookWindowLayout() }
        set { if let store { save(newValue, in: store) } else { noted = newValue } }
    }
    /// For checks: what would be kept.
    public private(set) static var noted: BookWindowLayout?

    static func layout(in store: UserDefaults) -> BookWindowLayout {
        func mode(_ panel: String) -> PanelMode { store.string(forKey: "panels.\(panel).mode").flatMap(PanelMode.init(rawValue:)) ?? .expanded }
        func width(_ panel: String) -> Double? { (store.object(forKey: "panels.\(panel).size") as? Double).flatMap { $0.isFinite ? $0 : nil } }
        return BookWindowLayout(modes: PanelModes(sidebar: mode("sidebar"), assets: mode("assets"), inspector: mode("inspector")),
                                sidebarWidth: width("sidebar"), inspectorWidth: width("inspector"),
                                canvas: CanvasLayout(isGrid: store.bool(forKey: "canvas.grid"), columns: (1...4).first { store.bool(forKey: "canvas.columns.\($0)") } ?? 2))
    }
    static func save(_ layout: BookWindowLayout, in store: UserDefaults) {
        for (panel, mode) in [("sidebar", layout.modes.sidebar), ("assets", layout.modes.assets), ("inspector", layout.modes.inspector)] { store.set(mode.rawValue, forKey: "panels.\(panel).mode") }
        for (panel, width) in [("sidebar", layout.sidebarWidth), ("inspector", layout.inspectorWidth)] {
            // One without a width has the usual one, and not that of the window before.
            if let width { store.set(width, forKey: "panels.\(panel).size") } else { store.removeObject(forKey: "panels.\(panel).size") }
        }
        store.set(layout.canvas.isGrid, forKey: "canvas.grid")
        for count in 1...4 { store.set(count == layout.canvas.columns, forKey: "canvas.columns.\(count)") }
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
    private static var checked: [String: Bool] = [:]

    public static func flag(_ key: String) -> Bool { store?.bool(forKey: key) ?? checked[key] ?? false }
    /// Whether the user, or this app, ever set it.
    public static func hasFlag(_ key: String) -> Bool { store.map { $0.object(forKey: key) != nil } ?? (checked[key] != nil) }
    public static func setFlag(_ key: String, _ value: Bool) {
        if let store { store.set(value, forKey: key) } else { checked[key] = value }
    }
    fileprivate static func removeFlag(_ key: String) {
        store?.removeObject(forKey: key)
        checked[key] = nil
    }
}

/// A choice about one book, on this Mac: every window of the book opens with it. It goes by the book's ID, so it stays when the book is renamed or moved. A book without one, as before
/// its first edit by ImageFlow 1.2, has only its folder; what was chosen then is found once more when it has its ID.
@MainActor
public struct BookFlag {
    private let key: String, byFolder: String

    public init(_ name: String, book id: String?, folder: String) {
        byFolder = name + "." + folder
        key = id.map { name + "." + $0.lowercased() } ?? byFolder
    }

    public var value: Bool { PanelPreferences.flag(PanelPreferences.hasFlag(key) ? key : byFolder) }
    public func set(_ value: Bool) {
        PanelPreferences.setFlag(key, value)
        // Else another book that comes to this place would have it.
        if key != byFolder { PanelPreferences.removeFlag(byFolder) }
    }
    /// What was chosen for the folder is the book's from now on.
    public func adopt() { if PanelPreferences.hasFlag(byFolder) { set(value) } }
}
