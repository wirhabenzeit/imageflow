import AppKit
import ImageFlowBook
import ImageFlowBookDocument
import UniformTypeIdentifiers

/// The window of a book document. `NSWindow` answers `undo:` with an undo manager, before the document is asked; here the document is.
///
/// While text is typed in a native field, both are about that text only, also when there is nothing to undo in it: a book edit is not taken back from there. The CEF
/// view answers earlier than the window and hands ⌘Z to the page: with the focus there nothing happens yet.
final class BookDocumentWindow: NSWindow {
    /// The menu bar while this window is the main one: its commands belong to one window.
    var menuBar: NSMenu?

    private var document: BookDocument? { windowController?.document as? BookDocument }

    override func becomeMain() {
        super.becomeMain()
        if let menuBar { NSApp.mainMenu = menuBar }
    }

    /// The text that is being typed: a text view has no `undo:` of its own, the window acts for it.
    private var typing: NSTextView? { firstResponder as? NSTextView }

    @objc func undo(_ sender: Any?) {
        guard let typing else { document?.undo(sender); return }
        typing.breakUndoCoalescing()
        if let manager = typing.undoManager, manager.canUndo { manager.undo() } else { NSSound.beep() }
    }
    @objc func redo(_ sender: Any?) {
        guard let typing else { document?.redo(sender); return }
        if let manager = typing.undoManager, manager.canRedo { manager.redo() } else { NSSound.beep() }
    }

    private func isHistory(_ action: Selector?) -> Bool { action == #selector(undo(_:)) || action == #selector(redo(_:)) }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        isHistory(item.action) ? offersHistory(item) : super.validateMenuItem(item)
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        isHistory(item.action) ? offersHistory(item) : super.validateUserInterfaceItem(item)
    }
    private func offersHistory(_ item: NSValidatedUserInterfaceItem) -> Bool {
        guard let typing else { return document?.validateUserInterfaceItem(item) ?? false }
        let (manager, isUndo) = (typing.undoManager, item.action == #selector(undo(_:)))
        (item as? NSMenuItem)?.title = manager.map { isUndo ? $0.undoMenuItemTitle : $0.redoMenuItemTitle } ?? (isUndo ? "Undo" : "Redo")
        return (isUndo ? manager?.canUndo : manager?.canRedo) ?? false
    }
}

/// Shows the dot as the session has it, also when AppKit sets it to what it believes itself.
final class BookDocumentWindowController: NSWindowController {
    override func setDocumentEdited(_ edited: Bool) {
        super.setDocumentEdited((document as? BookDocument)?.hasUnsavedEdits ?? edited)
    }
}

enum DocumentMenu {
    @MainActor
    private static func fill(_ file: NSMenu, _ commands: [(String, Selector, String)]) {
        for (index, (title, action, key)) in commands.enumerated() { file.insertItem(NSMenuItem(title: title, action: action, keyEquivalent: key), at: index) }
    }
    private static let open = ("Open…", #selector(NSDocumentController.openDocument(_:)), "o")

    /// The document's commands, before the window's own in File.
    @MainActor
    static func addCommands(to menu: NSMenu) {
        guard let file = menu.items.compactMap(\.submenu).first(where: { $0.title == "File" }) else { return }
        file.insertItem(.separator(), at: 0)
        fill(file, [open, ("Close", #selector(NSWindow.performClose(_:)), "w"), ("Save", #selector(NSDocument.save(_:)), "s"),
                    ("Rename…", #selector(NSDocument.rename(_:)), ""), ("Move To…", #selector(NSDocument.move(_:)), "")])
    }

    /// The menu bar while no book is open.
    @MainActor
    static func withoutBook() -> NSMenu {
        let menu = makeMainMenu(), file = NSMenu(title: "File"), item = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        fill(file, [open])
        item.submenu = file
        menu.insertItem(item, at: 1)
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
