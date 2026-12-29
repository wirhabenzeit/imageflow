import Foundation

/// Something the user or the app should know that the store did or found by itself.
public enum BookNotice: Equatable, Sendable {
    /// This folder is a copy of the book at `original`: it had that book's `bookId`, and is a book of its own now. It starts
    /// without that book's sync, history and approvals.
    case newID(previous: String, original: URL)
    /// `project.json` had the `bookId` `found`, which belongs to another book on this Mac, as after an older version of the
    /// file was brought back. The book goes on under its own.
    case idKept(String, found: String)
    /// `project.json` is older than when the book was last open here, though the folder is the same one: its disk was
    /// restored or is a clone. The state on this Mac may be of a later version.
    case olderBook
    /// A save that was interrupted could not be finished, because these files were changed since. They stay as they are,
    /// and what the save would have written is kept at the URL.
    case saveSetAside(paths: [String], record: URL)
    /// Another program wrote a file while a save replaced it, and its version could not be put back: it is kept there. Also a version that a
    /// save which was cut off, perhaps on another Mac, had moved aside, when the file has other contents now. `path` is `texts` when it is not
    /// known which text it was.
    case kept(path: String, at: URL)
    /// A save that was cut off, perhaps on another Mac, had moved this file aside and not yet put the new one in its place. It is back, as it
    /// was before that save.
    case broughtBack(path: String)
}

/// Whether this folder is a book that this Mac knows cannot be told from the disk, so the user is asked. Until they
/// answer (`BookSession.answer`) the book is open with state of its own, and nothing of the other's is used or removed.
/// The question comes back each time the book is opened.
public struct BookQuestion: Codable, Equatable, Sendable {
    public enum Kind: Codable, Equatable, Sendable {
        /// The folder of the book with this `bookId` cannot be found, because its disk is not connected or cannot tell where
        /// a folder went (exFAT, FAT). Is this that book, moved, or a copy? Until answered: a copy.
        case moved(lastSeen: URL?, diskConnected: Bool)
        /// The book with this `bookId` was here and is gone or in the Trash, and this folder holds something else: a backup
        /// of it, say. Is it that book again, or a separate copy? Until answered: it has the id, but not the state. An
        /// unfinished save in that state is not finished in this folder either way.
        case restored(unfinishedSave: Bool)
        /// This folder is the book, but while it was gone (in the Trash, say) the folder at the URL took its place. Which of
        /// the two is the book? Until answered: the other; this one has its history and approvals, but does not sync.
        case displaced(by: URL)
        /// This folder was the book with this `bookId` when it was last open, and `project.json` has an id now that was never
        /// seen here: another book was put in its place, or another Mac gave the same book another id. Is it still that
        /// book? Until answered: another one.
        case otherID
        /// The `bookId` was never seen on this Mac. The app asks the store it syncs with. If that knows the book, the user is
        /// asked whether this is the same book or a separate copy; if not, the app answers `.same` itself. Until answered: it
        /// has the id, and nothing is allowed or synced.
        case unseen
    }
    public let kind: Kind
    /// The `bookId` this is about: the one the book has after the answer `.same`.
    public let id: String
    /// The folder of that book's state, if there is one, by its name.
    var state: String?
    /// Or the key of that state in the app before this one (`FormerBook`).
    var formerKey: String?

    /// The names in `home.json` are those of the first release.
    private enum CodingKeys: String, CodingKey { case kind, id, state, formerKey = "electronKey" }
}

public enum BookAnswer: Sendable {
    /// It is that book: it takes the id and that book's state (history, approvals, sync).
    case same
    /// It is another book, with a `bookId` of its own.
    case separate
}
