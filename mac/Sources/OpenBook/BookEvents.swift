import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowPageChannel
import Observation

/// What an open book is like, for all windows: whoever shows it reads it when it comes, also late, and again when it is another (Observation). What happens once is an event (`BookEditing.Event`).
@MainActor @Observable
public final class BookStatus {
    /// The newest book that was heard of. Its windows have been told of it (`BookEditing.Event.changed`), and its pages are about to be.
    public internal(set) var number = 0
    /// What Undo and Redo would do now.
    public internal(set) var history = BookHistoryState(undo: nil, redo: nil)
    /// What its live pages call the sheets, by the one that said so last. That is the same for all windows, whichever has the page.
    public private(set) var sheetNames: PageNames?

    /// From whoever has the live page.
    public func take(_ names: PageNames) { sheetNames = names }
}

extension BookEditing {
    /// What happens to an open book. Each is told once to everybody who observes the book (`BookEditing.observe`), or only to whom it is for, in the order in which it happens and at once: a change
    /// before the live pages have it, and nothing to one whose token is cancelled.
    public enum Event {
        /// The app's own controls are about to make this edit; nil for Undo and Redo. Not told of the edits of the page and of agents.
        case willEdit([EditOperation]?)
        /// A book has changed: which sheets may look different (nil: all), and whether the photos, texts and files may be others or elsewhere.
        case changed(number: Int, sheets: Set<String>?, concernsSources: Bool)
        /// The book is drawn anew, and the live pages are told.
        case drawn(ShownDrawing)
        /// An edit was refused, in words for the user. Only the observer that asked for it is told, if it is known (`BookEditing.origin`).
        case refused(String)
        /// A word for the user about something that nobody asked for just now.
        case notice(String)
        /// The template, or what it declares, is another one.
        case templateChanged
    }
}

/// What the book asks of a window that shows it, and waits for. Each is there only if the window has something to do about it; what merely shows the book has none.
@MainActor
public struct BookParticipant {
    /// Ends what is open in its page, so that what was typed is in the book before the next step. If the page keeps it, says why, which the user has been told.
    public var settlePage: (() async -> String?)?
    /// Saves what is typed in its windows of these texts (nil: of all), and throws if one is not saved. `holds`: nothing more is typed in them until `releaseTexts`.
    public var settleTexts: ((_ ids: Set<String>?, _ holds: Bool) async throws -> Void)?
    public var releaseTexts: (() -> Void)?
    /// What the user is in the middle of there. What it reads is observable: a check waits for it to change.
    public var work: (() -> WindowWork)?
    /// Whether something is typed or entered there that is not in the book, and can be put there.
    public var hasInput: (() -> Bool)?
    /// Asks the user whether the book, which is in a format of ImageFlow 1.1, may be converted to be edited. nil if they were not asked, or have not answered.
    public var askConversion: ((BookToConvert) async -> ConversionAnswer?)?

    public init() {}
}

/// One who observes the book.
struct BookObserver {
    let participant: BookParticipant
    let hear: (BookEditing.Event) -> Void
}
