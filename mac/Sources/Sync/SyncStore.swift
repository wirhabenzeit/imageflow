import CryptoKit
import Foundation

/// The object store that sync is built on (docs/decisions/0012-sync-backend-and-library.md, section 2): `SyncStore` of
/// desktop/sync-store.ts. `SyncRemote` does everything sync needs with these few operations, so a transport is only this.
///
/// Keys are paths with `/` (`StoreKey`); a prefix is the start of a key and not a folder. mac/Tests/SyncTests/StoreConformance.swift
/// is the contract as tests, and every store has to pass it.
///
/// A call is stopped by cancelling its task. It then throws `CancellationError` and leaves no file, no temporary file, and no
/// part of an object. An object may be there whole all the same: iCloud can have stored it and hear of the cancellation
/// before it has answered. So whoever has to know asks again, or stores the same again.
///
/// That an object is missing, or there already, is an answer and not an error. What is an error is a `SyncStoreError`.
public protocol SyncStore: Sendable {
    /// What this store can do besides what every store does. The operations of the others throw `unsupported`.
    var features: SyncStoreFeatures { get }

    /// Stores an object unless the key exists; never replaces one.
    ///
    /// `sha256` (lower-case hex) is what the bytes have to have: the store checks what it stores, not what the file holds
    /// before or after, and with other bytes throws `digestMismatch` and stores nothing.
    func putIfAbsent(_ key: String, _ source: StoreSource, sha256: String?, progress: StoreProgress?) async throws -> StorePut
    /// A whole object in memory, or nil when the store does not have it. For small objects.
    func get(_ key: String, progress: StoreProgress?) async throws -> Data?
    /// Writes an object to `file`, replacing it whole (never a partial file there); false when the store does not have it.
    func download(_ key: String, to file: URL, progress: StoreProgress?) async throws -> Bool
    /// Size and time of an object, or nil when the store does not have it.
    func head(_ key: String) async throws -> StoreObject?
    /// Every object whose key starts with `prefix`, in the order of the keys. A store that lists in pages reads them all:
    /// part of a listing would read as commits that are not there.
    func list(_ prefix: String) async throws -> [StoreEntry]
    /// The immediate child prefixes of `prefix` that hold an object, sorted: `books/` gives `books/<bookId>/` for every
    /// book, without listing its objects.
    func listPrefixes(_ prefix: String) async throws -> [String]
    /// Deletes objects. Keys the store does not have are ignored.
    func delete(_ keys: [String]) async throws

    /// `.batches`: stores small objects in one request, all or none.
    func putAllIfAbsent(_ objects: [StoreBatchObject]) async throws -> StoreBatchPut
    /// `.copies`: copies an object inside the store without transferring it, replacing `target`; false when `source` is not there, or its bytes
    /// are others than `sha256` says: the caller then stores the right ones.
    func copy(_ source: String, to target: String, sha256: String?) async throws -> Bool
    /// `.changes`: what changed in a book since `token`, or without one everything it has. It leaves out the book's
    /// tombstone (`deleted.json`), which is asked for on its own. nil when the store holds nothing for the book. Throws
    /// `changeTokenExpired` when the token is no longer accepted; the caller then starts over without one.
    func changes(book: String, since token: Data?) async throws -> StoreChanges?
    /// `.notifications`: asks the store to tell this Mac when anything changes.
    func subscribe() async throws
}

public struct SyncStoreFeatures: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let batches = Self(rawValue: 1), copies = Self(rawValue: 2), changes = Self(rawValue: 4), notifications = Self(rawValue: 8)
}

public extension SyncStore {
    var features: SyncStoreFeatures { [] }
    func putAllIfAbsent(_ objects: [StoreBatchObject]) async throws -> StoreBatchPut { throw SyncStoreError(.unsupported) }
    func copy(_ source: String, to target: String, sha256: String?) async throws -> Bool { throw SyncStoreError(.unsupported) }
    func copy(_ source: String, to target: String) async throws -> Bool { try await copy(source, to: target, sha256: nil) }
    func changes(book: String, since token: Data?) async throws -> StoreChanges? { throw SyncStoreError(.unsupported) }
    func subscribe() async throws { throw SyncStoreError(.unsupported) }

    @discardableResult func putIfAbsent(_ key: String, _ source: StoreSource, sha256: String? = nil) async throws -> StorePut {
        try await putIfAbsent(key, source, sha256: sha256, progress: nil)
    }
    func get(_ key: String) async throws -> Data? { try await get(key, progress: nil) }
    func download(_ key: String, to file: URL) async throws -> Bool { try await download(key, to: file, progress: nil) }
}

public enum StoreSource: Sendable {
    case bytes(Data)
    case file(URL)
}

public enum StorePut: Equatable, Sendable { case created, existed }

public struct StoreBatchObject: Equatable, Sendable {
    public let key: String, bytes: Data
    public init(key: String, bytes: Data) { (self.key, self.bytes) = (key, bytes) }
}

public enum StoreBatchPut: Equatable, Sendable {
    case created
    /// One of the keys existed, so none was stored.
    case existed
    /// This store does not store these together (keys in different books, too many or too large). Nothing was stored.
    case declined
}

public struct StoreObject: Equatable, Sendable {
    public let size: Int
    /// When the object was stored, not how old the file is that it came from.
    public let lastModified: Date
    public init(size: Int, lastModified: Date) { (self.size, self.lastModified) = (size, lastModified) }
}

public struct StoreEntry: Equatable, Sendable {
    public let key: String, size: Int, lastModified: Date
    public init(key: String, size: Int, lastModified: Date) { (self.key, self.size, self.lastModified) = (key, size, lastModified) }
}

/// Objects added or replaced, keys removed, and the token to ask with next.
public struct StoreChanges: Equatable, Sendable {
    public let changed: [StoreEntry], deleted: [String], token: Data
    public init(changed: [StoreEntry], deleted: [String], token: Data) { (self.changed, self.deleted, self.token) = (changed, deleted, token) }
}

/// Bytes transferred so far and, when known, the size of the object. Called at least once, when a transfer is done.
public typealias StoreProgress = @Sendable (_ transferred: Int, _ total: Int?) -> Void

/// Why a store did not do what it was asked. The message is for the status bar and never holds a secret.
public struct SyncStoreError: Error, Equatable, LocalizedError {
    public enum Kind: Equatable, Sendable {
        /// This Mac is offline.
        case offline
        /// The store cannot be used now, for another reason than this Mac's network.
        case unavailable
        /// The user has to sign in (signed out of iCloud).
        case signIn
        /// Another account is signed in than the one this sync began with, so nothing more may be written.
        case accountChanged
        /// No room for what was put. An ordinary state: a push leaves originals that do not fit for later.
        case full
        /// The caller lists the book in full once, without a token.
        case changeTokenExpired
        /// The bytes do not have the SHA-256 they were to be stored with. Nothing was stored.
        case digestMismatch
        case invalidKey, invalidPrefix
        /// An operation that the store's `features` do not name.
        case unsupported
        /// Anything else the store answered, by its own name for it.
        case failed(code: String)
    }
    public let kind: Kind, message: String
    /// Seconds the store asks to wait before trying again.
    public let retryAfter: TimeInterval?

    public init(_ kind: Kind, _ message: String? = nil, retryAfter: TimeInterval? = nil) {
        (self.kind, self.message, self.retryAfter) = (kind, message ?? kind.message, retryAfter)
    }
    public var errorDescription: String? { message }
    /// The store could not be used, as opposed to one that answered: worth trying again once that is over.
    public var isAccess: Bool { [.offline, .unavailable, .signIn, .accountChanged].contains(kind) }
}

private extension SyncStoreError.Kind {
    var message: String {
        switch self {
        case .offline: return "This Mac is offline."
        case .unavailable: return "The sync storage is not available at the moment. Sync again later."
        case .signIn: return "Sign in to sync."
        case .accountChanged: return "The account changed during the sync. Sync again."
        case .full: return "The sync storage is full."
        case .changeTokenExpired: return "The sync store no longer accepts this change token."
        case .digestMismatch: return "An object does not have the SHA-256 it was stored with."
        case .invalidKey: return "Not a sync store key."
        case .invalidPrefix: return "Not a sync store prefix."
        case .unsupported: return "This sync store cannot do that."
        case .failed(let code): return "The sync store reported an error (\(code))."
        }
    }
}

/// The rules for keys, the same for every store.
public enum StoreKey {
    /// Parts between `/` that are not empty and not hidden (`.`, `..`, `.name`), without `\`; at most 1024 characters.
    public static func isValid(_ key: String) -> Bool {
        key.utf16.count <= 1024 && key.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).allSatisfy { part in
            part.first.map { $0 != UInt8(ascii: ".") } ?? false && !part.contains { $0 == UInt8(ascii: "\\") || $0 == 0 }
        }
    }
    @discardableResult public static func require(_ key: String) throws -> String {
        guard isValid(key) else { throw SyncStoreError(.invalidKey, "Not a sync store key: \(key)") }
        return key
    }
    /// The start of a key: empty, or a key that may end in `/`.
    @discardableResult public static func requirePrefix(_ prefix: String) throws -> String {
        let key = prefix.utf8.last == UInt8(ascii: "/") ? String(prefix.dropLast()) : prefix
        guard prefix.isEmpty || isValid(key) else { throw SyncStoreError(.invalidPrefix, "Not a sync store prefix: \(prefix)") }
        return prefix
    }
    /// The child prefix of `prefix` that `key` lies under, or nil when it is an object directly at `prefix`.
    public static func child(of prefix: String, for key: String) -> String? {
        let bytes = key.utf8
        guard let end = bytes.dropFirst(prefix.utf8.count).firstIndex(of: UInt8(ascii: "/")) else { return nil }
        return String(key[...end])
    }
    public static func has(_ key: String, prefix: String) -> Bool { key.utf8.starts(with: prefix.utf8) }
    /// The order of listings: JavaScript's, by UTF-16 code units.
    public static func precedes(_ a: String, _ b: String) -> Bool { a.utf16.lexicographicallyPrecedes(b.utf16) }
}

/// SHA-256 in lower-case hex, as keys and records have it.
public enum SyncDigest {
    public static func of(_ bytes: Data) -> String { hex(SHA256.hash(data: bytes)) }
    /// Read in pieces. Stops when the task is cancelled.
    public static func of(file: URL) async throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let piece = try autoreleasepool(invoking: { try handle.read(upToCount: 1 << 20) }), !piece.isEmpty {
            try Task.checkCancellation()
            hash.update(data: piece)
        }
        return hex(hash.finalize())
    }
    public static func isValid(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
    private static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }
}
