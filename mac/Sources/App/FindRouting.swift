import AppKit
import ImageFlowUI

/// What Edit › Find › Find… is about now. A text with a search of its own, as the one in the text editor's window, is searched as everywhere on a Mac. In the window of a book it is otherwise
/// the search of the assets: the fields beside the canvas have none, so there ⌘F is what a click into the search field is, and ends the typing as that does. A text that is being typed on the
/// page keeps the keys: nothing is offered until it is done.
@MainActor
enum FindRouting {
    enum Target {
        /// Whoever has the keys answers AppKit's own command.
        case text(NSResponder)
        case assets(BookWindowController)
        case nothing
    }

    /// `window`: the one that AppKit has come to. It asks that of the book also for a panel beside it, and for a sheet on it.
    static func resolve(in window: NSWindow?) -> Target {
        let key = NSApp.keyWindow
        guard let book = window as? BookDocumentWindow, let controller = book.windowController as? BookWindowController else { return text(in: window) }
        guard key == nil || key === book || key is BookCheckPanel else { return text(in: key) }
        if let text = book.firstResponder as? NSTextView, !text.isFieldEditor, text.usesFindBar || text.usesFindPanel { return .text(text) }
        // A question on the window comes first, and a presentation is over it.
        if book.attachedSheet != nil || controller.presentationHasKeys || controller.editorBridge.pageTyping { return .nothing }
        return .assets(controller)
    }
    private static func text(in window: NSWindow?) -> Target {
        window?.firstResponder?.target(of: standard).map(Target.text) ?? .nothing
    }
    private static let standard = #selector(NSResponder.performTextFinderAction(_:))

    /// nil for a menu item that is another command.
    static func validate(_ item: NSValidatedUserInterfaceItem, in window: NSWindow?) -> Bool? {
        guard item.action == #selector(BookDocumentWindow.findInWindow(_:)) else { return nil }
        switch resolve(in: window) {
        case .assets: return true
        case .nothing: return false
        case .text(let responder):
            // It knows its own command only.
            let item = command()
            return (responder as? NSMenuItemValidation)?.validateMenuItem(item) ?? (responder as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? true
        }
    }
    /// False if there is nothing to search.
    static func perform(in window: NSWindow?) -> Bool {
        switch resolve(in: window) {
        case .assets(let book): book.searchAssets()
        case .text(let responder): return NSApp.sendAction(standard, to: responder, from: command())
        case .nothing: return false
        }
        return true
    }
    /// AppKit reads from the sender what is to be done.
    private static func command() -> NSMenuItem {
        let item = NSMenuItem(title: "Find…", action: standard, keyEquivalent: "")
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        return item
    }
}

private extension NSResponder {
    func target(of action: Selector) -> NSResponder? { responds(to: action) ? self : nextResponder?.target(of: action) }
}

extension BookWindowController {
    /// The search of the assets has the keys, in the panel as it is with its header.
    func searchAssets() {
        // From the panel of the Book check.
        if NSApp.isActive, !bookWindow.isKeyWindow { bookWindow.makeKeyAndOrderFront(nil) }
        if assetsPane.mode != .expanded { assetsPane.set(.expanded, animated: true) }
        assetStrip.focusSearch()
    }
}
