import AppKit
import ImageFlowBook
import ImageFlowBookDocument
import UniformTypeIdentifiers

/// The window of a book document. `NSWindow` answers `undo:` with an undo manager, before the document is asked; here the document is.
///
/// A focused text field answers earlier than either. So does the CEF view, which hands ⌘Z to the page: with the focus there and no text field active nothing
/// happens yet.
final class BookDocumentWindow: NSWindow {
    /// The menu bar while this window is the main one: its commands belong to one window.
    var menuBar: NSMenu?

    private var document: BookDocument? { windowController?.document as? BookDocument }

    override func becomeMain() {
        super.becomeMain()
        if let menuBar { NSApp.mainMenu = menuBar }
    }

    @objc func undo(_ sender: Any?) { document?.undo(sender) }
    @objc func redo(_ sender: Any?) { document?.redo(sender) }

    private func isHistory(_ action: Selector?) -> Bool { action == #selector(undo(_:)) || action == #selector(redo(_:)) }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        isHistory(item.action) ? document?.validateUserInterfaceItem(item) ?? false : super.validateMenuItem(item)
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        isHistory(item.action) ? document?.validateUserInterfaceItem(item) ?? false : super.validateUserInterfaceItem(item)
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
            alert.informativeText = [reason.localizedDescription, reason.recoverySuggestion].compactMap { $0 }.joined(separator: " ")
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
