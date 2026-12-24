import Foundation

/// Why what a remote holds of a book cannot be taken. Nothing is ever written after one of these.
public enum SyncFormatError: Error, Equatable, LocalizedError {
    /// A newer version of ImageFlow wrote it (`NewerSyncFormatError`): a higher version, or fields this one does not know.
    /// It is never skipped, which would hide a commit and make this Mac push a fork.
    case newer
    /// The bytes are not those their name says, or no whole JSON: they have not all arrived.
    case incomplete
    /// Whole, but not a snapshot this version understands.
    case unreadable
    /// The book it holds is not the one its commit names.
    case notItsCommit

    public var errorDescription: String? {
        switch self {
        case .newer: return "This book was synced by a newer version of ImageFlow. Update ImageFlow to sync it. The book was not changed."
        case .incomplete: return "Remote still syncing: a snapshot of this book is incomplete. The book was not changed. Sync again once the remote has caught up."
        case .unreadable: return "A snapshot of this book on the remote cannot be read. The book was not changed."
        case .notItsCommit: return "A snapshot of this book on the remote does not match its commit. The book was not changed."
        }
    }
}

/// Why no snapshot is made of a book as it is on this Mac.
public enum SnapshotRefused: Error, Equatable, LocalizedError {
    /// Files the book consists of that could not be read, or that nobody tried to read. A snapshot without them would say
    /// that they are gone.
    case unreadable([String])
    /// Texts and files the book refers to that are not here, while the snapshot before has them.
    case missing([String])
    /// The snapshot would not give this book back: a mistake in how it is made.
    case notReadBack

    public var errorDescription: String? {
        func named(_ paths: [String]) -> String {
            let name = "“" + (paths.first?.split(separator: "/").last.map(String.init) ?? "") + "”"
            return paths.count > 1 ? "\(name) and \(paths.count - 1) more" : name
        }
        switch self {
        case .unreadable(let paths): return "\(named(paths)) of this book cannot be read. Nothing was sent."
        case .missing(let paths):
            let it = paths.count > 1 ? "them" : "it"
            return "\(named(paths)) of this book \(paths.count > 1 ? "are" : "is") missing on this Mac. Put \(it) back, or remove \(it) from the book, then sync again. Nothing was sent."
        case .notReadBack: return "ImageFlow made a snapshot of this book that does not match its own commit, and did not send it. Nothing was changed on the remote."
        }
    }
}
