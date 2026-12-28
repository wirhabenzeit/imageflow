import AppKit
import ImageFlowMacViews
import ImageFlowUI
import UniformTypeIdentifiers

/// The single application menu bar, installed once at launch.
///
/// Every document, window, panel, canvas and editing command uses `target = nil` so AppKit routes and validates it
/// through the responder chain (`firstResponder` → `NSWindow` → `BookWindowController` → `BookDocument` →
/// `DocumentAppDelegate` → `BookDocumentController`). Book-only menus (`Book`, `Assets`) and book-only items in
/// `File` and `View` are shown while at least one book is open and removed when none is.
@MainActor
enum MainMenu {
    private static let bar = NSMenu()
    private static let services = NSMenu(title: "Services")
    private static let fileMenu = NSMenu(title: "File")
    private static let viewMenu = NSMenu(title: "View")
    private static let bookItem = item(makeBookMenu())
    private static let assetsItem = item(makeAssetsMenu())
    private static var installed = false
    private static var showsBookMenus = false

    /// Installs the unified `NSApp.mainMenu` once at launch.
    static func install() {
        guard !installed else { return }
        installed = true
        let app = item(appMenu())
        let file = item(fileMenu)
        let edit = item(editMenu())
        let view = item(viewMenu)
        let window = item(windowMenu())
        let help = item(helpMenu())
        for top in [app, file, edit, view, window, help] { bar.addItem(top) }
        rebuildFileMenu(withBook: false)
        rebuildViewMenu(withBook: false)
        NSApp.mainMenu = bar
        (NSApp.windowsMenu, NSApp.helpMenu, NSApp.servicesMenu) = (window.submenu, help.submenu, services)
    }

    /// Updates book-specific menus in place on the single `NSApp.mainMenu` without swapping the menu bar.
    static func setBookMenusVisible(_ visible: Bool) {
        if !installed { install() }
        guard visible != showsBookMenus else { return }
        showsBookMenus = visible
        rebuildFileMenu(withBook: visible)
        rebuildViewMenu(withBook: visible)
        if visible {
            let afterEdit = (bar.items.firstIndex { $0.submenu?.title == "Edit" } ?? 2) + 1
            if bookItem.menu == nil { bar.insertItem(bookItem, at: afterEdit) }
            if assetsItem.menu == nil { bar.insertItem(assetsItem, at: afterEdit + 1) }
        } else {
            if bookItem.menu === bar { bar.removeItem(bookItem) }
            if assetsItem.menu === bar { bar.removeItem(assetsItem) }
        }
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

    // MARK: - Static menus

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

    private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: #selector(BookDocumentWindow.undoBook(_:)), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: #selector(BookDocumentWindow.redoBook(_:)), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        add("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift], to: edit)
        // The text's own, and the selected spread's while the list of spreads has the keys (`BookDocumentWindow`).
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(item(findMenu()))
        return edit
    }

    /// Of a text that has a find bar: the window of a text (`MarkdownTextView`).
    private static func findMenu() -> NSMenu {
        let menu = NSMenu(title: "Find")
        for (title, action, key, modifiers) in [
            ("Find…", .showFindInterface, "f", .command),
            ("Find and Replace…", .showReplaceInterface, "f", [.command, .option]),
            ("Find Next", .nextMatch, "g", .command),
            ("Find Previous", .previousMatch, "g", [.command, .shift]),
            ("Use Selection for Find", .setSearchString, "", .command),
        ] as [(String, NSTextFinder.Action, String, NSEvent.ModifierFlags)] {
            add(title, #selector(NSResponder.performTextFinderAction(_:)), key, modifiers, to: menu).tag = action.rawValue
        }
        add("Jump to Selection", #selector(NSStandardKeyBindingResponding.centerSelectionInVisibleArea(_:)), "j", to: menu)
        return menu
    }

    private static func rebuildFileMenu(withBook: Bool) {
        fileMenu.removeAllItems()
        fileMenu.addItem(withTitle: "New Book…", action: #selector(DocumentAppDelegate.newBook(_:)), keyEquivalent: "n")
        fileMenu.addItem(withTitle: "Open…", action: #selector(NSDocumentController.openDocument(_:)), keyEquivalent: "o")
        fileMenu.addItem(RecentsMenu.item())
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        if withBook {
            fileMenu.addItem(withTitle: "Save", action: #selector(NSDocument.save(_:)), keyEquivalent: "s")
            fileMenu.addItem(withTitle: "Duplicate…", action: #selector(BookDocument.duplicateBook(_:)), keyEquivalent: "S")
            fileMenu.addItem(withTitle: "Rename…", action: #selector(NSDocument.rename(_:)), keyEquivalent: "")
            fileMenu.addItem(withTitle: "Move To…", action: #selector(NSDocument.move(_:)), keyEquivalent: "")
            fileMenu.addItem(withTitle: "Show in Finder", action: #selector(BookDocument.showBookInFinder(_:)), keyEquivalent: "")
            fileMenu.addItem(revertMenu())
            fileMenu.addItem(.separator())
            add("Export PDF…", #selector(BookWindowController.exportContentPDF), "e", [.command], to: fileMenu)
            fileMenu.addItem(withTitle: "Export Cover PDF…", action: #selector(BookWindowController.exportCoverPDF), keyEquivalent: "")
            add("Export Proof…", #selector(BookWindowController.exportProofPDF), "e", [.command, .option], to: fileMenu)
            fileMenu.addItem(.separator())
            fileMenu.addItem(withTitle: "Sync", action: nil, keyEquivalent: "").submenu = syncMenu()
        } else {
            fileMenu.addItem(.separator())
            // A book that is only in the storage is found without another one open.
            fileMenu.addItem(withTitle: "Manage Synced Books…", action: #selector(DocumentAppDelegate.showSyncedBooks(_:)), keyEquivalent: "")
        }
    }

    private static func revertMenu() -> NSMenuItem {
        let menu = NSMenu(title: "Revert To"), item = NSMenuItem(title: "Revert To", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Last Opened…", action: #selector(BookDocument.revertToOpened(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Version on Disk", action: #selector(BookDocument.revertToDisk(_:)), keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func syncMenu() -> NSMenu {
        let menu = NSMenu(title: "Sync")
        menu.addItem(withTitle: "Sync Now", action: #selector(BookDocument.syncNow(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Download Originals", action: #selector(BookDocument.downloadOriginals(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Start Syncing", action: #selector(BookDocument.startSyncing(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Stop Syncing on This Mac…", action: #selector(BookDocument.stopSyncing(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Manage Synced Books…", action: #selector(DocumentAppDelegate.showSyncedBooks(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Set Up Sync…", action: #selector(DocumentAppDelegate.showSyncSettings(_:)), keyEquivalent: "")
        return menu
    }

    private static let spreadCommands: [(title: String, op: String, key: String, modifiers: NSEvent.ModifierFlags)?] = [
        ("New Spread", "add", "n", [.command, .shift]), ("Duplicate Spread", "duplicate", "d", .command), ("Delete Spread", "delete", "", []), nil,
        ("Move Up", "up", "\u{F700}", [.command, .option]), ("Move Down", "down", "\u{F701}", [.command, .option]),
        ("Move to Start", "start", "", []), ("Move to End", "end", "", []), ("Swap Pages", "swap", "", []),
    ]

    private static func makeBookMenu() -> NSMenu {
        let menu = NSMenu(title: "Book")
        for command in spreadCommands {
            guard let command else { menu.addItem(.separator()); continue }
            let item = add(command.title, #selector(BookWindowController.runSpreadCommand(_:)), command.key, command.modifiers, to: menu)
            item.representedObject = command.op
        }
        menu.addItem(.separator())
        add("Check Book", #selector(BookWindowController.checkBook), "k", [.command, .shift], to: menu)
        menu.addItem(.separator())
        let template = NSMenu(title: "Template")
        template.addItem(withTitle: "Rebuild Template Dependencies", action: #selector(BookDocument.rebuildTemplateDependencies(_:)), keyEquivalent: "")
        template.addItem(withTitle: "Stop Trusting This Book’s Template…", action: #selector(BookDocument.stopTrustingTemplate(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Template", action: nil, keyEquivalent: "").submenu = template
        return menu
    }

    private static func makeAssetsMenu() -> NSMenu {
        let assets = NSMenu(title: "Assets")
        add("Import…", #selector(BookWindowController.runImportPanel), "i", [.command, .shift], to: assets)
        assets.addItem(withTitle: "Import from Photos…", action: #selector(BookWindowController.importFromPhotos), keyEquivalent: "")
        assets.addItem(withTitle: "Import Selected from Lightroom Classic…", action: #selector(BookWindowController.importSelectedFromLightroom), keyEquivalent: "")
        assets.addItem(withTitle: "Copy Imported Files into Book", action: #selector(BookWindowController.toggleCopiesImports), keyEquivalent: "")
        assets.addItem(.separator())
        assets.addItem(withTitle: "Retry", action: #selector(BookWindowController.retrySources), keyEquivalent: "")
        assets.addItem(withTitle: "Locate…", action: #selector(BookWindowController.locateChosenAsset), keyEquivalent: "")
        assets.addItem(withTitle: "Locate Folder…", action: #selector(BookWindowController.locateMissingAssets), keyEquivalent: "")
        assets.addItem(.separator())
        assets.addItem(withTitle: "Copy into Book…", action: #selector(BookWindowController.copyChosenIntoBook), keyEquivalent: "")
        assets.addItem(withTitle: "Copy All into Book…", action: #selector(BookWindowController.copyAllIntoBook), keyEquivalent: "")
        assets.addItem(.separator())
        assets.addItem(withTitle: "Manage Assets…", action: #selector(BookWindowController.manageAssets), keyEquivalent: "")
        return assets
    }

    private static func rebuildViewMenu(withBook: Bool) {
        viewMenu.removeAllItems()
        if withBook {
            add("Hide Sidebar", #selector(BookWindowController.toggleSidebarAction(_:)), "s", [.control, .command], to: viewMenu)
            viewMenu.addItem(withTitle: "Sidebar", action: nil, keyEquivalent: "").submenu =
                PanelPreferences.modeMenu("Sidebar", action: #selector(BookWindowController.chooseSidebarModeAction(_:)), compactKey: "s")
            add("Hide Inspector", #selector(BookWindowController.toggleInspectorAction(_:)), "i", [.option, .command], to: viewMenu)
            viewMenu.addItem(withTitle: "Inspector", action: nil, keyEquivalent: "").submenu =
                PanelPreferences.modeMenu("Inspector", action: #selector(BookWindowController.chooseInspectorModeAction(_:)), compactKey: "i")
            add("Hide Assets", #selector(BookWindowController.toggleAssetStrip), "3", [.option, .command], to: viewMenu)
            viewMenu.addItem(withTitle: "Assets", action: nil, keyEquivalent: "").submenu =
                PanelPreferences.modeMenu("Assets", action: #selector(BookWindowController.chooseAssetsMode(_:)), compactKey: "a")
            viewMenu.addItem(.separator())
            add("Focus Sidebar", #selector(BookWindowController.focusSidebarAction(_:)), "1", .command, to: viewMenu)
            viewMenu.addItem(.separator())

            let layout = NSMenu(title: "Canvas Layout"), count = NSMenu(title: "Columns")
            layout.addItem(withTitle: "Vertical", action: #selector(BookWindowController.chooseCanvasVertical(_:)), keyEquivalent: "")
            layout.addItem(withTitle: "Grid", action: #selector(BookWindowController.chooseCanvasGrid(_:)), keyEquivalent: "")
            layout.addItem(.separator())
            for columns in 1...4 {
                count.addItem(withTitle: columns == 1 ? "1 Column" : "\(columns) Columns", action: #selector(BookWindowController.chooseCanvasColumns(_:)), keyEquivalent: "").tag = columns
            }
            layout.addItem(withTitle: "Columns", action: nil, keyEquivalent: "").submenu = count
            viewMenu.addItem(withTitle: "Canvas Layout", action: nil, keyEquivalent: "").submenu = layout
            viewMenu.addItem(withTitle: "Show Guides", action: #selector(BookWindowController.toggleCanvasGuides(_:)), keyEquivalent: "")
            viewMenu.addItem(withTitle: "Show Cover", action: #selector(BookWindowController.toggleCanvasCover(_:)), keyEquivalent: "")
            viewMenu.addItem(.separator())

            add("Zoom Out", #selector(BookWindowController.zoomOutAction(_:)), "-", [.command], to: viewMenu)
            let zoomIn = add("Zoom In", #selector(BookWindowController.zoomInAction(_:)), "+", [.command], to: viewMenu)
            // The same key without Shift, where + needs it.
            let zoomInKey = add("Zoom In", #selector(BookWindowController.zoomInAction(_:)), "=", [.command], to: viewMenu)
            // The characters themselves: AppKit would move them to other keys of keyboards where they need Shift (⌘! on a Swiss one).
            for item in [zoomIn, zoomInKey] { item.allowsAutomaticKeyEquivalentLocalization = false }
            (zoomInKey.isHidden, zoomInKey.allowsKeyEquivalentWhenHidden) = (true, true)
            // 100% is the book's printed size on this display (⌘0); Zoom to Fit is ⌘9, as in the Electron app.
            add("Actual Size", #selector(BookWindowController.zoomActualSizeAction(_:)), "0", [.command], to: viewMenu)
            add("Zoom to Fit", #selector(BookWindowController.resetZoomToFit), "9", [.command], to: viewMenu)
            viewMenu.addItem(.separator())
            add("Focus Mode", #selector(BookWindowController.toggleFocusMode), "0", [.option, .command], to: viewMenu)
            viewMenu.addItem(.separator())
            add("Presentation", #selector(BookWindowController.togglePresentation), "w", .shift, to: viewMenu)
            add("Present from Beginning", #selector(BookWindowController.presentFromBeginning), "w", [.option, .shift], to: viewMenu)
            viewMenu.addItem(.separator())
        }
        // Set here, or AppKit adds one of its own to every menu bar.
        add("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.control, .command], to: viewMenu)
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
