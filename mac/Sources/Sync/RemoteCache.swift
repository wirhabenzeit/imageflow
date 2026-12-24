import Foundation

/// The keys of a book as this Mac last saw them, with the token to ask for what changed since (desktop/sync-key-index.ts).
public struct KeyIndex: Equatable, Sendable {
    public var token: Data
    public var entries: [String: StoreObject]
    public init(token: Data, entries: [String: StoreObject]) { (self.token, self.entries) = (token, entries) }
}
/// A commit as it was read. It is used only while a listing shows the same size and time: one that was deleted and stored again is read again.
public struct CachedCommit: Equatable, Sendable {
    public let object: StoreObject, bytes: Data
    public init(object: StoreObject, bytes: Data) { (self.object, self.bytes) = (object, bytes) }
}

/// What a remote taught this Mac, kept so that a sync asks only for what is new. By the identity of the remote, so another account never shares
/// it. All of it can be lost: what cannot be read counts as missing, and what cannot be written is asked for again.
public protocol RemoteCache: Sendable {
    func keyIndex(remote: String, book: String) async -> KeyIndex?
    /// nil removes it.
    func keep(_ index: KeyIndex?, remote: String, book: String) async
    /// By key.
    func commits(remote: String, book: String) async -> [String: CachedCommit]
    func keep(_ commits: [String: CachedCommit], remote: String, book: String) async
}

public actor MemoryRemoteCache: RemoteCache {
    private struct Place: Hashable { let remote: String, book: String }
    private var indexes: [Place: KeyIndex] = [:], read: [Place: [String: CachedCommit]] = [:]
    public init() {}
    public func keyIndex(remote: String, book: String) -> KeyIndex? { indexes[Place(remote: remote, book: book)] }
    public func keep(_ index: KeyIndex?, remote: String, book: String) { indexes[Place(remote: remote, book: book)] = index }
    public func commits(remote: String, book: String) -> [String: CachedCommit] { read[Place(remote: remote, book: book)] ?? [:] }
    public func keep(_ commits: [String: CachedCommit], remote: String, book: String) { read[Place(remote: remote, book: book)] = commits }
}
