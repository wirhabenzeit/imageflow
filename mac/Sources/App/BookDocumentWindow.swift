import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookDocument
import UniformTypeIdentifiers

/// The window of a book document. `NSWindow` answers `undo:` with an undo manager, before the document is asked; here the document is.
///
/// While text is typed, in a native field or in the page, both are about that text only, also when there is nothing to undo in it: a book edit is not taken back
/// from there. The editor view of the page answers `undo:` and `redo:` before the window is asked, so the Edit menu uses `undoBook:` / `redoBook:` via the responder chain.
final class BookDocumentWindow: NSWindow {
    private var document: BookDocument? { windowController?.document as? BookDocument }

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
        if document?.book?.presents(event) == true { return }
        guard CheckMode.isOn else { return super.keyDown(with: event) }
        // A key that nothing takes beeps, and a check presses many. The last responder does that, which is the window's controller and not the window.
        var last: NSResponder = self
        while let next = last.nextResponder { last = next }
        last.nextResponder = SilentEnd.shared
        defer { last.nextResponder = nil }
        super.keyDown(with: event)
    }
    /// The end of the responder chain while a check presses a key.
    private final class SilentEnd: NSResponder {
        static let shared = SilentEnd()
        override func noResponder(for eventSelector: Selector) {}
    }

    /// The text that is being typed: a text view has no `undo:` of its own, the window acts for it.
    private var typing: NSTextView? { firstResponder as? NSTextView }

    /// What the text of a sheet on this window, or of the page, does with `undo:` or `redo:`. False when no text is being typed there.
    private func passOn(_ action: Selector, _ sender: Any?) -> Bool {
        // Only as the main window: a command sent to a book while another book's window has the keys is for this book.
        // The Book check's panel has no text of its own: there the command stays the book's.
        if isMainWindow, let key = NSApp.keyWindow, key !== self, !(key is BookCheckPanel) {
            if let text = key.firstResponder as? NSTextView {
                let isUndo = action == Selector(("undo:"))
                if isUndo { text.breakUndoCoalescing() }
                if let manager = text.undoManager, isUndo ? manager.canUndo : manager.canRedo {
                    if isUndo { manager.undo() } else { manager.redo() }
                } else {
                    QuietChecks.beep()
                }
                return true
            }
            return key.tryToPerform(action, with: sender)
        }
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
        if let manager = typing.undoManager, manager.canUndo { manager.undo() } else { QuietChecks.beep() }
    }
    @objc func redoBook(_ sender: Any?) {
        if passOn(Selector(("redo:")), sender) { return }
        guard let typing else { document?.redo(); return }
        if let manager = typing.undoManager, manager.canRedo { manager.redo() } else { QuietChecks.beep() }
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
        let isUndo = item.action == #selector(undoBook(_:))
        if typingInPage {
            (item as? NSMenuItem)?.title = isUndo ? "Undo" : "Redo"
            return true
        }
        if isMainWindow, let key = NSApp.keyWindow, key !== self, !(key is BookCheckPanel) {
            return Self.validateWindowUndo(key, item: item, isUndo: isUndo)
        }
        guard let typing else { return document?.validateUserInterfaceItem(item) ?? false }
        let manager = typing.undoManager
        (item as? NSMenuItem)?.title = manager.map { isUndo ? $0.undoMenuItemTitle : $0.redoMenuItemTitle } ?? (isUndo ? "Undo" : "Redo")
        return (isUndo ? manager?.canUndo : manager?.canRedo) ?? false
    }

    /// Validates Undo/Redo accurately against a non-document key window's active text view or undo manager.
    static func validateWindowUndo(_ window: NSWindow, item: NSValidatedUserInterfaceItem, isUndo: Bool) -> Bool {
        let manager = (window.firstResponder as? NSTextView)?.undoManager ?? window.undoManager
        (item as? NSMenuItem)?.title = manager.map { isUndo ? $0.undoMenuItemTitle : $0.redoMenuItemTitle } ?? (isUndo ? "Undo" : "Redo")
        return (isUndo ? manager?.canUndo : manager?.canRedo) ?? false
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
