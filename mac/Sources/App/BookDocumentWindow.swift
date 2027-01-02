import AppKit
import ImageFlowBook
import ImageFlowAppSupport
import UniformTypeIdentifiers

/// The window of a book document. `NSWindow` answers `undo:` with an undo manager, before the document is asked; here the document is.
///
/// While text is typed, in a native field or in the page, both are about that text only, also when there is nothing to undo in it: a book edit is not taken back
/// from there. The editor view of the page answers `undo:` and `redo:` before the window is asked, so the Edit menu uses `undoBook:` / `redoBook:` via the responder chain. `UndoRouting` says what they are about.
final class BookDocumentWindow: NSWindow {
    /// The window's own, of those that the document may have.
    private var book: BookWindowController? { windowController as? BookWindowController }
    private var document: BookDocument? { book?.document as? BookDocument }

    /// A field is being typed in from here on, or not any more.
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        defer {
            document?.sync?.focusChanged()
            book?.historyChanged()
        }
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
        if book?.presents(event) == true { return }
        super.keyDown(with: event)
    }

    @objc func undoBook(_ sender: Any?) { if let book { UndoRouting.resolve(in: self).perform(.undo, sender, book.ports) } }
    @objc func redoBook(_ sender: Any?) { if let book { UndoRouting.resolve(in: self).perform(.redo, sender, book.ports) } }

    /// Edit › Find › Find…
    @objc func findInWindow(_ sender: Any?) { if !FindRouting.perform(in: self) { book?.ports.beep() } }

    /// Edit › Delete without a text: the spread that is selected in the list. A text, and the page, take the command before the window.
    @objc func delete(_ sender: Any?) { book?.deleteSelectedSpread() }
    private func offersDelete() -> Bool { book.map { $0.sidebar.hasFocus && $0.allows(.delete) } ?? false }

    private func offers(_ item: NSValidatedUserInterfaceItem) -> Bool? {
        item.action == #selector(delete(_:)) ? offersDelete() : FindRouting.validate(item, in: self) ?? UndoRouting.validate(item, UndoRouting.resolve(in: self))
    }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool { offers(item) ?? super.validateMenuItem(item) }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool { offers(item) ?? super.validateUserInterfaceItem(item) }
}

/// Asks on the book's window what is to become of edits that cannot be saved.
@MainActor
final class UnsavedSheet: UnsavedQuestions {
    static let buttons: [(String, UnsavedAnswer)] = [("Try Again", .tryAgain), ("Save a Copy…", .saveCopy), ("Don’t Save", .dontSave), ("Cancel", .cancel)]
    private weak var document: BookDocument?
    private let name: String, ports: AppPorts

    init(_ document: BookDocument) { (self.document, name, ports) = (document, document.displayName, document.ports) }
    /// For a session that has no window any more.
    init(folder: URL, _ ports: AppPorts) {
        self.ports = ports
        name = folder.deletingPathExtension().lastPathComponent
    }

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
        await ports.place(.init(purpose: .unsavedCopy, message: "The copy is a book of its own and has all changes.", name: name + " copy", types: [UTType(BookDocument.type)].compactMap(\.self)), on: window())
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
        guard let window = document?.book?.bookWindow else { return nil }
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
