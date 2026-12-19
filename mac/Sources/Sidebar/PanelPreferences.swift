import AppKit

/// The panels' modes and sizes across launches. UI checks (`IMAGEFLOW_TEST_CONTROL=1`) neither read nor write
/// them, so every check starts from the defaults and never leaves the user's own layout changed.
@MainActor
enum PanelPreferences {
    private static let store: UserDefaults? =
        ProcessInfo.processInfo.environment["IMAGEFLOW_TEST_CONTROL"] == "1" ? nil : .standard

    static func mode(_ panel: String) -> PanelMode? {
        store?.string(forKey: "panels.\(panel).mode").flatMap(PanelMode.init(rawValue:))
    }

    static func size(_ panel: String) -> CGFloat? {
        guard let value = store?.object(forKey: "panels.\(panel).size") as? Double, value.isFinite else { return nil }
        return CGFloat(value)
    }

    /// Set while Focus Mode hides the panels: their hidden modes are not the layout the next launch should open in.
    static var suspended = false

    static func save(_ panel: String, mode: PanelMode, size: CGFloat? = nil) {
        guard !suspended else { return }
        store?.set(mode.rawValue, forKey: "panels.\(panel).mode")
        if let size { store?.set(Double(size), forKey: "panels.\(panel).size") }
    }

    static func flag(_ key: String) -> Bool { store?.bool(forKey: key) ?? false }
    static func setFlag(_ key: String, _ value: Bool) { store?.set(value, forKey: key) }

    /// A panel's radio items, Expanded / Compact / Hidden, each sending `action` with the mode's raw value as
    /// its represented object; the target's `validateMenuItem` checks the current one. `compactKey` gives the
    /// Compact item ⌃⌥⌘ and that letter, beside the panel's ⌃⌘ toggle.
    static func modeItems(target: AnyObject, action: Selector, compactKey: String) -> [NSMenuItem] {
        PanelMode.allCases.map { mode in
            let item = NSMenuItem(title: mode.title, action: action, keyEquivalent: mode == .compact ? compactKey : "")
            if mode == .compact { item.keyEquivalentModifierMask = [.control, .option, .command] }
            item.representedObject = mode.rawValue
            item.target = target
            return item
        }
    }

    /// A submenu of `modeItems`, for the View menu and a toolbar button's contextual menu.
    static func modeMenu(_ title: String, target: AnyObject, action: Selector, compactKey: String) -> NSMenu {
        let menu = NSMenu(title: title)
        for item in modeItems(target: target, action: action, compactKey: compactKey) { menu.addItem(item) }
        return menu
    }
}
