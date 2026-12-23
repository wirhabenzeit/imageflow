import Foundation

/// Undo and Redo of an open book, as its window offers them. The document is given one; which edits it takes back is its own affair.
@MainActor
public protocol DocumentHistory: AnyObject {
    var canUndo: Bool { get }
    var canRedo: Bool { get }
    /// What the next step is called, for the menu ("Move Spread").
    var undoLabel: String? { get }
    var redoLabel: String? { get }
    func undo()
    func redo()
}

/// Which of the menu commands that `NSDocument` answers a book has, by the name of their action.
public enum DocumentCommands {
    /// Of these AppKit would open, copy, replace or lock the folder by itself.
    ///
    /// Lock sets the folder's "Locked" mark, with which every save fails. Versions, Duplicate and Revert replace or copy the whole folder behind the
    /// session's back (Revert ended the app). Save As would do so, too. Duplicate and Revert come back with the session's own.
    public static let refused: Set<String> = [
        "lockDocument:", "unlockDocument:", "browseDocumentVersions:", "duplicateDocument:", "revertDocumentToSaved:", "saveDocumentAs:", "saveDocumentTo:",
        "moveDocumentToUbiquityContainer:", "newDocument:", "printDocument:", "runPageLayout:", "saveDocumentToPDF:", "shareUbiquitousDocument:",
    ]

    public struct Offer: Equatable, Sendable {
        public let isEnabled: Bool
        /// The menu item's title, if it changes.
        public let title: String?
        public init(_ isEnabled: Bool, title: String? = nil) { (self.isEnabled, self.title) = (isEnabled, title) }
    }

    /// nil: AppKit's own answer holds (Rename, Move To and what else there is).
    @MainActor
    public static func offer(_ action: String, _ history: DocumentHistory?) -> Offer? {
        func step(_ name: String, _ can: Bool?, _ label: String?) -> Offer {
            let can = can ?? false
            return Offer(can, title: can && label?.isEmpty == false ? name + " " + label! : name)
        }
        switch action {
        case "undoBook:": return step("Undo", history?.canUndo, history?.undoLabel)
        case "redoBook:": return step("Redo", history?.canRedo, history?.redoLabel)
        // There is always a book to save, though the session does it by itself.
        case "saveDocument:": return Offer(true)
        default: return refused.contains(action) ? Offer(false) : nil
        }
    }
}
