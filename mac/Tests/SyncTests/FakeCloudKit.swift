import Foundation
@testable import ImageFlowSync
@testable import ImageFlowSyncCloudKit

/// CloudKit's private databases in memory: tests/cloudkit-fake.ts, which behaves as the spike (#286) saw CloudKit behave. Besides, it gives its feed in pages, says of each
/// record of a request why it failed, can be full, and can lose a reply.
actor FakeCloudKit: CloudKitDatabase {
    enum Operation: String { case accountStatus, userRecordID, saveSubscription, saveZone, deleteZone, zones, create, fetch, changes, delete }
    struct Stored { let record: CloudKitNewRecord, bytes: Data, date: Date, change: Int }
    struct Zone { let epoch: Int; var records: [String: Stored] = [:], deletions: [String: Int] = [:] }
    private struct Failure { let operation: Operation, failure: CloudKitFailure, isAfterwards: Bool, name: String?; var times: Int }

    var status = CloudKitAccountStatus.available
    private(set) var user = "_user-one"
    private var databases: [String: [String: Zone]] = [:]
    private var userDeleted: Set<String> = []
    private(set) var subscriptions: [String: Set<String>] = [:]
    private(set) var calls: [Operation] = []
    private var failures: [Failure] = []
    private var change = 0, epochs = 0, expiredBefore = 0
    /// The most records in a page of the feed.
    let pageSize: Int
    /// The most bytes in all, and in an asset.
    var quota = Int.max, assetLimit = Int.max
    /// The most records that a request may save.
    var recordLimit = 400
    /// Called as a request begins, and in the middle of a transfer.
    var onCall: (@Sendable (FakeCloudKit, Operation) async -> Void)?
    var onTransfer: (@Sendable (FakeCloudKit) async -> Void)?
    /// Called when records are stored and nobody was told yet. A request that is cancelled now fails, and they stay, as with the real CloudKit.
    var onStored: (@Sendable () async -> Void)?
    private nonisolated let listeners = Locked<[AsyncStream<Void>.Continuation]>([])

    init(pageSize: Int = 25) { self.pageSize = pageSize }

    // MARK: What a test does

    func configure(_ body: @Sendable (isolated FakeCloudKit) -> Void) { body(self) }
    /// The next `times` requests fail; for a record `name`, only it. `afterwards`: the request is done, and its reply is lost.
    func fail(_ operation: Operation, _ code: String, times: Int = 1, retryAfter: TimeInterval? = nil, name: String? = nil, afterwards: Bool = false) {
        failures.append(Failure(operation: operation, failure: CloudKitFailure(code, "CloudKit says \(code).", retryAfter: retryAfter), isAfterwards: afterwards, name: name, times: times))
    }
    func recover() { failures = [] }
    func takeCalls() -> [Operation] { defer { calls = [] }; return calls }
    var database: [String: Zone] { databases[user] ?? [:] }
    func remove(_ zone: String) { databases[user]?[zone] = nil }
    /// As in System Settings. Until the zone is saved again, requests say so.
    func userDeletes(_ zone: String) { remove(zone); userDeleted.insert(zone) }
    func userDeletesAll() { for zone in database.keys { userDeletes(zone) } }
    func signIn(_ user: String) { self.user = user; changeAccount() }
    nonisolated func changeAccount() { for listener in listeners.value { listener.yield() } }
    func expireTokens() { change += 1; expiredBefore = change }
    /// Another content under the same name, as damage would be.
    func damage(_ name: String, in zone: String) {
        guard let stored = database[zone]?.records[name] else { return }
        databases[user]?[zone]?.records[name] = Stored(record: stored.record, bytes: Data("damaged".utf8), date: stored.date, change: stored.change)
    }

    // MARK: CloudKit

    private func take(_ operation: Operation, afterwards: Bool, name: String? = nil) -> CloudKitFailure? {
        guard let at = failures.firstIndex(where: { $0.operation == operation && $0.isAfterwards == afterwards && $0.name == name }) else { return nil }
        let failure = failures[at].failure
        failures[at].times -= 1
        if failures[at].times <= 0 { failures.remove(at: at) }
        return failure
    }
    private func begin(_ operation: Operation) async throws {
        calls.append(operation)
        await onCall?(self, operation)
        await Task.yield()
        try stopIfCancelled()
        if let failure = take(operation, afterwards: false) { throw failure }
        if operation != .accountStatus, status != .available { throw CloudKitFailure(status == .noAccount ? "notAuthenticated" : "accountTemporarilyUnavailable") }
    }
    private func end(_ operation: Operation) throws { if let failure = take(operation, afterwards: true) { throw failure } }
    private func stopIfCancelled() throws { if Task.isCancelled { throw CloudKitFailure("operationCancelled") } }
    private func zone(_ name: String) throws -> Zone {
        guard let zone = database[name] else { throw CloudKitFailure(userDeleted.contains(name) ? "userDeletedZone" : "zoneNotFound") }
        return zone
    }

    func accountStatus() async throws -> CloudKitAccountStatus { try await begin(.accountStatus); return status }
    func userRecordID() async throws -> String { try await begin(.userRecordID); return user }
    nonisolated func accountChanges() -> AsyncStream<Void> { AsyncStream { stream in listeners.change { $0.append(stream) } } }
    func saveSubscription(_ id: String) async throws { try await begin(.saveSubscription); subscriptions[user, default: []].insert(id) }

    func saveZone(_ name: String) async throws {
        try await begin(.saveZone)
        userDeleted.remove(name)
        if database[name] == nil {
            epochs += 1
            databases[user, default: [:]][name] = Zone(epoch: epochs)
        }
        try end(.saveZone)
    }
    func deleteZone(_ name: String) async throws {
        try await begin(.deleteZone)
        // One that is not there is deleted, as the real CloudKit says.
        remove(name)
    }
    func zones() async throws -> [String] { try await begin(.zones); return Array(database.keys) }

    func create(_ records: [CloudKitNewRecord], in name: String, atomically: Bool, progress: (@Sendable (Double) -> Void)?) async throws -> [String: CloudKitFailure] {
        try await begin(.create)
        // The real one refuses such a request before it sends anything.
        guard records.count <= recordLimit else { throw CloudKitFailure("limitExceeded") }
        guard Set(records.map(\.name)).count == records.count else { throw CloudKitFailure("invalidArguments") }
        var failed: [String: CloudKitFailure] = [:], contents: [String: Data] = [:]
        for record in records {
            // CloudKit reads an asset while it uploads it.
            switch record.value {
            case .data(let bytes):
                contents[record.name] = bytes
                if bytes.count > 1024 * 1024 { failed[record.name] = CloudKitFailure("limitExceeded") }
            case .asset(let file):
                let bytes = try? Data(contentsOf: file)
                contents[record.name] = bytes
                if bytes == nil { failed[record.name] = CloudKitFailure("assetFileNotFound") }
                if let bytes, bytes.count > assetLimit { failed[record.name] = CloudKitFailure("limitExceeded") }
            }
            if let failure = take(.create, afterwards: false, name: record.name) { failed[record.name] = failure }
        }
        progress?(0.5)
        await onTransfer?(self)
        await Task.yield()
        try stopIfCancelled()
        let zone = try zone(name)
        var used = database.values.reduce(0) { $0 + $1.records.values.reduce(0) { $0 + $1.bytes.count } }
        for record in records where failed[record.name] == nil {
            used += contents[record.name]?.count ?? 0
            if zone.records[record.name] != nil { failed[record.name] = CloudKitFailure("serverRecordChanged") } else if used > quota { failed[record.name] = CloudKitFailure("quotaExceeded") }
        }
        if atomically, !failed.isEmpty { for record in records where failed[record.name] == nil { failed[record.name] = CloudKitFailure("batchRequestFailed") } }
        for record in records where failed[record.name] == nil {
            change += 1
            databases[user]?[name]?.records[record.name] = Stored(record: record, bytes: contents[record.name] ?? Data(), date: Date(), change: change)
            databases[user]?[name]?.deletions[record.name] = nil
        }
        await onStored?()
        try stopIfCancelled()
        try end(.create)
        progress?(1)
        return failed
    }

    func fetch(_ name: String, in zoneName: String, _ content: CloudKitContent) async throws -> CloudKitRecord {
        try await begin(.fetch)
        guard let stored = try zone(zoneName).records[name] else { throw CloudKitFailure("unknownItem") }
        var record = describe(stored)
        switch content {
        case .header: break
        case .bytes: record.bytes = stored.bytes
        case .file(let file):
            // In two parts, so a test can stop it with one of them there.
            guard FileManager.default.createFile(atPath: file.path, contents: nil), let handle = try? FileHandle(forWritingTo: file) else { throw CloudKitFailure("NSPOSIXErrorDomain:17") }
            defer { try? handle.close() }
            let half = stored.bytes.count / 2
            try handle.write(contentsOf: stored.bytes.prefix(half))
            await onTransfer?(self)
            await Task.yield()
            try stopIfCancelled()
            if let failure = take(.fetch, afterwards: true) { throw failure }
            try handle.write(contentsOf: stored.bytes.dropFirst(half))
        }
        return record
    }
    private func describe(_ stored: Stored) -> CloudKitRecord {
        CloudKitRecord(name: stored.record.name, size: stored.record.size, lastModified: stored.date, sha256: stored.record.sha256)
    }

    func changes(in name: String, since token: Data?, limit: Int?) async throws -> CloudKitChanges {
        try await begin(.changes)
        let zone = try zone(name)
        var since = 0
        // A token holds the zone it is of, how far it has come, and when it was given.
        if let token {
            let parts = String(decoding: token, as: UTF8.self).split(separator: ":").compactMap { Int($0) }
            guard parts.count == 3, parts[0] == zone.epoch, parts[2] >= expiredBefore else { throw CloudKitFailure("changeTokenExpired") }
            since = parts[1]
        }
        var events: [(at: Int, name: String, record: Stored?)] = zone.records.map { (at: $0.value.change, name: $0.key, record: $0.value) }
        if token != nil { events += zone.deletions.map { (at: $0.value, name: $0.key, record: nil) } }
        events = events.filter { $0.at > since }.sorted { $0.at < $1.at }
        let page = events.prefix(min(limit ?? pageSize, pageSize)), hasMore = page.count < events.count
        let last = hasMore ? page.last?.at ?? since : change
        return CloudKitChanges(changed: page.compactMap { $0.record.map(describe) }, deleted: page.filter { $0.record == nil }.map(\.name), token: Data("\(zone.epoch):\(last):\(change)".utf8), hasMore: hasMore)
    }

    func delete(_ names: [String], in name: String) async throws -> [String: CloudKitFailure] {
        try await begin(.delete)
        guard names.count <= 400 else { throw CloudKitFailure("limitExceeded") }
        _ = try zone(name)
        var failed: [String: CloudKitFailure] = [:]
        for record in names {
            if let failure = take(.delete, afterwards: false, name: record) { failed[record] = failure; continue }
            guard databases[user]?[name]?.records.removeValue(forKey: record) != nil else { continue }
            change += 1
            databases[user]?[name]?.deletions[record] = change
        }
        try end(.delete)
        return failed
    }
}
