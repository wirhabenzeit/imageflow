import AppKit
import ImageFlowAppSupport
import ImageFlowOpenBook

enum UndoStep {
    case undo, redo

    var name: String { self == .undo ? "Undo" : "Redo" }
    /// As a text on the page takes it.
    fileprivate var selector: Selector { self == .undo ? Selector(("undo:")) : Selector(("redo:")) }
}

/// What Undo and Redo are about now. The Edit menu, the toolbar and the commands themselves all ask `UndoRouting`, so that what is offered is what happens.
@MainActor
enum UndoTarget {
    /// The text that is being typed on the page, which keeps its own history. Whether there is a step in it only the page knows.
    case page(NSResponder)
    /// A text in a native field.
    case text(NSTextView)
    /// A window beside the book, without a text that is being typed.
    case window(NSWindow)
    /// The edits of the book, asked for in this window of it.
    case book(BookDocument, BookWindowController?)
    case nothing

    private var manager: UndoManager? {
        switch self {
        case .text(let text): text.undoManager
        case .window(let window): window.undoManager
        case .page, .book, .nothing: nil
        }
    }
    private func offer(_ step: UndoStep, _ document: BookDocument) -> DocumentCommands.Offer {
        guard document.book?.acceptsEdits == true else { return .init(false) }
        return DocumentCommands.offer(step == .undo ? "undoBook:" : "redoBook:", document.editing.history) ?? .init(false)
    }

    func allows(_ step: UndoStep) -> Bool {
        switch self {
        case .page: true
        case .text, .window: (step == .undo ? manager?.canUndo : manager?.canRedo) ?? false
        case .book(let document, _): offer(step, document).isEnabled
        case .nothing: false
        }
    }
    /// For the menu.
    func title(_ step: UndoStep) -> String {
        switch self {
        case .text, .window: (step == .undo ? manager?.undoMenuItemTitle : manager?.redoMenuItemTitle) ?? step.name
        case .book(let document, _): offer(step, document).title ?? step.name
        case .page, .nothing: step.name
        }
    }

    func perform(_ step: UndoStep, _ sender: Any?, _ ports: AppPorts) {
        // What was typed last is a step of its own.
        if case .text(let text) = self, step == .undo { text.breakUndoCoalescing() }
        guard allows(step) else { return ports.beep() }
        switch self {
        case .page(let responder): if !NSApp.sendAction(step.selector, to: responder, from: sender) { ports.beep() }
        case .text, .window: if step == .undo { manager?.undo() } else { manager?.redo() }
        case .book(let document, let window): BookEditing.$origin.withValue(window?.observation) { if step == .undo { document.undo() } else { document.redo() } }
        case .nothing: break
        }
    }
}

@MainActor
enum UndoRouting {
    /// For the window of a book.
    static func resolve(in window: BookDocumentWindow) -> UndoTarget {
        // Only as the main window: a command sent to a book while another book's window has the keys is for this book.
        // The Book check's panel has no text of its own: there the command stays the book's.
        if window.isMainWindow, let key = NSApp.keyWindow, key !== window, !(key is BookCheckPanel) { return resolve(beside: key) }
        let book = window.windowController as? BookWindowController
        guard let document = book?.document as? BookDocument else { return .nothing }
        if let page = textOnPage(window, book) { return .page(page) }
        // A text view has no `undo:` of its own, the window acts for it.
        if let text = window.firstResponder as? NSTextView { return .text(text) }
        return .book(document, book)
    }

    /// For a window that is none of a book: a sheet, Manage Assets, Settings.
    static func resolve(beside window: NSWindow?) -> UndoTarget {
        guard let window else { return .nothing }
        return (window.firstResponder as? NSTextView).map(UndoTarget.text) ?? .window(window)
    }

    private static func textOnPage(_ window: NSWindow, _ book: BookWindowController?) -> NSResponder? {
        guard let book, book.editorBridge.pageTyping, let browser = book.editorBridge.browser, let focus = window.firstResponder as? NSView, focus.isDescendant(of: browser) else { return nil }
        return focus
    }

    /// nil for a menu item that is neither Undo nor Redo. Gives it its title.
    static func validate(_ item: NSValidatedUserInterfaceItem, _ target: @autoclosure () -> UndoTarget) -> Bool? {
        let step: UndoStep
        switch item.action {
        case #selector(BookDocumentWindow.undoBook(_:)): step = .undo
        case #selector(BookDocumentWindow.redoBook(_:)): step = .redo
        default: return nil
        }
        let target = target()
        (item as? NSMenuItem)?.title = target.title(step)
        return target.allows(step)
    }

    /// Whatever may make Undo or Redo another one, but for the first responder of a book's window, a text on its page, and the history of its book, of which that window is told.
    /// `NSUndoManagerCheckpoint` is none of them: asking `canRedo` posts it, so an answer to it would never end.
    static let changes: [Notification.Name] = [
        NSText.didChangeNotification, NSText.didEndEditingNotification, .NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
        NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification,
    ]
}
