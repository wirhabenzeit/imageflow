import Foundation

/// Why something could not be done with what a remote holds. What the store itself could not do is a `SyncStoreError`.
public enum SyncRemoteError: Error, Equatable, LocalizedError {
    /// A record that a newer ImageFlow wrote. Sync stops: skipping it would hide commits and make this app push a fork.
    case newerFormat
    /// The book was deleted from sync, so nothing is stored for it.
    case bookDeleted
    /// Delete from Sync failed. Unless it `started`, nothing was deleted and the book syncs as before; else deleting again finishes it.
    case deletionFailed(started: Bool, reason: String)
    /// Only what is left of a book deleted from sync is removed whole.
    case notDeleted
    /// Another commit has this ID.
    case differentCommit
    case invalidCommit
    /// The bytes of a blob are not the ones its key or record names. For a store that is whole this does not happen.
    case damaged(key: String)
    /// A proxy is named by its original, so whoever reads or stores one has to say its own SHA-256.
    case digestNeeded(key: String)
    case unreadableIdentity
    case notSweepable(key: String)
    case invalidKey(String)

    public var errorDescription: String? {
        switch self {
        case .newerFormat: return "This book was synced by a newer version of ImageFlow. Update ImageFlow to sync it. The book was not changed."
        case .bookDeleted: return "This book was deleted from sync on another Mac, so it was not synced. Keep it on this Mac only, or sync it again as a new book."
        case .deletionFailed(let started, let reason):
            return (started ? "The book was not fully deleted from sync. Delete it from sync again to finish. " : "Nothing was deleted: the book could not be deleted from sync. ") + reason
        case .notDeleted: return "Only what is left of a book deleted from sync is removed whole."
        case .differentCommit: return "A different commit with this ID exists."
        case .invalidCommit: return "This is not a commit that can be synced."
        case .damaged(let key): return "A synced file does not have the content it should have: \(key)"
        case .digestNeeded(let key): return "The SHA-256 of a preview has to be given with it: \(key)"
        case .unreadableIdentity: return "The identity of the sync remote (\(RemoteKey.identity)) cannot be read."
        case .notSweepable(let key): return "Clean Up deletes only originals, previews and covers: \(key)"
        case .invalidKey(let message): return message
        }
    }
}
