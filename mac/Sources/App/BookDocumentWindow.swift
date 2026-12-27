import AppKit
import ImageFlowBook
import ImageFlowBookDocument
import UniformTypeIdentifiers

/// The window of a book document. `NSWindow` answers `undo:` with an undo manager, before the document is asked; here the document is.
///
/// While text is typed, in a native field or in the page, both are about that text only, also when there is nothing to undo in it: a book edit is not taken back
/// from there. The editor view of the page answers `undo:` and `redo:` before the window is asked, so the menu of a book has two commands that only this window has.
final class BookDocumentWindow: NSWindow {
    /// The menu bar while this window is the main one: its commands belong to one window.
    var menuBar: NSMenu?

    private var document: BookDocument? { windowController?.document as? BookDocument }

    override func becomeMain() {
        super.becomeMain()
        if let menuBar { MainMenu.show(menuBar) }
    }

    /// A field is being typed in from here on, or not any more.
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        defer { document?.sync?.focusChanged() }
        return super.makeFirstResponder(responder)
    }

    /// Keys and clicks that come while the book closes would be lost with the window.
    override func sendEvent(_ event: NSEvent) {
        let isInput = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
        if isInput, document?.takesInput == false { return }
        super.sendEvent(event)
    }

    /// ⇧W, which is no key equivalent for AppKit without Command: it comes here when nothing in the window has taken it as text.
    override func keyDown(with event: NSEvent) {
        if document?.book?.presents(event) != true { super.keyDown(with: event) }
    }

    /// The text that is being typed: a text view has no `undo:` of its own, the window acts for it.
    private var typing: NSTextView? { firstResponder as? NSTextView }

    /// What the text of a sheet on this window, or of the page, does with `undo:` or `redo:`. False when no text is being typed there.
    private func passOn(_ action: Selector, _ sender: Any?) -> Bool {
        // Only as the main window: a command sent to a book while another book's window has the keys is for this book.
        // The Book check's panel has no text of its own: there the command stays the book's.
        if isMainWindow, let key = NSApp.keyWindow, key !== self, !(key is BookCheckPanel) { return key.tryToPerform(action, with: sender) }
        guard typingInPage else { return false }
        return NSApp.sendAction(action, to: firstResponder, from: sender)
    }
    private var typingInPage: Bool {
        guard let book = document?.book, book.pageTyping, let browser = book.browser, let focus = firstResponder as? NSView else { return false }
        return focus.isDescendant(of: browser)
    }

    @objc func undoBook(_ sender: Any?) {
        if passOn(Selector(("undo:")), sender) { return }
        guard let typing else { document?.undo(); return }
        typing.breakUndoCoalescing()
        if let manager = typing.undoManager, manager.canUndo { manager.undo() } else { NSSound.beep() }
    }
    @objc func redoBook(_ sender: Any?) {
        if passOn(Selector(("redo:")), sender) { return }
        guard let typing else { document?.redo(); return }
        if let manager = typing.undoManager, manager.canRedo { manager.redo() } else { NSSound.beep() }
    }

    /// Edit › Delete without a text: the spread that is selected in the list. A text, and the page, take the command before the window.
    @objc func delete(_ sender: Any?) { document?.book?.deleteSelectedSpread() }
    private func offersDelete() -> Bool { document?.book.map { $0.sidebar.hasFocus && $0.canRun("delete") } ?? false }

    private func isHistory(_ action: Selector?) -> Bool { action == #selector(undoBook(_:)) || action == #selector(redoBook(_:)) }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(delete(_:)) { return offersDelete() }
        return isHistory(item.action) ? offersHistory(item) : super.validateMenuItem(item)
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(delete(_:)) { return offersDelete() }
        return isHistory(item.action) ? offersHistory(item) : super.validateUserInterfaceItem(item)
    }
    private func offersHistory(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if NSApp.keyWindow.map({ $0 !== self && !($0 is BookCheckPanel) }) ?? false || typingInPage {
            (item as? NSMenuItem)?.title = item.action == #selector(undoBook(_:)) ? "Undo" : "Redo"
            return true
        }
        guard let typing else { return document?.validateUserInterfaceItem(item) ?? false }
        let (manager, isUndo) = (typing.undoManager, item.action == #selector(undoBook(_:)))
        (item as? NSMenuItem)?.title = manager.map { isUndo ? $0.undoMenuItemTitle : $0.redoMenuItemTitle } ?? (isUndo ? "Undo" : "Redo")
        return (isUndo ? manager?.canUndo : manager?.canRedo) ?? false
    }
}

/// Shows the dot as the session has it, also when AppKit sets it to what it believes itself.
final class BookDocumentWindowController: NSWindowController {
    override func setDocumentEdited(_ edited: Bool) {
        super.setDocumentEdited((document as? BookDocument)?.hasUnsavedEdits ?? edited)
    }
    /// The book's title. The menu below it, with Rename and Move To, is about the file.
    override func windowTitle(forDocumentDisplayName name: String) -> String { (document as? BookDocument)?.shownTitle ?? name }
}

enum DocumentMenu {
    @MainActor
    private static func fill(_ file: NSMenu, _ commands: [(String, Selector, String)]) {
        for (index, (title, action, key)) in commands.enumerated() { file.insertItem(NSMenuItem(title: title, action: action, keyEquivalent: key), at: index) }
    }
    /// The first commands of File, with or without a book.
    private static let starts = [("New Book…", #selector(DocumentAppDelegate.newBook(_:)), "n"), ("Open…", #selector(NSDocumentController.openDocument(_:)), "o")]
    private static let close = ("Close", #selector(NSWindow.performClose(_:)), "w")

    /// The document's commands, before the window's own in File.
    @MainActor
    static func addCommands(to menu: NSMenu, of book: BookWindowController) {
        for item in menu.items.compactMap(\.submenu).flatMap(\.items) {
            if item.action == Selector(("undo:")) { item.action = #selector(BookDocumentWindow.undoBook(_:)) }
            if item.action == Selector(("redo:")) { item.action = #selector(BookDocumentWindow.redoBook(_:)) }
        }
        guard let file = menu.items.compactMap(\.submenu).first(where: { $0.title == "File" }) else { return }
        file.insertItem(.separator(), at: 0)
        let commands: [(String, Selector, String)] = [close, ("Save", #selector(NSDocument.save(_:)), "s"), ("Duplicate…", #selector(BookDocument.duplicateBook(_:)), "S"),
                    ("Rename…", #selector(NSDocument.rename(_:)), ""), ("Move To…", #selector(NSDocument.move(_:)), ""), ("Show in Finder", #selector(BookDocument.showBookInFinder(_:)), "")]
        fill(file, starts + commands)
        file.insertItem(revert(), at: starts.count + commands.count)
        file.insertItem(RecentsMenu.item(), at: starts.count)
        file.insertItem(.separator(), at: starts.count + 1)
        file.addItem(.separator())
        file.addItem(withTitle: "Sync", action: nil, keyEquivalent: "").submenu = sync()
        // After Edit, as in the Electron app; the messages about packages name this path.
        let bookMenu = NSMenu(title: "Book"), template = NSMenu(title: "Template"), bookItem = MainMenu.item(bookMenu)
        template.addItem(withTitle: "Rebuild Template Dependencies", action: #selector(BookDocument.rebuildTemplateDependencies(_:)), keyEquivalent: "")
        template.addItem(withTitle: "Stop Trusting This Book’s Template…", action: #selector(BookDocument.stopTrustingTemplate(_:)), keyEquivalent: "")
        bookMenu.addItem(withTitle: "Template", action: nil, keyEquivalent: "").submenu = template
        book.installBookCommands(menu: bookMenu)
        menu.insertItem(bookItem, at: (menu.items.firstIndex { $0.submenu?.title == "Edit" } ?? menu.items.count - 1) + 1)
    }

    @MainActor
    private static func revert() -> NSMenuItem {
        let menu = NSMenu(title: "Revert To"), item = NSMenuItem(title: "Revert To", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Last Opened…", action: #selector(BookDocument.revertToOpened(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Version on Disk", action: #selector(BookDocument.revertToDisk(_:)), keyEquivalent: "")
        item.submenu = menu
        return item
    }

    /// As the Electron app's.
    @MainActor
    private static func sync() -> NSMenu {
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

    /// A menu bar with only Edit: `MainMenu` adds the app's menu, Window and Help.
    @MainActor
    static func editBar() -> NSMenu {
        let menu = NSMenu(), edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        MainMenu.add("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift], to: edit)
        // The text's own, and the selected spread's while the list of spreads has the keys (`BookDocumentWindow`).
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        menu.addItem(MainMenu.item(edit))
        edit.addItem(MainMenu.item(find()))
        return menu
    }

    /// Of a text that has a find bar: the window of a text (`MarkdownTextView`).
    @MainActor
    private static func find() -> NSMenu {
        let menu = NSMenu(title: "Find")
        for (title, action, key, modifiers) in [("Find…", .showFindInterface, "f", .command), ("Find and Replace…", .showReplaceInterface, "f", [.command, .option]), ("Find Next", .nextMatch, "g", .command),
            ("Find Previous", .previousMatch, "g", [.command, .shift]), ("Use Selection for Find", .setSearchString, "", .command)] as [(String, NSTextFinder.Action, String, NSEvent.ModifierFlags)] {
            MainMenu.add(title, #selector(NSResponder.performTextFinderAction(_:)), key, modifiers, to: menu).tag = action.rawValue
        }
        MainMenu.add("Jump to Selection", #selector(NSStandardKeyBindingResponding.centerSelectionInVisibleArea(_:)), "j", to: menu)
        return menu
    }

    /// Set here, or AppKit adds one of its own to every menu bar.
    @MainActor
    static func addFullScreen(to view: NSMenu) {
        if !view.items.isEmpty { view.addItem(.separator()) }
        MainMenu.add("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.control, .command], to: view)
    }

    /// The menu bar while no book is open.
    @MainActor
    static func withoutBook() -> NSMenu {
        let menu = editBar(), file = NSMenu(title: "File")
        fill(file, starts + [close])
        file.insertItem(RecentsMenu.item(), at: starts.count)
        file.insertItem(.separator(), at: starts.count + 1)
        file.addItem(.separator())
        // A book that is only in the storage is found without another one open.
        file.addItem(withTitle: "Manage Synced Books…", action: #selector(DocumentAppDelegate.showSyncedBooks(_:)), keyEquivalent: "")
        menu.insertItem(MainMenu.item(file), at: 0)
        // Of the window in front, as Settings.
        let view = NSMenu(title: "View")
        addFullScreen(to: view)
        menu.addItem(MainMenu.item(view))
        return menu
    }
}

/// Asks on the book's window what is to become of edits that cannot be saved.
@MainActor
final class UnsavedSheet: UnsavedQuestions {
    static let buttons: [(String, UnsavedAnswer)] = [("Try Again", .tryAgain), ("Save a Copy…", .saveCopy), ("Don’t Save", .dontSave), ("Cancel", .cancel)]
    /// Checks choose the place without the panel.
    static var place: URL?

    private weak var document: BookDocument?
    private let name: String

    init(_ document: BookDocument) { (self.document, name) = (document, document.displayName) }
    /// For a session that has no window any more.
    init(folder: URL) { name = folder.deletingPathExtension().lastPathComponent }

    func ask(about reason: BookError, copyProblem: Error?) async -> UnsavedAnswer {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if let copyProblem {
            alert.messageText = "The copy of “\(name)” could not be saved."
            alert.informativeText = copyProblem.localizedDescription + "\n\nThe book itself has changes that are not saved. " + reason.localizedDescription
        } else {
            alert.messageText = "The changes to “\(name)” could not be saved."
            // The usual words ask for a choice that this sheet does not have.
            if case .unresolvedConflict = reason {
                alert.informativeText = "Another program has changed the book too, and its version is on the disk. Save a copy to keep yours beside it. If you don’t save, only the one on the disk is left."
            } else {
                alert.informativeText = [reason.localizedDescription, reason.recoverySuggestion].compactMap { $0 }.joined(separator: " ")
            }
        }
        for (title, answer) in Self.buttons { alert.addButton(withTitle: title).hasDestructiveAction = answer == .dontSave }
        let index = await run(alert).rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        // Anything else is a sheet that was taken down.
        return Self.buttons.indices.contains(index) ? Self.buttons[index].1 : .cancel
    }

    func placeForCopy() async -> URL? {
        if BookJobs.automated { return Self.place }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name + " copy"
        if let type = UTType(BookDocument.type) { panel.allowedContentTypes = [type] }
        panel.message = "The copy is a book of its own and has all changes."
        let response = await withCheckedContinuation { continuation in
            guard let window = window() else { return onRunLoop { continuation.resume(returning: panel.runModal()) } }
            panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
        return response == .OK ? panel.url : nil
    }

    func copyLacks(_ files: [String], at url: URL) async {
        let alert = NSAlert()
        alert.messageText = "The copy has the texts and the layout, but not all files."
        alert.informativeText = "The folder of “\(name)” is gone, and \(files.count) files with it, such as \(files.first ?? ""). Bring them from a backup into “\(url.lastPathComponent)”."
        alert.addButton(withTitle: "OK")
        _ = await run(alert)
    }

    /// The window, in front so that the question is seen.
    private func window() -> NSWindow? {
        guard let window = document?.book?.window else { return nil }
        document?.book?.trustQuestion.dismiss()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private func run(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            guard let window = window() else { return onRunLoop { continuation.resume(returning: alert.runModal()) } }
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
    }
}
