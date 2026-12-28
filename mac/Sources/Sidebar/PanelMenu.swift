import AppKit
import ImageFlowUI

extension PanelPreferences {
    /// A panel's radio items, Expanded / Compact / Hidden, each sending `action` with the mode's raw value as
    /// its represented object; the target's `validateMenuItem` checks the current one. `compactKey` gives the
    /// Compact item ⌃⌥⌘ and that letter, beside the panel's ⌃⌘ toggle.
    static func modeItems(target: AnyObject? = nil, action: Selector, compactKey: String) -> [NSMenuItem] {
        PanelMode.allCases.map { mode in
            let item = NSMenuItem(title: mode.title, action: action, keyEquivalent: mode == .compact ? compactKey : "")
            if mode == .compact { item.keyEquivalentModifierMask = [.control, .option, .command] }
            item.representedObject = mode.rawValue
            item.target = target
            return item
        }
    }

    /// A submenu of `modeItems`, for the View menu and a toolbar button's contextual menu.
    public static func modeMenu(_ title: String, target: AnyObject? = nil, action: Selector, compactKey: String) -> NSMenu {
        let menu = NSMenu(title: title)
        for item in modeItems(target: target, action: action, compactKey: compactKey) { menu.addItem(item) }
        return menu
    }
}
