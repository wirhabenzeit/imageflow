import Foundation
import ImageFlowBookCore

/// A store held in memory: for tests, and the reference for what a store has to do.
public actor MemoryStore: SyncStore {
    public enum Kind: Sendable {
        /// The one of desktop/sync-store.ts: it copies, and has no change feed.
        case plain
        /// With what `SyncRemote` meets over iCloud: a change feed and batches, and no copies.
        case likeCloudKit
    }
    private struct Object { let bytes: Data, lastModified: Date, change: Int }

    public nonisolated let features: SyncStoreFeatures
    private var objects: [ExactString: Object] = [:]
    /// The change feed: when each key was last deleted, how many changes there were, and before which one tokens expired.
    private var deletions: [ExactString: Int] = [:], change = 0, oldest = 0
    /// The most bytes and objects that a batch may hold in all, as for the CloudKit store.
    public static let batchLimit = 1024 * 1024, batchCount = 400

    public init(_ kind: Kind = .plain) { features = kind == .plain ? [.copies] : [.changes, .batches] }

    public func putIfAbsent(_ key: String, _ source: StoreSource, sha256: String?, progress: StoreProgress?) async throws -> StorePut {
        try StoreKey.require(key)
        try Task.checkCancellation()
        if objects[ExactString(key)] != nil { return .existed }
        let bytes: Data
        switch source {
        case .bytes(let given): bytes = given
        case .file(let file): bytes = try Data(contentsOf: file)
        }
        // Cancelled while the file was read: nothing is stored.
        try Task.checkCancellation()
        if let sha256, SyncDigest.of(bytes) != sha256 { throw SyncStoreError(.digestMismatch, "An object does not have the SHA-256 it was stored with: \(key)") }
        store(bytes, under: key)
        progress?(bytes.count, bytes.count)
        return .created
    }
    public func get(_ key: String, progress: StoreProgress?) async throws -> Data? {
        try StoreKey.require(key)
        try Task.checkCancellation()
        guard let bytes = objects[ExactString(key)]?.bytes else { return nil }
        progress?(bytes.count, bytes.count)
        return bytes
    }
    public func download(_ key: String, to file: URL, progress: StoreProgress?) async throws -> Bool {
        guard let bytes = try await get(key, progress: nil) else { return false }
        try Task.checkCancellation()
        try bytes.write(to: file, options: .atomic)
        progress?(bytes.count, bytes.count)
        return true
    }
    public func head(_ key: String) async throws -> StoreObject? {
        try Task.checkCancellation()
        return objects[ExactString(try StoreKey.require(key))].map { StoreObject(size: $0.bytes.count, lastModified: $0.lastModified) }
    }
    public func list(_ prefix: String) async throws -> [StoreEntry] {
        try StoreKey.requirePrefix(prefix)
        try Task.checkCancellation()
        return entries { StoreKey.has($0, prefix: prefix) }
    }
    public func listPrefixes(_ prefix: String) async throws -> [String] {
        let children = try await list(prefix).compactMap { StoreKey.child(of: prefix, for: $0.key) }
        return Set(children.map { ExactString($0) }).map(\.text).sorted(by: StoreKey.precedes)
    }
    public func delete(_ keys: [String]) async throws {
        for key in keys { try StoreKey.require(key) }
        try Task.checkCancellation()
        for key in keys where objects.removeValue(forKey: ExactString(key)) != nil {
            change += 1
            deletions[ExactString(key)] = change
        }
    }

    public func putAllIfAbsent(_ batch: [StoreBatchObject]) async throws -> StoreBatchPut {
        guard features.contains(.batches) else { throw SyncStoreError(.unsupported) }
        for object in batch { try StoreKey.require(object.key) }
        try Task.checkCancellation()
        // One request is for one book, and names each key once.
        guard let book = batch.first.flatMap({ Self.book(of: $0.key) }), batch.allSatisfy({ Self.book(of: $0.key) == book }),
              Set(batch.map { ExactString($0.key) }).count == batch.count, batch.count <= Self.batchCount, batch.reduce(0, { $0 + $1.bytes.count }) <= Self.batchLimit else { return .declined }
        if batch.contains(where: { objects[ExactString($0.key)] != nil }) { return .existed }
        for object in batch { store(object.bytes, under: object.key) }
        return .created
    }
    public func copy(_ source: String, to target: String, sha256: String?) async throws -> Bool {
        guard features.contains(.copies) else { throw SyncStoreError(.unsupported) }
        try StoreKey.require(source)
        try StoreKey.require(target)
        try Task.checkCancellation()
        guard let object = objects[ExactString(source)], sha256.map({ SyncDigest.of(object.bytes) == $0 }) ?? true else { return false }
        store(object.bytes, under: target)
        return true
    }
    public func changes(book: String, since token: Data?) async throws -> StoreChanges? {
        guard features.contains(.changes) else { throw SyncStoreError(.unsupported) }
        try Task.checkCancellation()
        var since = 0
        if let token {
            guard let number = Int(String(decoding: token, as: UTF8.self)), number >= oldest else { throw SyncStoreError(.changeTokenExpired) }
            since = number
        }
        func isOfBook(_ key: String) -> Bool { Self.book(of: key) == book }
        guard objects.keys.contains(where: { isOfBook($0.text) }) else { return nil }
        let deleted = deletions.filter { key, at in at > since && objects[key] == nil && isOfBook(key.text) }.map(\.key.text)
        return StoreChanges(changed: entries { isOfBook($0) && (objects[ExactString($0)]?.change ?? 0) > since },
                            deleted: token == nil ? [] : deleted.sorted(by: StoreKey.precedes), token: Data(String(change).utf8))
    }

    /// The feed no longer accepts the tokens it gave so far, as iCloud's does after some time.
    public func expireTokens() {
        change += 1
        oldest = change
    }
    /// Every object goes, as when the user empties iCloud in System Settings.
    public func removeAll() { (objects, deletions) = ([:], [:]) }

    private func store(_ bytes: Data, under key: String) {
        change += 1
        objects[ExactString(key)] = Object(bytes: bytes, lastModified: Date(), change: change)
    }
    private func entries(where isWanted: (String) -> Bool) -> [StoreEntry] {
        objects.filter { isWanted($0.key.text) }.map { StoreEntry(key: $0.key.text, size: $0.value.bytes.count, lastModified: $0.value.lastModified) }
            .sorted { StoreKey.precedes($0.key, $1.key) }
    }
    /// The book whose change feed has a key: none for its tombstone, which outlives the book.
    private static func book(of key: String) -> String? {
        let parts = key.split(separator: "/", maxSplits: 2)
        return parts.count == 3 && parts[0] == "books" && parts[2] != "deleted.json" ? String(parts[1]) : nil
    }
}
