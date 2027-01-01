import Foundation

public enum BookAccess: Sendable { case edit, readOnly }

/// A change made to the book by another program that the session has not taken in.
public struct OutsideChange: Equatable, Sendable, Identifiable {
    public let id: UUID
    /// The files it changed that wait for a decision.
    public let paths: [String]
    /// Why the book as it is on disk cannot be shown, if it cannot: a half-written `project.json`, say. nil for a change
    /// that conflicts with unsaved edits.
    public let problem: BookError?
}

/// What an open book reports without being asked.
public enum BookEvent: Equatable, Sendable {
    /// Another program changed the book and the session took it in, as this revision. Unsaved edits of other files stay.
    case reloaded(BookRevision, paths: [String])
    /// The session keeps its own version until `resolve`; what is on disk stays there.
    case conflict(OutsideChange)
    /// A synced version has put other facts of its pictures into `assets-meta.json`.
    case pictureFacts
    /// Other Macs' copies of these linked texts and parameter files are in `mirror/` now: by key, as `markdown:<id>`.
    case mirror(Set<String>)
    /// A reported conflict is gone: the files came back as they were, or can be read again.
    case conflictEnded
    /// The book folder was renamed or moved, and the session with it.
    case moved(URL)
    /// The folder is gone, or its volume. The session keeps the book in memory, and looks for the folder until it is back.
    case missing
    /// The folder is there again, at the URL.
    case found(URL)
    /// The book was converted to the newest format, or the user has said whether it may be (`BookSession.conversion`).
    case conversion
    /// The folder could not be read. The session keeps the last good book.
    case failed(BookError)
    /// Something a save did by itself; those of the opening are in `openNotices`.
    case notice(BookNotice)
    /// The session could not save by itself. It keeps the edits and tries again (`BookSaving.retries`). Said once, until the reason
    /// is another one or a save has succeeded; a conflict and a missing folder have events of their own.
    case saveFailed(BookError)
}

public struct BookState: Sendable {
    public let snapshot: BookSnapshot
    public let history: BookHistoryState
    /// Which of the session's states this is (`BookUpdate.number`).
    public let number: Int
    public var hasUnsavedEdits: Bool { durability.hasUnsavedEdits }
    public let durability: BookDurability
    public let outsideChange: OutsideChange?
    /// When the book folder was modified, as the session last left or read it.
    public let folderModified: Date?
}

/// What an edit, Undo or Redo left.
public struct BookCommit: Sendable {
    /// The book before and after. Whoever has to know what changed compares the two, also for Undo, Redo and Revert, which the session does without the rules.
    public let before: BookSnapshot
    public let snapshot: BookSnapshot
    /// The documents it changed; empty when the book was that way already, and then the revision is the old one.
    public let paths: [String]
    public let report: EditReport
    /// What Undo and Redo offered right after it.
    public let history: BookHistoryState
    /// Which of the session's states it left (`BookUpdate.number`).
    public let number: Int
    /// What the history of saves calls it once it is on disk (`BookCheckpoint`); nil when it changed neither manifest.
    public let checkpoint: String?
}

/// Who asks for an edit, and whether it is still wanted when the rules have answered.
public struct EditTerms: Sendable {
    /// Asked with what the rules say of the edit, before anything is changed, also when the edit changes nothing. Says who the edit is by; what it throws refuses the edit.
    public var origin: @Sendable (_ report: EditReport) async throws -> BookCheckpoint.Origin
    /// The last word: nothing comes between its return and the commit. What it throws refuses the edit.
    public var mayCommit: @Sendable () throws -> Void
    /// Edits of the same documents with the same run, with none of another between them, are one step of Undo: what is typed is saved many times.
    public var run: String?
    public init(origin: @escaping @Sendable (_ report: EditReport) async throws -> BookCheckpoint.Origin = { _ in .app }, mayCommit: @escaping @Sendable () throws -> Void = {}, run: String? = nil) {
        (self.origin, self.mayCommit, self.run) = (origin, mayCommit, run)
    }
}
