import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// What came of one sync of a book.
public struct SyncOutcome: Sendable {
    public enum Result: Sendable {
        /// The remote and this Mac have the same book, as far as it was saved when the sync began.
        case inSync
        /// Both have changes that one merge cannot join by itself, or that only the user may join. Nothing was changed. `resolve` or `keepBoth` goes on.
        case diverged(SyncDivergence)
        /// Deleted from sync on another Mac. The book here stays, and is not sent.
        case deleted(at: String)
        /// The remote does not have the version that this Mac last synced, or one that lies between two it has: another Mac's files are still arriving, or it was put back
        /// from a backup. Nothing is sent, which would begin a second history.
        case remoteBehind
        /// Another Mac has converted the book to the newest format, and this one has changes in the older format that are on no other. The user is asked before this book is converted, too
        /// (`BookSession.bookToConvert`); until then nothing was written, here or on the remote. After `BookSession.convert` a sync goes on.
        case convertedElsewhere
        /// It has to be settled first which book this is (`BookSession.answer`).
        case question(BookQuestion)
        /// A synced version is only partly in place, and why. The session goes on trying; the next sync, too.
        case stuck(BookError)
        /// The book does not sync on this Mac: it never did, was stopped, or synced with another remote, and `start` was not called.
        case off(SyncOff)
    }
    public enum SyncOff: Sendable { case neverStarted, stopped, otherRemote }

    public internal(set) var result = Result.inSync
    /// The commits this sync took in and those it sent, in their order.
    public internal(set) var pulled: [String] = [], pushed: [String] = []
    /// The conflicts that were settled with the choices given to `resolve`, each with the side it was settled with.
    public internal(set) var settled: [MergeConflict] = []
    /// The files of the book that pulls and merges have changed.
    public internal(set) var changed: Set<String> = []
    /// The versions that were kept beside the book: this Mac's, and those of the remote that could not be joined.
    public internal(set) var conflictCopies: [URL] = []
    /// Of the copies of other Macs' versions: the photos, by ID, whose originals had not arrived on the remote. The copies do not sync, so they never get them; the Mac
    /// that sent the version still has them.
    public internal(set) var missingInCopies: [URL: [String]] = [:]
    /// Originals of this book that are not on the remote yet though this Mac has them, and previews of the version that this Mac could not get. The next sync tries again.
    public internal(set) var originalsLeft = 0, previewsLeft = 0
    /// Copies of linked texts and files that other Macs have read last, and that this Mac could not get. The next sync tries again.
    public internal(set) var copiesLeft = 0
    /// The photos whose original another Mac has replaced, and that have the new one in `photos/` now.
    public internal(set) var replacedOriginals: [String] = []
    /// Why, for the last of these.
    public internal(set) var leftError: (any Error)?
    public var leftBecause: String? { leftError?.localizedDescription }
}

/// Two versions of a book that this Mac does not join by itself, for the user or an agent to decide.
public struct SyncDivergence: Sendable, Identifiable {
    public enum Reason: Sendable {
        /// Both changed the same. `winner` of each is the side that `resolve` would take without a choice.
        case conflicts([MergeConflict])
        /// Nothing tells what this Mac changed: a pull was given up here, or the book was never synced here. Only `keepBoth` goes on.
        case noCommonVersion
        /// What came of a merge would be no book. Only `keepBoth` goes on.
        case notMergeable(String)
    }
    public struct Version: Sendable, Identifiable {
        /// Of the commit.
        public let id: String
        public let title: String, savedAt: Date?
        /// The Mac that sent it, if that can be told. A commit does not say: it is known only when the version has originals that are new.
        public let mac: String?
        /// Its portable project.json and photos.json, and the facts of its photos by ID, for what only this version has a name for; empty where they are not known.
        public internal(set) var project = Data(), photos = Data(), facts = Data()
    }
    /// Names what was compared: with it `resolve` and `keepBoth` act on nothing else.
    public let id: String
    public let title: String
    public let reason: Reason
    /// On the remote; more than one when Macs pushed at the same time. The latest is the last.
    public let versions: [Version]
    /// This Mac, and when its version was last saved.
    public let mac: String?, savedAt: Date?
    /// The facts of the photos of this Mac's version, by ID.
    public internal(set) var facts = Data()
    /// When the version was sent that both began with.
    public let commonVersionAt: Date?
    /// Whole files or overlapping texts are among the conflicts, or a text or file of this Mac may leave the book, so a copy of this Mac's version is worth keeping.
    public internal(set) var suggestsCopy: Bool

    public var conflicts: [MergeConflict] { if case .conflicts(let all) = reason { return all }; return [] }
}

/// What keeps the engine from syncing a book, beside the errors of the store (`SyncStoreError`), of what is on the remote (`SyncRemoteError`, `SyncFormatError`), of a
/// snapshot (`SnapshotRefused`) and of the book (`BookError`). Nothing of the book was changed, and no commit was sent.
public enum SyncEngineError: Error, Equatable, LocalizedError {
    /// It was edited or sent elsewhere again each time. Trying later helps.
    case neverAtRest
    /// The version cannot be put in place on this Mac.
    case refused(SyncRefusal)
    /// `keepBoth` for a book with several versions on the remote needs the one to go on with.
    case versionNeeded
    /// No file of the template is left, and the version last synced has some. Sent like this, they would go on every Mac.
    case templateMissing
    /// The conflict copy at the URL does not hold what the book does, though nobody edited it. It is left there.
    case copyDiffers(URL)
    /// Asked for originals of a book that never synced on this Mac, or syncs with another remote.
    case notSynced
    /// A new history cannot begin with a book that a sync left partly updated.
    case halfUpdated
    /// The remote has something that is not on this Mac, and that the user was not told of before they said to delete it.
    case warningOutdated
    /// The user had something open in the book for longer than `SyncEngine.Options.patience`. Nothing was changed in the book, though its own edits may be on the remote by then; trying again when it is closed helps.
    case heldBack

    public var errorDescription: String? {
        switch self {
        case .neverAtRest: return "The book changed during sync. Sync again."
        case .refused(.cannotHold(let paths)): return "The synced version has files that this Mac cannot hold (\(paths.joined(separator: ", "))). The book was not changed."
        case .refused: return "The synced version could not be put in place. The book was not changed."
        case .copyDiffers(let copy): return "The copy “\(copy.lastPathComponent)” did not hold the same as the version it was made of, and was removed. The book was not changed."
        case .templateMissing: return "The book’s template folder is missing or empty. Put it back, and sync again. Nothing was sent."
        case .halfUpdated: return "The last sync of this book could not be finished, so it may be only partly updated. Switch back to the storage it last synced with, and sync it there first."
        case .heldBack: return "A version from another Mac waits until you have finished what is open in this book."
        case .warningOutdated: return "Another Mac has synced this book meanwhile. Nothing was deleted."
        case .notSynced: return "This book does not sync here."
        case .versionNeeded: return "There are several versions of this book. Choose the one to go on with."
        }
    }
}

/// What the engine asks of the pictures of a book, which it never reads itself: of files the app knows what they are, and of a library's photos what they show.
public protocol SyncPictures: Sendable {
    /// As they are now, not as they were when the app last looked: marks set right before a sync go up with it.
    func here() async -> SyncPicturesHere
    /// The preview of an original, by the original's digest; nil when this Mac has none.
    func preview(of digest: String) async -> SyncPreview?
    func keep(_ preview: SyncPreview, of digest: String) async
    /// Those of these originals that this Mac has no preview of, nor the original itself.
    func withoutPreview(_ digests: Set<String>) async -> Set<String>
    /// Those of these linked texts and files (`markdown:<id>`, with the path the book has) whose original this Mac has looked for and cannot read: it needs another Mac's copy of them.
    /// Never one that was not looked for yet: what is then read of it here would count as later than the copy that was taken.
    func unreadable(_ linked: [String: String]) async -> Set<String>
}
public struct SyncPreview: Equatable, Sendable {
    public let bytes: Data, type: PreviewType
    public init(bytes: Data, type: PreviewType) { (self.bytes, self.type) = (bytes, type) }
}
public struct SyncPicturesHere: Sendable {
    public struct File: Equatable, Sendable {
        public let digest: String, url: URL
        public init(digest: String, url: URL) { (self.digest, self.url) = (digest, url) }
    }
    /// The originals this Mac can read, by photo, with their SHA-256.
    public var files: [String: File] = [:]
    /// Of photos in a library that has answered, and whose fact in the book is of what it shows: the SHA-256 of the key of their content (`PictureRevisions.contentKey`).
    public var keys: [String: String] = [:]
    /// Of photos in a library that has answered.
    public var marks: [String: PhotoMarks] = [:]
    /// The cover of the book as it is, as a JPEG of at most `SyncRemote.maximumCoverSize`; nil when there is none, or it was edited since. It is never waited for: a sync after it
    /// was made sends it.
    public var cover: Data?
    public init() {}
}

/// How the sync of a book stands, for the app to show.
public struct SyncStatus: Sendable {
    public internal(set) var isRunning = false
    /// While originals go up, also after `isRunning`: a sync of the next edit does not wait for them.
    public internal(set) var originals: SyncProgress?
    /// Of the last sync that ended without an error, also when a later one failed.
    public internal(set) var outcome: SyncOutcome?
    /// Of the last sync, and nil once one ends without.
    public internal(set) var error: (any Error)?
    /// Newer versions of ImageFlow write to this remote: no sync goes on before an update.
    public var needsUpdate: Bool { error as? SyncRemoteError == .newerFormat || error as? SyncFormatError == .newer }
}

/// What can be done about a book that `BookSession.open` refuses because a sync of it was cut off.
public enum SyncRepair: Equatable, Sendable {
    /// Open it with `finishingSyncHere`, after the user has said that they moved the book here from the place at the URL.
    case finishHere(from: URL)
    /// `SyncEngine.fetchLostFiles`, then open it again.
    case fetchLostFiles
    /// Open it again, once this is out of the way.
    case tryAgain(BookError)
    /// `BookSession.copyUnfinished`: the last resort.
    case copyUnfinished

    /// The best first; empty for an error that is about something else.
    public static func after(_ error: any Error) -> [SyncRepair] {
        switch error as? BookError {
        case .unfinishedSyncElsewhere(let place): return [.finishHere(from: place), .copyUnfinished]
        case .unfinishedSync: return [.fetchLostFiles, .copyUnfinished]
        case .syncStuck(let cause): return [.tryAgain(cause), .copyUnfinished]
        default: return []
        }
    }
}
