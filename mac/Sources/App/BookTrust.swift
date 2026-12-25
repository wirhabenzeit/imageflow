import AppKit

/// The question when a book's template declares sites it may not reach yet (ADR 0006), which `BookSites` asks, or the document service for a book of its own, worded
/// as the Electron app words it, shown as a sheet on the book window. The book is already open without those sites; the
/// answer goes back to who asked when the user chooses, and only "Trust This Book" lets the template reach them.
@MainActor
final class BookTrustQuestion {
    static let message = "Trust this book’s template?"
    static let trustButton = "Trust This Book"
    static let declineButton = "Not Now"

    static func detail(_ origins: [String]) -> String {
        "Its template contains code that loads maps or data from:\n" + origins.joined(separator: "\n")
            + "\n\nTrust only books you made or got from someone you trust. A trusted book does not ask again, even when its template changes."
    }

    private final class Pending {
        let alert: NSAlert
        let origins: [String]
        var continuation: CheckedContinuation<Bool, Never>?
        init(alert: NSAlert, origins: [String]) { self.alert = alert; self.origins = origins }
        func finish(_ trusted: Bool) {
            continuation?.resume(returning: trusted)
            continuation = nil
        }
    }

    private var pending: Pending?

    /// The origins the sheet on show asks about, or nil while there is none.
    var origins: [String]? { pending?.origins }
    var alert: NSAlert? { pending?.alert }

    /// Shows the sheet and waits for the user's choice. A question already on show is dismissed first, as not trusted.
    func ask(_ origins: [String], in window: NSWindow) async -> Bool {
        dismiss()
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = Self.message
        alert.informativeText = Self.detail(origins)
        // A Return that was meant for the book must not trust it.
        alert.addButton(withTitle: Self.trustButton).keyEquivalent = ""
        alert.addButton(withTitle: Self.declineButton).keyEquivalent = "\r"
        let question = Pending(alert: alert, origins: origins)
        pending = question
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            question.continuation = continuation
            alert.beginSheetModal(for: window) { [weak self] response in
                question.finish(response == .alertFirstButtonReturn)
                if self?.pending === question { self?.pending = nil }
            }
        }
    }

    /// Takes the sheet down as not trusted: the window is closing, or the service that asked is gone.
    func dismiss() {
        guard let question = pending else { return }
        pending = nil
        question.finish(false)
        question.alert.window.sheetParent?.endSheet(question.alert.window)
    }

    /// Chooses a button as a click would (the test control).
    func choose(trust: Bool) {
        guard let alert = pending?.alert, let parent = alert.window.sheetParent else { return }
        parent.endSheet(alert.window, returnCode: trust ? .alertFirstButtonReturn : .alertSecondButtonReturn)
    }
}
