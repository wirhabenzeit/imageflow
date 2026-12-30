import Foundation
import ImageFlowSync
import os

/// The store over the user's private iCloud database: `CloudKitStore` of desktop/sync-store-cloudkit.ts, with the same zones, names and fields, as the
/// books in it that nobody has converted are still those of ImageFlow 1.1 (docs/decisions/0020-sync-format-3.md).
///
/// | key | zone | record |
/// | --- | --- | --- |
/// | `books/<book>/deleted.json` | `index` | the key, so the tombstone outlives the book's zone |
/// | `books/<book>/<rest>` | `<book>` | `<rest>` |
/// | anything else | `index` | the key |
///
/// A book whose name cannot be a zone's, or is `index`, keeps its keys in `index` too. IDs of books are UUIDs and always have a zone of their own. It is made with the first
/// write to it, and deleted when a delete leaves it empty. A listing is the zone's change feed from its beginning.
public final class CloudKitSyncStore: SyncStore {
    /// Up to this size bytes go into their record, larger ones into an asset, which CloudKit uploads in a step of its own.
    public static let inlineLimit = 900 * 1024
    /// The most that a batch holds. CloudKit takes 2 MB in a request.
    public static let batchLimit = 1024 * 1024
    /// The most records that CloudKit saves or deletes in a request. One with more it refuses whole (`limitExceeded`).
    public static let requestLimit = 400

    public struct Options: Sendable {
        /// Put before the name of every zone, so a check against the real database (mac/checks/icloud.mjs) has zones of its own. Not public: only the tests can set it, which
        /// import this module as `@testable`, and a release build cannot be imported so.
        var namespace = ""
        /// How often a request is sent in all while CloudKit asks to send it again.
        public var attempts = 5
        /// Seconds until the next attempt when CloudKit names no time.
        public var backoff: @Sendable (_ attempt: Int) -> TimeInterval = { min(30, pow(2, Double($0))) }
        /// If CloudKit asks for a longer wait than this, the call fails with that time (`SyncStoreError.retryAfter`) and does not wait itself.
        public var longestWait: TimeInterval = 60
        /// Told before each wait.
        public var onRetry: @Sendable (SyncStoreError, TimeInterval) -> Void = { _, _ in }
        var wait: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }
        public init() {}
    }

    public var features: SyncStoreFeatures { [.batches, .changes, .notifications] }
    let database: any CloudKitDatabase
    private let options: Options, indexZone: String
    /// The zones that this store made or found to be there.
    private let knownZones = OSAllocatedUnfairLock(initialState: Set<String>())

    public init(_ database: any CloudKitDatabase, options: Options = Options()) { (self.database, self.options, indexZone) = (database, options, options.namespace + "index") }

    /// The store of this app. Throws `unavailable` in a build without the entitlements, before anything touches CloudKit.
    public static func iCloud(options: Options = Options()) throws -> CloudKitSyncStore { try CloudKitSyncStore(SystemCloudKitDatabase.open(), options: options) }

    // MARK: - The account

    /// Throws `signIn` or `unavailable` unless the account can be used now.
    public func checkAccount() async throws {
        try await answering {
            let status = try await self.call { try await self.database.accountStatus() }
            if status != .available { throw CloudKitFailure(status.rawValue) }
        }
    }
    /// The iCloud user of this Mac. Another one is another remote.
    public func userRecordID() async throws -> String { try await answering { try await self.call { try await self.database.userRecordID() } } }
    /// Yields when the account may have changed. Compare `userRecordID`: CloudKit also says so when it did not.
    public func accountChanges() -> AsyncStream<Void> { database.accountChanges() }
    /// For `SyncRemote.beforeCommit`: throws `accountChanged` unless `user` is still signed in. It asks each time, since the word of a change may come late.
    public func accountCheck(for user: String) -> @Sendable () async throws -> Void {
        { [self] in if try await userRecordID() != user { throw SyncStoreError(.accountChanged, "The iCloud account changed during the sync. Sync again.") } }
    }

    /// Saved anew by each call, which replaces the subscription by the same one: another account has none yet.
    public func subscribe() async throws { try await answering { try await self.call { try await self.database.saveSubscription(self.options.namespace + "books") } } }
    /// Whether a remote notification is CloudKit's. It says that something changed, not what.
    public static func isNotification(_ userInfo: [AnyHashable: Any]) -> Bool { userInfo["ck"] is [AnyHashable: Any] }

    // MARK: - Writing

    public func putIfAbsent(_ key: String, _ source: StoreSource, sha256: String?, progress: StoreProgress?) async throws -> StorePut {
        try await answering {
            let place = try self.locate(key)
            try Task.checkCancellation()
            // An upload of a large file is not begun for an object that is there.
            if case .file(let file) = source, try Self.size(of: file) > Self.inlineLimit, try await self.record(place, .header) != nil { return .existed }
            let staged = try Staged(source)
            defer { staged.remove() }
            let digest = try await staged.digest()
            if let sha256, digest != sha256 { throw SyncStoreError(.digestMismatch, "An object does not have the SHA-256 it was stored with: \(key)") }
            try Task.checkCancellation()
            let size = staged.size, reported = OSAllocatedUnfairLock(initialState: 0)
            let record = CloudKitNewRecord(name: place.name, value: staged.value, size: size, sha256: digest)
            let report: (@Sendable (Double) -> Void)? = progress.map { progress in
                { @Sendable fraction in
                    let done = Int(max(0, min(1, fraction)) * Double(size))
                    // Called under the lock, so the numbers never go back, also when a second attempt begins again.
                    reported.withLockUnchecked { last in if done > last, done < size { last = done; progress(done, size) } }
                }
            }
            let put = try await self.create([record], in: place.zone, atomically: false, progress: report)
            progress?(size, size)
            return put
        }
    }

    public func putAllIfAbsent(_ objects: [StoreBatchObject]) async throws -> StoreBatchPut {
        try await answering {
            let places = try objects.map { try self.locate($0.key) }
            // One request is for one zone, and names each record once.
            guard let zone = places.first?.zone, places.allSatisfy({ $0.zone == zone }), Set(places.map(\.name)).count == places.count, places.count <= Self.requestLimit,
                  objects.allSatisfy({ $0.bytes.count <= Self.inlineLimit }), objects.reduce(0, { $0 + $1.bytes.count }) <= Self.batchLimit else { return .declined }
            try Task.checkCancellation()
            let records = zip(places, objects).map { place, object in
                CloudKitNewRecord(name: place.name, value: .data(object.bytes), size: object.bytes.count, sha256: SyncDigest.of(object.bytes))
            }
            do { return try await self.create(records, in: zone, atomically: true, progress: nil) == .created ? .created : .existed } catch let failure as CloudKitFailure where failure.code == "limitExceeded" {
                // CloudKit draws the line lower than this store. It has stored none of them.
                return .declined
            }
        }
    }

    /// Saves records of which none may be there.
    private func create(_ records: [CloudKitNewRecord], in zone: String, atomically: Bool, progress: (@Sendable (Double) -> Void)?) async throws -> StorePut {
        var mayHaveLanded = false
        func send() async throws -> StorePut {
            try await call {
                do {
                    let failures = try await self.database.create(records, in: zone, atomically: atomically, progress: progress)
                    guard let cause = CloudKitFailure.cause(of: failures) else { return .created }
                    if cause.code == "serverRecordChanged" { return .existed }
                    throw cause
                } catch let failure as CloudKitFailure {
                    if !failure.isMissingZone { mayHaveLanded = true }
                    throw failure
                }
            }
        }
        try await makeZone(zone)
        var put: StorePut
        do { put = try await send() } catch let failure as CloudKitFailure where failure.isMissingZone {
            // Deleted since this store found it: by another Mac that deleted the book, or by the user. It is made again for this write.
            forget(zone)
            try await makeZone(zone)
            put = try await send()
        }
        // An attempt whose reply was lost may be what created them.
        if put == .existed, mayHaveLanded {
            for record in records { if try await self.record(Place(zone: zone, name: record.name), .header)?.sha256 != record.sha256 { return .existed } }
            put = .created
        }
        return put
    }

    /// Several writers that begin at once may each save the zone, which changes nothing.
    private func makeZone(_ zone: String) async throws {
        if knownZones.withLock({ $0.contains(zone) }) { return }
        try await call { try await self.database.saveZone(zone) }
        knownZones.withLock { _ = $0.insert(zone) }
    }
    private func forget(_ zone: String) { knownZones.withLock { _ = $0.remove(zone) } }

    public func delete(_ keys: [String]) async throws {
        try await answering {
            var names: [String: [String]] = [:], seen = Set<Place>()
            for place in try keys.map(self.locate) where seen.insert(place).inserted { names[place.zone, default: []].append(place.name) }
            try Task.checkCancellation()
            for (zone, names) in names.sorted(by: { $0.key < $1.key }) {
                do {
                    for start in stride(from: 0, to: names.count, by: Self.requestLimit) {
                        let part = Array(names[start..<min(start + Self.requestLimit, names.count)])
                        try await self.call {
                            let failures = try await self.database.delete(part, in: zone).filter { $0.value.code != "unknownItem" }
                            if let cause = CloudKitFailure.cause(of: failures) { throw cause }
                        }
                    }
                    // So that the books are the zones. Only deleting a book empties one.
                    if zone != self.indexZone, try await self.isEmpty(zone) {
                        try await self.call { try await self.database.deleteZone(zone) }
                        self.forget(zone)
                    }
                } catch let failure as CloudKitFailure where failure.isMissingZone { self.forget(zone) }
            }
        }
    }
    private func isEmpty(_ zone: String) async throws -> Bool {
        // A page may hold only deletions and be followed by one with records.
        var token: Data?, limit: Int? = 1
        while true {
            let (since, most) = (token, limit)
            let page = try await call { try await self.database.changes(in: zone, since: since, limit: most) }
            if !page.changed.isEmpty { return false }
            guard page.hasMore else { return true }
            guard let next = page.token else { throw Self.noToken }
            (token, limit) = (next, nil)
        }
    }

    // MARK: - Reading

    /// What a call answers when the record, or its zone, is not there.
    private func record(_ place: Place, _ content: CloudKitContent) async throws -> CloudKitRecord? {
        do {
            return try await call {
                // What an attempt before this one left.
                if case .file(let file) = content { unlink(file.path) }
                return try await self.database.fetch(place.name, in: place.zone, content)
            }
        } catch let failure as CloudKitFailure where failure.isMissing { return nil }
    }

    public func get(_ key: String, progress: StoreProgress?) async throws -> Data? {
        try await answering {
            let bytes = try await self.record(try self.locate(key), .bytes)?.bytes
            try Task.checkCancellation()
            if let bytes { progress?(bytes.count, bytes.count) }
            return bytes
        }
    }

    /// Progress is told once, at the end: CloudKit gives a fraction, and the size only with the record.
    public func download(_ key: String, to file: URL, progress: StoreProgress?) async throws -> Bool {
        try await answering {
            let place = try self.locate(key), staging = file.deletingLastPathComponent().appendingPathComponent(".sync-\(UUID().uuidString.lowercased()).tmp")
            defer { unlink(staging.path) }
            guard let record = try await self.record(place, .file(staging)) else { return false }
            if let sha256 = record.sha256, try await SyncDigest.of(file: staging) != sha256 {
                throw SyncStoreError(.digestMismatch, "What iCloud sent does not have the SHA-256 it was stored with: \(key)")
            }
            try Task.checkCancellation()
            guard chmod(staging.path, 0o644) == 0, rename(staging.path, file.path) == 0 else { throw Self.fileError(file.path) }
            progress?(record.size, record.size)
            return true
        }
    }

    public func head(_ key: String) async throws -> StoreObject? {
        try await answering { try await self.record(try self.locate(key), .header).map { StoreObject(size: $0.size, lastModified: $0.lastModified) } }
    }

    public func list(_ prefix: String) async throws -> [StoreEntry] {
        try StoreKey.requirePrefix(prefix)
        return try await answering { try await self.entries(prefix) }
    }
    private func entries(_ prefix: String) async throws -> [StoreEntry] {
        var entries: [StoreEntry] = []
        for zone in try await zones(holding: prefix) { entries += try await records(of: zone).map { entry($0, in: zone) }.filter { StoreKey.has($0.key, prefix: prefix) } }
        return entries.sorted { StoreKey.precedes($0.key, $1.key) }
    }

    public func listPrefixes(_ prefix: String) async throws -> [String] {
        try StoreKey.requirePrefix(prefix)
        return try await answering {
            var children = Set<String>()
            if prefix == "books/" {
                // One listing of the zones, which all hold something, and one of `index` for the tombstones. No book is listed.
                for zone in try await self.bookZones() { children.insert(prefix + zone.dropFirst(self.options.namespace.count) + "/") }
                for record in try await self.records(of: self.indexZone) where StoreKey.has(record.name, prefix: prefix) {
                    if let child = StoreKey.child(of: prefix, for: record.name) { children.insert(child) }
                }
            } else {
                for entry in try await self.entries(prefix) { if let child = StoreKey.child(of: prefix, for: entry.key) { children.insert(child) } }
            }
            return children.sorted(by: StoreKey.precedes)
        }
    }

    public func changes(book: String, since token: Data?) async throws -> StoreChanges? {
        guard let zone = bookZone(book) else { throw SyncStoreError(.invalidKey, "This book cannot have a change feed in iCloud: \(book)") }
        return try await answering {
            do {
                let feed = try await self.feed(of: zone, since: token)
                return StoreChanges(changed: feed.changed.map { self.entry($0, in: zone) }.sorted { StoreKey.precedes($0.key, $1.key) },
                                    deleted: feed.deleted.map { self.key(of: $0, in: zone) }.sorted(by: StoreKey.precedes), token: feed.token)
            } catch let failure as CloudKitFailure where failure.isMissingZone { return nil }
        }
    }

    /// Every record of a zone, or none when it is not there.
    private func records(of zone: String) async throws -> [CloudKitRecord] {
        do { return try await feed(of: zone, since: nil).changed } catch let failure as CloudKitFailure where failure.isMissingZone { return [] }
    }
    private typealias Feed = (changed: [CloudKitRecord], deleted: [String], token: Data)
    /// All pages of a zone's change feed. From its beginning, nothing is `deleted`.
    private func feed(of zone: String, since token: Data?) async throws -> Feed {
        var restarts = 0
        while true {
            do { return try await pages(of: zone, since: token) } catch let failure as CloudKitFailure where failure.code == "changeTokenExpired" && token == nil && restarts < 2 {
                // The zone was deleted and made again between two pages of a listing.
                restarts += 1
            }
        }
    }
    private func pages(of zone: String, since start: Data?) async throws -> Feed {
        var changed: [String: CloudKitRecord] = [:], deleted = Set<String>(), token = start
        while true {
            let since = token
            let page = try await call { try await self.database.changes(in: zone, since: since, limit: nil) }
            // A record of an earlier page may have changed since.
            for name in page.deleted { changed[name] = nil; deleted.insert(name) }
            for record in page.changed { changed[record.name] = record; deleted.remove(record.name) }
            guard let next = page.token else { throw Self.noToken }
            if !page.hasMore { return (Array(changed.values), start == nil ? [] : Array(deleted), next) }
            token = next
        }
    }
    private static let noToken = CloudKitFailure("missingChangeToken", "CloudKit returned no change token.")

    // MARK: - Keys

    struct Place: Hashable { let zone: String, name: String }

    func locate(_ key: String) throws -> Place {
        try StoreKey.require(key)
        let parts = key.split(separator: "/", maxSplits: 2).map(String.init)
        var place = Place(zone: indexZone, name: key)
        if parts.count == 3, parts[0] == "books", parts[2] != "deleted.json", let zone = bookZone(parts[1]) { place = Place(zone: zone, name: parts[2]) }
        // What CloudKit allows as the name of a record.
        guard place.name.utf8.count <= 255, !place.name.hasPrefix("_"), place.name.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) else {
            throw SyncStoreError(.invalidKey, "This key cannot be stored in iCloud: \(key)")
        }
        return place
    }
    /// The zone of a book, or nil when its name cannot be a zone's.
    private func bookZone(_ book: String) -> String? {
        func isPlain(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) }
        let bytes = book.utf8, dash = UInt8(ascii: "-")
        guard (1...64).contains(bytes.count), let first = bytes.first, isPlain(first), bytes.allSatisfy({ isPlain($0) || $0 == dash }), book != "index" else { return nil }
        return options.namespace + book
    }
    private func key(of name: String, in zone: String) -> String { zone == indexZone ? name : "books/" + zone.dropFirst(options.namespace.count) + "/" + name }
    private func entry(_ record: CloudKitRecord, in zone: String) -> StoreEntry { StoreEntry(key: key(of: record.name, in: zone), size: record.size, lastModified: record.lastModified) }

    private func bookZones() async throws -> [String] {
        try await call { try await self.database.zones() }.filter { zone in
            zone.hasPrefix(options.namespace) && zone != indexZone && bookZone(String(zone.dropFirst(options.namespace.count))) == zone
        }
    }
    /// The zones that a listing of `prefix` has to read.
    private func zones(holding prefix: String) async throws -> [String] {
        let books = "books/"
        guard StoreKey.has(books, prefix: prefix) || StoreKey.has(prefix, prefix: books) else { return [indexZone] }
        let rest = prefix.dropFirst(books.count)
        if let end = rest.firstIndex(of: "/") { return (bookZone(String(rest[..<end])).map { [$0] } ?? []) + [indexZone] }
        return try await bookZones().filter { $0.dropFirst(options.namespace.count).hasPrefix(rest) } + [indexZone]
    }

    // MARK: - Requests

    /// Sends a request, and again while CloudKit asks for that, after the time it names.
    private func call<Answer>(_ request: () async throws -> Answer) async throws -> Answer {
        var attempt = 1
        while true {
            try Task.checkCancellation()
            do { return try await request() } catch let failure as CloudKitFailure {
                if Task.isCancelled { throw CancellationError() }
                let seconds = failure.retryAfter ?? options.backoff(attempt)
                guard failure.isRetryable, attempt < options.attempts, seconds <= options.longestWait else { throw failure }
                options.onRetry(failure.storeError, seconds)
                try await options.wait(seconds)
                attempt += 1
            }
        }
    }
    /// Turns every error into one that `SyncStore` names.
    private func answering<Answer>(_ body: () async throws -> Answer) async throws -> Answer {
        do { return try await body() } catch let failure as CloudKitFailure { throw failure.storeError } catch let error as SyncStoreError { throw error } catch let error as CancellationError { throw error } catch {
            let error = error as NSError
            throw SyncStoreError(.failed(code: "\(error.domain):\(error.code)"), error.localizedDescription)
        }
    }
    fileprivate static func fileError(_ path: String, _ code: Int32 = errno) -> SyncStoreError { SyncStoreError(.failed(code: "errno \(code)"), "\(String(cString: strerror(code))): \(path)") }
    fileprivate static func size(of file: URL) throws -> Int {
        var info = stat()
        guard stat(file.path, &info) == 0 else { throw fileError(file.path) }
        return Int(info.st_size)
    }
}

/// What is uploaded: a copy taken now, so a file that is changed afterwards neither reaches iCloud nor changes while CloudKit reads it. A large file is cloned, never read into memory.
private struct Staged {
    let value: CloudKitNewRecord.Value, size: Int
    private let file: URL?

    init(_ source: StoreSource) throws {
        switch source {
        case .bytes(let bytes):
            if bytes.count <= CloudKitSyncStore.inlineLimit { (value, size, file) = (.data(bytes), bytes.count, nil); return }
            let staging = Self.temporary()
            do { try bytes.write(to: staging, options: .withoutOverwriting) } catch { unlink(staging.path); throw error }
            (value, size, file) = (.asset(staging), bytes.count, staging)
        case .file(let source):
            let handle = try FileHandle(forReadingFrom: source)
            defer { try? handle.close() }
            // One more than fits: the file may have grown since its size was read.
            if try CloudKitSyncStore.size(of: source) <= CloudKitSyncStore.inlineLimit {
                let bytes = try handle.read(upToCount: CloudKitSyncStore.inlineLimit + 1) ?? Data()
                if bytes.count <= CloudKitSyncStore.inlineLimit { (value, size, file) = (.data(bytes), bytes.count, nil); return }
            }
            // Beside the source, where on APFS a clone takes no space, also for a book on another volume than the startup disk. Books ignore the name, and the Electron app
            // sweeps such files after a crash (`uploadClonePrefix` of desktop/sync-store.ts). Where the folder cannot be written, in the temporary folder.
            var staging = source.deletingLastPathComponent().appendingPathComponent(".imageflow-upload-\(UUID().uuidString.lowercased()).tmp")
            var code = Self.clone(source, to: staging)
            if [EACCES, EPERM, EROFS].contains(code) {
                staging = Self.temporary()
                code = Self.clone(source, to: staging)
            }
            if code != 0 { throw CloudKitSyncStore.fileError(source.path, code) }
            do { (value, size, file) = (.asset(staging), try CloudKitSyncStore.size(of: staging), staging) } catch { unlink(staging.path); throw error }
        }
    }
    func digest() async throws -> String {
        switch value {
        case .data(let bytes): return SyncDigest.of(bytes)
        case .asset(let file): return try await SyncDigest.of(file: file)
        }
    }
    func remove() { if let file { unlink(file.path) } }

    private static func temporary() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-icloud-" + UUID().uuidString.lowercased()) }
    /// 0, or the `errno`, and then no file.
    private static func clone(_ source: URL, to file: URL) -> Int32 {
        // The file itself, where `source` is a link to it. `COPYFILE_CLONE` copies where the volume cannot clone.
        if copyfile(source.resolvingSymlinksInPath().path, file.path, nil, copyfile_flags_t(COPYFILE_CLONE)) != 0 {
            let code = errno
            unlink(file.path)
            return code
        }
        // The clone of a file locked in the Finder could not be removed.
        chflags(file.path, 0)
        return 0
    }
}
