import Foundation
import ImageFlowBookCore

/// The storage that books sync through, over any `SyncStore`: `StoreRemote` of desktop/sync-remote.ts, with the layout of
/// docs/decisions/0012-sync-backend-and-library.md, section 4. Commits and blobs are immutable, each book under its own prefix, and the heads are
/// derived from the commits (`tips`), so two Macs that push at once make two tips instead of a torn head file.
///
/// Every call can be cancelled by its task, with one exception: a request that sends a commit is waited for once it was sent. A commit that landed
/// without this Mac knowing would come back as a second tip beside its next push.
public actor SyncRemote {
    /// For what is not about books (the template library), which has to call `beforeCommit` as well before it writes.
    public nonisolated let store: any SyncStore
    /// Refuses a commit by throwing. The iCloud remote checks here that the account is still the one the sync began with
    /// (`SyncStoreError.Kind.accountChanged`).
    public nonisolated let beforeCommit: @Sendable () async throws -> Void
    private let cache: any RemoteCache

    /// The identity last read.
    public private(set) var knownIdentity: String?
    /// Books this remote deleted: it stores nothing more for them, so nothing under way puts their prefix (a zone in iCloud) back.
    private var deleted: Set<String> = []
    /// Commits this remote stored, by key, until a listing takes them: the next one need not read back what this Mac just sent.
    private var written: [String: Data] = [:]
    /// When the store got the commits that were listed, by their IDs.
    private(set) var commitTimes: [String: Date] = [:]

    // Over a store with a change feed:
    /// The key index of each book, and when it was last brought up to date.
    private var indexes: [String: KeyIndex] = [:], refreshed: [String: ContinuousClock.Instant] = [:]
    /// Books found without a tombstone, while nothing changed in them since (`mayHaveTombstone`).
    private var confirmed: Set<String> = []
    /// Keys that are in an index as this Mac stored them, and that the change feed has not shown yet. They are not kept beyond this launch: if one was deleted again before the feed was asked,
    /// nothing says for sure that the feed tells.
    private var unseen: [String: Set<String>] = [:]
    /// Books whose next index comes from the store alone, also if the kept one could not be removed.
    private var relisted: Set<String> = []
    /// How often the index of a book was forgotten: a question that was under way meanwhile does not count.
    private var forgotten: [String: Int] = [:]
    private let refreshing = Turns()

    public init(_ store: any SyncStore, cache: any RemoteCache = MemoryRemoteCache(), beforeCommit: @escaping @Sendable () async throws -> Void = {}) {
        (self.store, self.cache, self.beforeCommit) = (store, cache, beforeCommit)
    }

    // MARK: - Identity

    /// The identity of the remote, a UUID written at first use. Two Macs that begin with an empty remote at once agree on it.
    public func identity() async throws -> String {
        if let found = try await readIdentity() { return know(found) }
        _ = try await store.putIfAbsent(RemoteKey.identity, .bytes(RemoteIdentity(remoteID: UUID().uuidString.lowercased()).stored()))
        // Always read back: whichever Mac wrote first wins, also where a store cannot say for sure whether the object existed.
        guard let adopted = try await readIdentity() else { throw SyncRemoteError.unreadableIdentity }
        return know(adopted)
    }
    private func readIdentity() async throws -> String? { try await store.get(RemoteKey.identity).flatMap(RemoteIdentity.read(stored:))?.remoteID }
    private func know(_ identity: String) -> String {
        // What is known of another remote says nothing about this one.
        if let knownIdentity, knownIdentity != identity { (indexes, refreshed, confirmed, unseen, written) = ([:], [:], [], [:], [:]) }
        knownIdentity = identity
        return identity
    }
    /// The identity if the remote has one, without writing it.
    public func identityIfAny() async throws -> String? {
        if let knownIdentity { return knownIdentity }
        return try await readIdentity().map(know)
    }

    /// The same, asked of the store each time.
    public func readIdentityIfAny() async throws -> String? { try await readIdentity().map(know) }

    // MARK: - Commits

    /// Whether `put(_:state:)` stores a snapshot and its commit in one request; elsewhere the snapshot goes up first.
    public nonisolated var storesStateWithCommit: Bool { store.features.contains(.batches) }

    /// Stores a commit. `state` is its snapshot, when the remote may not have it yet: it is stored with the commit in one request where the store can,
    /// otherwise before it, so there is never a commit without its snapshot.
    ///
    /// A commit that is there already and is the same is a success: the reply to an earlier request was lost, by the store or by whoever calls this
    /// again. After an error it is not known whether the commit landed; send the same commit again, not a new one.
    public func put(_ commit: CommitHeader, state: Data? = nil) async throws {
        let bytes = try commit.stored(), key = try RemoteKey.commit(commit.bookID, commit.commitID)
        try refuseDeleted(commit.bookID)
        if let state {
            let blob = try BlobKey.content(commit.bookID, digest: commit.stateDigest)
            guard SyncDigest.of(state) == commit.stateDigest else { throw SyncRemoteError.damaged(key: blob.key) }
            if storesStateWithCommit {
                try await beforeCommit()
                if try await sent({ [store] in try await store.putAllIfAbsent([StoreBatchObject(key: blob.key, bytes: state), StoreBatchObject(key: key, bytes: bytes)]) }) == .created {
                    noteStored(blob.key, state.count)
                    noteStored(key, bytes.count)
                    written[key] = bytes
                    return
                }
                // One of the two was there already, or they do not fit into one request: each on its own.
            }
            try await put(blob, .bytes(state))
        }
        try Task.checkCancellation()
        try await beforeCommit()
        try refuseDeleted(commit.bookID)
        if try await sent({ [store] in try await store.putIfAbsent(key, .bytes(bytes)) }) == .created {
            noteStored(key, bytes.count)
            written[key] = bytes
            return
        }
        guard try await store.get(key).flatMap(CommitHeader.read(stored:)) == commit else { throw SyncRemoteError.differentCommit }
    }
    /// Runs a request to its end, also when the task that waits for it is cancelled.
    private func sent<Answer: Sendable>(_ request: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        try Task.checkCancellation()
        return try await Task { try await request() }.value
    }

    /// nil when the remote does not have the commit, or not whole.
    public func commit(_ bookID: String, _ commitID: String) async throws -> CommitHeader? {
        try await store.get(try RemoteKey.commit(bookID, commitID)).flatMap(CommitHeader.read(stored:))
    }

    /// Every commit of a book. One that is damaged or not whole is left out; one that a newer version wrote is an error (`newerFormat`).
    public func commits(_ bookID: String) async throws -> [CommitHeader] {
        let prefix = try RemoteKey.snapshots(bookID)
        // What a sync service put beside the commits (its conflict copy `<id> (1).json`) holds an immutable commit too, and is read like one.
        let listed = (store.features.contains(.changes) ? try await bookKeys(bookID).filter { StoreKey.has($0.key, prefix: prefix) } : try await store.list(prefix)).filter { $0.key.hasSuffix(".json") }
        let remote = listed.isEmpty ? nil : try await identityIfAny()
        let cached = if let remote { await cache.commits(remote: remote, book: bookID) } else { [String: CachedCommit]() }
        var bodies: [String: Data] = [:], missing: [String] = [], isNew = cached.count != listed.count
        for entry in listed {
            let own = written.removeValue(forKey: entry.key)
            commitTimes[String(entry.key.dropFirst(prefix.count).dropLast(5))] = entry.lastModified
            if let hit = cached[entry.key], hit.object == StoreObject(size: entry.size, lastModified: entry.lastModified) { bodies[entry.key] = hit.bytes }
            else if let own { bodies[entry.key] = own; isNew = true }
            else { missing.append(entry.key) }
        }
        // A few at a time.
        try await withThrowingTaskGroup(of: (String, Data?).self) { group in
            var waiting = missing.makeIterator()
            func readNext() { if let key = waiting.next() { group.addTask { [store] in (key, try await store.get(key)) } } }
            for _ in 0..<8 { readNext() }
            while let (key, bytes) = try await group.next() {
                bodies[key] = bytes
                readNext()
            }
        }
        var commits: [CommitHeader] = [], kept: [String: CachedCommit] = [:]
        var isNewer = false
        for entry in listed {
            guard let bytes = bodies[entry.key] else { continue }
            do {
                // One that is not whole is not kept, so it is read again.
                guard let commit = try CommitHeader.read(stored: bytes) else { continue }
                if commit.bookID == bookID { commits.append(commit) }
            } catch SyncRemoteError.newerFormat { isNewer = true }
            kept[entry.key] = CachedCommit(object: StoreObject(size: entry.size, lastModified: entry.lastModified), bytes: bytes)
        }
        if let remote, isNew || !missing.isEmpty, !deleted.contains(bookID) { await cache.keep(kept, remote: remote, book: bookID) }
        if isNewer { throw SyncRemoteError.newerFormat }
        return commits
    }

    /// Whether these are all commits that there are, by a listing of the store. `commits` leaves out what it cannot read, and a parent may not have arrived.
    static func isWhole(_ commits: [CommitHeader], _ entries: [StoreEntry], _ bookID: String) throws -> Bool {
        let ids = Set(commits.map(\.commitID))
        return try !commits.isEmpty && unread(commits, entries, bookID).isEmpty && commits.allSatisfy { ids.isSuperset(of: $0.parents) }
    }

    /// The IDs of commits that are listed and not among these.
    static func unread(_ commits: [CommitHeader], _ entries: [StoreEntry], _ bookID: String) throws -> Set<String> {
        let prefix = try RemoteKey.snapshots(bookID)
        return Set(entries.filter { StoreKey.has($0.key, prefix: prefix) }.map { String($0.key.dropFirst(prefix.count).prefix(36)) }).subtracting(commits.map(\.commitID))
    }

    /// The commits of a book that no other names as a parent, oldest first.
    public func tips(_ bookID: String) async throws -> [CommitHeader] { CommitHeader.tips(of: try await commits(bookID)) }

    // MARK: - Blobs

    /// Stores a blob unless it is there. The bytes have to have the digest of the key, or for a proxy `sha256`.
    @discardableResult
    public func put(_ blob: BlobKey, _ source: StoreSource, sha256: String? = nil, progress: StoreProgress? = nil) async throws -> StorePut {
        try refuseDeleted(blob.bookID)
        let digest = try Self.digest(of: blob, given: sha256)
        let size: Int
        switch source {
        case .bytes(let bytes): size = bytes.count
        case .file(let file): size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int ?? 0
        }
        let put = try await store.putIfAbsent(blob.key, source, sha256: digest, progress: progress)
        noteStored(blob.key, size)
        return put
    }

    public struct SmallBlob: Sendable {
        public let key: BlobKey, bytes: Data, sha256: String?
        public init(_ key: BlobKey, _ bytes: Data, sha256: String? = nil) { (self.key, self.bytes, self.sha256) = (key, bytes, sha256) }
    }
    /// The most that is sent as one batch. A store that takes less says so, and gets it in halves.
    static let batchSize = 1 << 20, batchCount = 50

    /// Stores small blobs together where the store can, and otherwise one by one. Returns those that were there already.
    @discardableResult
    public func put(_ blobs: [SmallBlob]) async throws -> Set<BlobKey> {
        for blob in blobs {
            try refuseDeleted(blob.key.bookID)
            if SyncDigest.of(blob.bytes) != (try Self.digest(of: blob.key, given: blob.sha256)) { throw SyncRemoteError.damaged(key: blob.key.key) }
        }
        return try await putTogether(blobs[...])
    }
    /// The same for previews, of which another Mac may have stored one with other bytes: answers with the SHA-256 of what is there now, read back wherever it is not sure that it is this Mac's.
    public func putPreviews(_ blobs: [SmallBlob]) async throws -> [BlobKey: String] {
        var digests: [BlobKey: String] = [:], there = blobs.filter { lists($0.key) }.map(\.key), new = blobs.filter { !lists($0.key) }
        for blob in blobs { digests[blob.key] = blob.sha256 ?? SyncDigest.of(blob.bytes) }
        // What an earlier try has stored is not sent again. One that is gone all the same is.
        let read = try await stored(there)
        for (key, digest) in read { digests[key] = digest }
        new += blobs.filter { there.contains($0.key) && read[$0.key] == nil }
        there = Array(try await put(new))
        for (key, digest) in try await stored(there) { digests[key] = digest }
        return digests
    }
    /// The SHA-256 of what is stored under these keys now. A few are read at a time.
    private func stored(_ keys: [BlobKey]) async throws -> [BlobKey: String] {
        try await withThrowingTaskGroup(of: (BlobKey, String?).self) { group in
            var waiting = keys.makeIterator(), digests: [BlobKey: String] = [:]
            func next() { if let key = waiting.next() { group.addTask { [store] in (key, try await store.get(key.key).map(SyncDigest.of)) } } }
            for _ in 0..<6 { next() }
            while let (key, digest) = try await group.next() {
                digests[key] = digest
                next()
            }
            return digests
        }
    }
    private func putTogether(_ blobs: ArraySlice<SmallBlob>) async throws -> Set<BlobKey> {
        guard !blobs.isEmpty else { return [] }
        if store.features.contains(.batches) {
            for blob in blobs { try refuseDeleted(blob.key.bookID) }
            switch try await store.putAllIfAbsent(blobs.map { StoreBatchObject(key: $0.key.key, bytes: $0.bytes) }) {
            case .created:
                for blob in blobs { noteStored(blob.key.key, blob.bytes.count) }
                return []
            case .declined where blobs.count > 1:
                // One large blob must not keep the small ones beside it from going up together.
                let middle = blobs.startIndex + (blobs.count + 1) / 2
                let first = try await putTogether(blobs[..<middle])
                return try await putTogether(blobs[middle...]).union(first)
            // A batch stores nothing when one was there: each on its own keeps that one and adds the others.
            case .declined, .existed: break
            }
        }
        var there: Set<BlobKey> = []
        for blob in blobs { if try await put(blob.key, .bytes(blob.bytes), sha256: blob.sha256) == .existed { there.insert(blob.key) } }
        return there
    }

    /// A whole blob, or nil when the remote does not have it (yet). For small ones. Throws `damaged` when its bytes are not those that its key, or for
    /// a proxy `sha256`, names.
    public func blob(_ blob: BlobKey, sha256: String? = nil, progress: StoreProgress? = nil) async throws -> Data? {
        let digest = try Self.digest(of: blob, given: sha256)
        guard let bytes = try await store.get(blob.key, progress: progress) else { return nil }
        guard SyncDigest.of(bytes) == digest else { throw SyncRemoteError.damaged(key: blob.key) }
        return bytes
    }
    /// Writes a blob to `file`, replacing it whole; false when the remote does not have it (yet). Bytes that are not the right ones never get there.
    public func download(_ blob: BlobKey, to file: URL, sha256: String? = nil, progress: StoreProgress? = nil) async throws -> Bool {
        let digest = try Self.digest(of: blob, given: sha256)
        let staging = file.deletingLastPathComponent().appendingPathComponent(".sync-\(UUID().uuidString.lowercased()).tmp")
        defer { try? FileManager.default.removeItem(at: staging) }
        guard try await store.download(blob.key, to: staging, progress: progress) else { return false }
        guard try await SyncDigest.of(file: staging) == digest else { throw SyncRemoteError.damaged(key: blob.key) }
        try Task.checkCancellation()
        guard rename(staging.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path, NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)]) }
        return true
    }
    /// The digest that the bytes of a blob have to have.
    private static func digest(of blob: BlobKey, given: String?) throws -> String {
        guard let digest = blob.digest ?? given else { throw SyncRemoteError.digestNeeded(key: blob.key) }
        if let given, given != digest { throw SyncRemoteError.damaged(key: blob.key) }
        return digest
    }

    public func has(_ blob: BlobKey) async throws -> Bool {
        if lists(blob) { return true }
        return try await store.head(blob.key) != nil
    }
    /// Whether the key index has a blob, without a request. False says only that it does not: a push then stores the blob, which costs no more than to
    /// ask. In iCloud a question about what is not there counts as a failed operation, for which CloudKit slows the app down.
    public func lists(_ blob: BlobKey) -> Bool { listed(blob) != nil }
    func listed(_ blob: BlobKey) -> StoreObject? { indexes[blob.bookID]?.entries[blob.key] }

    /// Copies a blob to another book inside the remote (the originals of a duplicated book); one that is there is kept. False when the remote does not
    /// have it, has it damaged, or cannot copy: the caller then uploads it.
    public func copy(_ blob: BlobKey, toBook bookID: String) async throws -> Bool {
        let target = try blob.inBook(bookID)
        if lists(target) { return true }
        try refuseDeleted(bookID)
        // Before it is asked for the target: iCloud cannot copy, and to ask it for what is not there has a price (`lists`).
        guard store.features.contains(.copies) else { return false }
        if try await store.head(target.key) != nil { return true }
        return try await store.copy(blob.key, to: target.key, sha256: blob.digest)
    }

    /// Deletes blobs that Clean Up found unused: originals, previews and covers only. The key index forgets them, so a later push uploads them again.
    public func delete(_ blobs: [BlobKey]) async throws {
        if let other = blobs.first(where: { !$0.isSweepable }) { throw SyncRemoteError.notSweepable(key: other.key) }
        guard !blobs.isEmpty else { return }
        try await store.delete(blobs.map(\.key))
        for (book, gone) in Dictionary(grouping: blobs, by: \.bookID) {
            for blob in gone { indexes[book]?.entries[blob.key] = nil }
            guard let remote = knownIdentity else { continue }
            var index = indexes[book]
            if index == nil { index = await cache.keyIndex(remote: remote, book: book) }
            for blob in gone { index?.entries[blob.key] = nil }
            if let index { await keep(index, remote, book) }
        }
    }

    // MARK: - Books

    /// What a book stores, or one part of it. Over a store with a change feed this comes from the key index; `full` lists the store itself, for what
    /// deletes on the strength of a listing.
    public func objects(_ bookID: String, in folder: BookFolder? = nil, full: Bool = false) async throws -> [StoreEntry] {
        let prefix = try RemoteKey.book(bookID) + (folder.map { $0.rawValue + "/" } ?? "")
        if full || !store.features.contains(.changes) { return try await store.list(prefix) }
        var entries = try await bookKeys(bookID).filter { StoreKey.has($0.key, prefix: prefix) }
        // The feed leaves the tombstone out.
        let tombstone = try RemoteKey.tombstone(bookID)
        if folder == nil, let object = try await store.head(tombstone) { entries.append(StoreEntry(key: tombstone, size: object.size, lastModified: object.lastModified)) }
        return entries.sorted { StoreKey.precedes($0.key, $1.key) }
    }

    /// What a book takes up in bytes. The rest is its history: snapshots, texts, files and template.
    public struct Usage: Equatable, Sendable {
        public let bytes: Int, originals: Int, previews: Int, covers: Int
    }
    public func usage(_ bookID: String) async throws -> Usage {
        let entries = try await objects(bookID), book = try RemoteKey.book(bookID)
        func size(_ folder: BookFolder) -> Int { entries.reduce(0) { $0 + (StoreKey.has($1.key, prefix: book + folder.rawValue + "/") ? $1.size : 0) } }
        return Usage(bytes: entries.reduce(0) { $0 + $1.size }, originals: size(.originals), previews: size(.proxies), covers: size(.covers))
    }

    public struct Book: Equatable, Sendable {
        public enum State: Equatable, Sendable {
            case synced, deleted(BookTombstone)
            /// Marked by a newer ImageFlow in a way that this one cannot read.
            case newer
        }
        public let bookID: String, state: State
    }
    /// The books on this remote, from one listing of prefixes and one of the deletion markers. Only the tombstones of marked books are read.
    public func books() async throws -> [Book] {
        async let prefixes = store.listPrefixes(RemoteKey.books)
        async let markers = store.list(RemoteKey.deleted)
        let marked = Set(try await markers.compactMap { RemoteKey.bookID(ofDeletedMarker: $0.key) })
        var books: [Book] = []
        for bookID in try await prefixes.compactMap(RemoteKey.bookID(ofPrefix:)) {
            guard marked.contains(bookID) else { books.append(Book(bookID: bookID, state: .synced)); continue }
            do { books.append(Book(bookID: bookID, state: try await tombstone(bookID, .fresh).map { .deleted($0) } ?? .synced)) }
            catch SyncRemoteError.newerFormat { books.append(Book(bookID: bookID, state: .newer)) }
        }
        return books
    }

    public struct Listing: Equatable, Sendable {
        /// The state of the book, and its tips, of which the last is the latest. None unless the book is `synced`.
        public let book: Book, tips: [CommitHeader]
        public var title: String { tips.last?.title.text ?? "" }
        public var updatedAt: String {
            if case .deleted(let tombstone) = book.state { return tombstone.deletedAt }
            return tips.last?.createdAt ?? ""
        }
        fileprivate var rank: Int { switch book.state { case .synced: 0; case .newer: 1; case .deleted: 2 } }
    }
    /// The books with their tips, the latest first; then those a newer ImageFlow synced, then the deleted ones, so neither hides the others. A book
    /// whose commits have not arrived is left out.
    public func library() async throws -> [Listing] {
        var listings: [Listing] = []
        for book in try await books() {
            guard book.state == .synced else { listings.append(Listing(book: book, tips: [])); continue }
            do {
                let tips = try await tips(book.bookID)
                if !tips.isEmpty { listings.append(Listing(book: book, tips: tips)) }
            } catch SyncRemoteError.newerFormat { listings.append(Listing(book: Book(bookID: book.bookID, state: .newer), tips: [])) }
        }
        return listings.sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    // MARK: - Deleting a book

    public enum TombstoneCheck: Sendable {
        /// Without a request where a listing just taken says that there is none. For a sync, right after `commits`.
        case afterListing
        /// Asks the store.
        case fresh
        /// For a status: as `afterListing`, and over a store without a change feed not asked at all.
        case listedOnly
    }
    /// The tombstone of a book deleted from sync. Throws `newerFormat` for one that a newer version wrote.
    public func tombstone(_ bookID: String, _ check: TombstoneCheck = .afterListing) async throws -> BookTombstone? {
        let key = try RemoteKey.tombstone(bookID)
        if check != .fresh, !mayHaveTombstone(bookID) { return nil }
        if check == .listedOnly, !store.features.contains(.changes) { return nil }
        let found = try await store.get(key).flatMap(BookTombstone.read(stored:)).flatMap { $0.bookID == bookID ? $0 : nil }
        if found == nil, store.features.contains(.changes) { confirmed.insert(bookID) }
        return found
    }
    /// False when the key index was brought up to date a moment ago, holds commits, and nothing of another Mac's changed since this remote found the book
    /// without a tombstone. A deletion removes the commits before it writes the tombstone, so it always shows in the change feed.
    private func mayHaveTombstone(_ bookID: String) -> Bool {
        guard confirmed.contains(bookID), let index = indexes[bookID], let last = refreshed[bookID], last.duration(to: .now) < .seconds(5) else { return true }
        let commits = "\(RemoteKey.books)\(bookID)/\(BookFolder.snapshots.rawValue)/"
        return !index.entries.keys.contains { StoreKey.has($0, prefix: commits) }
    }
    /// The marker of a deletion. A book with one and without commits is deleted or was being deleted; one with commits is not deleted.
    public func deletionMarker(_ bookID: String) async throws -> BookTombstone? {
        try await store.get(try RemoteKey.deletedMarker(bookID)).flatMap(BookTombstone.read(stored:)).flatMap { $0.bookID == bookID ? $0 : nil }
    }

    /// Deletes a book for every Mac: its marker, its commits, its tombstone, then the rest. From the start this remote stores nothing more for the
    /// book. Throws `deletionFailed`; deleting again finishes what stopped halfway.
    @discardableResult
    public func deleteBook(_ bookID: String, now: Date = Date()) async throws -> BookTombstone {
        let key = try RemoteKey.tombstone(bookID), book = try RemoteKey.book(bookID), marker = try RemoteKey.deletedMarker(bookID)
        let record = StoreSource.bytes(try BookTombstone(bookID: bookID, deletedAt: SyncTime.text(now)).stored())
        // The marker goes first: over a book with commits it means nothing yet, and a tombstone then always has its marker.
        do { _ = try await store.putIfAbsent(marker, record) } catch { throw SyncRemoteError.deletionFailed(started: false, reason: error.localizedDescription) }
        deleted.insert(bookID)
        do {
            // The commits go before the tombstone, so the change feed shows the deletion. An earlier tombstone is kept.
            if try await store.head(key) == nil { try await store.delete(try await store.list(book + "snapshots/").map(\.key)) }
            _ = try await store.putIfAbsent(key, record)
            guard let tombstone = try await tombstone(bookID, .fresh) else { throw SyncRemoteError.deletionFailed(started: true, reason: "The book could not be marked as deleted on the remote.") }
            try await store.delete(try await store.list(book).map(\.key).filter { $0 != key })
            await forgetIndex(bookID)
            return tombstone
        } catch let error as SyncRemoteError where error != .newerFormat { throw error } catch { throw SyncRemoteError.deletionFailed(started: true, reason: error.localizedDescription) }
    }
    /// Removes what a push that raced the deletion left of a deleted book, down to its tombstone. Refuses a book without one.
    public func deleteRemains(_ bookID: String) async throws -> (bytes: Int, objects: Int) {
        guard let key = try? RemoteKey.tombstone(bookID), try await tombstone(bookID, .fresh) != nil else { throw SyncRemoteError.notDeleted }
        let remains = try await store.list(try RemoteKey.book(bookID)).filter { $0.key != key }
        if !remains.isEmpty { try await store.delete(remains.map(\.key)) }
        await forgetIndex(bookID)
        return (remains.reduce(0) { $0 + $1.size }, remains.count)
    }
    private func refuseDeleted(_ bookID: String) throws { if deleted.contains(bookID) { throw SyncRemoteError.bookDeleted } }

    // MARK: - The key index

    /// Every key of a book but its tombstone, from the key index, brought up to date with what the change feed has since its token. It is made again from a
    /// full listing when there is none, or the store no longer accepts its token. A book that the store holds nothing for has no index.
    private func bookKeys(_ bookID: String) async throws -> [StoreEntry] {
        // One at a time for each book. The next asks the feed again: it may have come for a change made meanwhile.
        try await refreshing.wait(for: bookID)
        defer { refreshing.end(bookID) }
        while true {
            let remote = try await identityIfAny()
            let before = indexes[bookID]?.token, forgotten = forgotten[bookID]
            // One kept from an earlier launch counts only once the store has said what changed since. Until then nobody sees it (`lists`).
            var kept: KeyIndex?
            if before == nil, let remote, !relisted.contains(bookID) { kept = await cache.keyIndex(remote: remote, book: bookID) }
            let token = before ?? kept?.token
            var isWhole = token == nil
            let changes: StoreChanges?
            do { changes = try await store.changes(book: bookID, since: token) } catch let error as SyncStoreError where error.kind == .changeTokenExpired && token != nil {
                isWhole = true
                changes = try await store.changes(book: bookID, since: nil)
            }
            // The book was deleted here, or the remote is another one, while the store was asked: what it answered does not continue this index.
            guard indexes[bookID]?.token == before, self.forgotten[bookID] == forgotten, knownIdentity == remote else { continue }
            guard let changes else {
                await forgetIndex(bookID)
                return []
            }
            let known = (indexes[bookID] ?? kept)?.entries ?? [:]
            // This Mac's own writes are in the index already. Another Mac's make the tombstone be asked for again.
            if isWhole || changes.deleted.contains(where: { known[$0] != nil }) || changes.changed.contains(where: { known[$0.key] == nil }) { confirmed.remove(bookID) }
            var index = KeyIndex(token: changes.token, entries: isWhole ? [:] : known)
            for key in changes.deleted { index.entries[key] = nil }
            for entry in changes.changed { index.entries[entry.key] = StoreObject(size: entry.size, lastModified: entry.lastModified) }
            indexes[bookID] = index
            refreshed[bookID] = .now
            relisted.remove(bookID)
            if isWhole { unseen[bookID] = nil } else { unseen[bookID]?.subtract(changes.changed.map(\.key) + changes.deleted) }
            // While nothing changes, what is kept stays good, with its token.
            if let remote, isWhole || !changes.changed.isEmpty || !changes.deleted.isEmpty { await keep(index, remote, bookID) }
            return index.entries.map { StoreEntry(key: $0.key, size: $0.value.size, lastModified: $0.value.lastModified) }.sorted { StoreKey.precedes($0.key, $1.key) }
        }
    }
    private func keep(_ index: KeyIndex, _ remote: String, _ bookID: String) async {
        var index = index
        for key in unseen[bookID] ?? [] { index.entries[key] = nil }
        await cache.keep(index, remote: remote, book: bookID)
    }
    /// The next question about the book lists it in full. The commits as they were read go as well, unless the book is still there.
    func forgetIndex(_ bookID: String, keepingCommits: Bool = false) async {
        (indexes[bookID], refreshed[bookID], unseen[bookID]) = (nil, nil, nil)
        confirmed.remove(bookID)
        relisted.insert(bookID)
        forgotten[bookID, default: 0] += 1
        guard let remote = knownIdentity else { return }
        await cache.keep(nil as KeyIndex?, remote: remote, book: bookID)
        if !keepingCommits { await cache.keep([:], remote: remote, book: bookID) }
    }
    /// So that a question later in the same sync needs no request.
    private func noteStored(_ key: String, _ size: Int) {
        let book = String(key.split(separator: "/")[1])
        guard let index = indexes[book], index.entries[key] == nil else { return }
        indexes[book]?.entries[key] = StoreObject(size: size, lastModified: Date())
        unseen[book, default: []].insert(key)
    }
}

/// Lets one at a time through for each name, in the order they came. Who is cancelled while waiting gives up at once.
final class Turns: @unchecked Sendable {
    private let lock = NSLock()
    /// The names that are taken, with who waits for each.
    private var waiting: [String: [(id: UUID, turn: CheckedContinuation<Void, Error>)]] = [:]

    func wait(for name: String) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { turn in
                let answer: Result<Void, Error>? = lock.withLock {
                    if Task.isCancelled { return .failure(CancellationError()) }
                    guard waiting[name] != nil else { waiting[name] = []; return .success(()) }
                    waiting[name]?.append((id, turn))
                    return nil
                }
                if let answer { turn.resume(with: answer) }
            }
        } onCancel: {
            let turn: CheckedContinuation<Void, Error>? = lock.withLock {
                guard let at = waiting[name]?.firstIndex(where: { $0.id == id }) else { return nil }
                return waiting[name]?.remove(at: at).turn
            }
            turn?.resume(throwing: CancellationError())
        }
    }
    func end(_ name: String) {
        let next: CheckedContinuation<Void, Error>? = lock.withLock {
            guard waiting[name]?.isEmpty == false else { waiting[name] = nil; return nil }
            return waiting[name]?.removeFirst().turn
        }
        next?.resume()
    }
}
