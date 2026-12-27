import AppKit
import UniformTypeIdentifiers

/// The menus that are the same whatever is open: the app's, Window and Help.
///
/// AppKit keeps the list of windows, the services and the search field of Help in the menus it was given, so there is one of each. They move to the menu bar that is shown:
/// every book has a menu bar of its own (`BookDocumentWindow.menuBar`).
@MainActor
enum MainMenu {
    private static var app: NSMenuItem = item(appMenu())
    private static var window: NSMenuItem = item(windowMenu())
    private static var help: NSMenuItem = item(helpMenu())

    /// Makes this the menu bar. `bar`: with the menus from File to View.
    static func show(_ bar: NSMenu) {
        guard NSApp.mainMenu !== bar || app.menu !== bar else { return }
        for one in [app, window, help] { one.menu?.removeItem(one) }
        bar.insertItem(app, at: 0)
        bar.addItem(window)
        bar.addItem(help)
        NSApp.mainMenu = bar
        (NSApp.windowsMenu, NSApp.helpMenu, NSApp.servicesMenu) = (window.submenu, help.submenu, services)
    }

    static func item(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
    @discardableResult
    static func add(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private static let services = NSMenu(title: "Services")
    private static func appMenu() -> NSMenu {
        let menu = NSMenu(title: "ImageFlow")
        add("About ImageFlow", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), to: menu)
        // “Restart to Update” once there is one (`validateMenuItem`).
        add("Check for Updates…", #selector(DocumentAppDelegate.checkForUpdates(_:)), to: menu)
        menu.addItem(.separator())
        add("Settings…", #selector(DocumentAppDelegate.showSettings(_:)), ",", to: menu)
        add("Connect an Agent…", #selector(DocumentAppDelegate.connectAgent(_:)), to: menu)
        menu.addItem(.separator())
        menu.addItem(item(services))
        menu.addItem(.separator())
        add("Hide ImageFlow", #selector(NSApplication.hide(_:)), "h", to: menu)
        add("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], to: menu)
        add("Show All", #selector(NSApplication.unhideAllApplications(_:)), to: menu)
        menu.addItem(.separator())
        add("Quit ImageFlow", #selector(NSApplication.terminate(_:)), "q", to: menu)
        return menu
    }

    /// AppKit adds the tiling commands and the list of windows.
    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        add("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", to: menu)
        add("Zoom", #selector(NSWindow.performZoom(_:)), to: menu)
        menu.addItem(.separator())
        add("Welcome to ImageFlow", #selector(DocumentAppDelegate.showWelcome(_:)), "1", [.shift, .command], to: menu)
        add("Templates", #selector(DocumentAppDelegate.showTemplates(_:)), to: menu)
        add("Synced Books", #selector(DocumentAppDelegate.showSyncedBooks(_:)), "4", [.control, .command], to: menu)
        menu.addItem(.separator())
        add("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), to: menu)
        return menu
    }

    private static func helpMenu() -> NSMenu {
        let menu = NSMenu(title: "Help")
        add("ImageFlow Help", #selector(DocumentAppDelegate.showGuide(_:)), "?", to: menu)
        add("Keyboard Shortcuts", #selector(DocumentAppDelegate.showShortcuts(_:)), to: menu)
        add("Template Authoring Guide", #selector(DocumentAppDelegate.showTemplateGuide(_:)), to: menu)
        add("Report an Issue…", #selector(DocumentAppDelegate.reportIssue(_:)), to: menu)
        add("Show Sync Log", #selector(DocumentAppDelegate.showSyncLog(_:)), to: menu)
        menu.addItem(.separator())
        add("Acknowledgements", #selector(DocumentAppDelegate.showAcknowledgements(_:)), to: menu)
        return menu
    }
}

/// What the app hands to other programs: pages of the site, files to show. A check only notes it.
@MainActor
enum Outside {
    /// For checks: what would have been opened.
    private(set) static var opened: [String] = []

    static func note(_ what: String) { opened.append(what) }
    static func open(_ url: URL) {
        opened.append(url.absoluteString)
        if !BookJobs.automated { NSWorkspace.shared.open(url) }
    }
    static func show(_ file: URL) {
        opened.append(file.path)
        if !BookJobs.automated { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }
}

extension DocumentAppDelegate {
    private func openSite(_ path: String) { Outside.open(URL(string: "https://imageflow.uk/" + path)!) }
    @objc func showGuide(_ sender: Any?) { openSite("guide/getting-started") }
    @objc func showShortcuts(_ sender: Any?) { openSite("guide/workspace") }
    @objc func showTemplateGuide(_ sender: Any?) { openSite("templates/") }
    @objc func reportIssue(_ sender: Any?) { Outside.open(URL(string: "https://github.com/wirhabenzeit/imageflow/issues/new")!) }
    @objc func showAcknowledgements(_ sender: Any?) {
        guard let file = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt") else { return NSSound.beep() }
        Outside.open(file)
    }
}

/// The Book menu's commands about the selected spread, which the sidebar has for its row.
extension BookWindowController {
    private static let spreadCommands: [(title: String, op: String, key: String, modifiers: NSEvent.ModifierFlags)?] = [
        ("New Spread", "add", "n", [.command, .shift]), ("Duplicate Spread", "duplicate", "d", .command), ("Delete Spread", "delete", "", []), nil,
        ("Move Up", "up", "\u{F700}", [.command, .option]), ("Move Down", "down", "\u{F701}", [.command, .option]),
        ("Move to Start", "start", "", []), ("Move to End", "end", "", []), ("Swap Pages", "swap", "", []),
    ]

    /// Before what is already in the menu.
    func installBookCommands(menu: NSMenu) {
        var items = Self.spreadCommands.map { command -> NSMenuItem in
            guard let command else { return .separator() }
            let item = NSMenuItem(title: command.title, action: #selector(runSpreadCommand(_:)), keyEquivalent: command.key)
            (item.keyEquivalentModifierMask, item.representedObject, item.target) = (command.modifiers, command.op, self)
            return item
        }
        let check = NSMenuItem(title: "Check Book", action: #selector(checkBook), keyEquivalent: "k")
        (check.keyEquivalentModifierMask, check.target) = ([.command, .shift], self)
        items += [.separator(), check, .separator()]
        for (index, item) in items.enumerated() { menu.insertItem(item, at: index) }
    }

    @objc func runSpreadCommand(_ sender: NSMenuItem) {
        guard let op = sender.representedObject as? String, canRun(op) else { return NSSound.beep() }
        // Several selected spreads are the list's to say.
        if sidebar.list.isGroup, op != "add" { return sidebar.list.runAction(op) }
        let sheet = requested
        // As the arrow keys of the list: past the spread beside it.
        if op == "up" || op == "down" { sidebar.perform("move", sheet: sheet, target: sheet + (op == "up" ? -1 : 1)) } else { sidebar.perform(op, sheet: sheet) }
    }

    /// Whether the book takes this command for the selected spread now.
    func canRun(_ op: String) -> Bool {
        guard acceptsEdits, let state = sidebar.state else { return false }
        if op == "add", state.isWithoutSpreads { return true }
        guard let all = state.actions, all.indices.contains(requested) else { return false }
        var actions = all[requested]
        if sidebar.list.isGroup, op != "add" {
            if op == "swap" { return false }
            guard let group = sidebar.list.groupActions?(Set(sidebar.list.selectedIDs)) else { return false }
            actions = group
        }
        return switch op {
        case "add": actions.add
        case "duplicate": actions.duplicate
        case "delete": actions.delete
        case "up": actions.up
        case "down": actions.down
        case "start": actions.start
        case "end": actions.end
        case "swap": state.swappable.indices.contains(requested) && state.swappable[requested]
        default: false
        }
    }

    @objc func checkBook() { jobs.checkByHand() }
    @objc func deleteSelectedSpread() {
        guard canRun("delete") else { return }
        if sidebar.list.isGroup { sidebar.list.runAction("delete") } else { sidebar.perform("delete", sheet: requested) }
    }
}
