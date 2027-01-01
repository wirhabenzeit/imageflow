import CloudKit
import ImageFlowSync
import os

/// The private database of this app's iCloud container, with the operations of desktop/native/cloudkit.mm. The only file that uses CloudKit.
public final class SystemCloudKitDatabase: CloudKitDatabase {
    private let container: CKContainer
    /// The tests with the real iCloud delete their subscriptions by it.
    let database: CKDatabase

    /// Throws `unavailable` when this build has no entitlements for CloudKit. There is no other way to make one: a `CKContainer` without them ends the process.
    public static func open(entitlements: CloudKitEntitlements? = .ofThisProcess()) throws -> SystemCloudKitDatabase {
        guard let entitlements, entitlements.mayBeUsed else { throw CloudKitFailure("notEntitled").storeError }
        return SystemCloudKitDatabase(entitlements)
    }
    private init(_ entitlements: CloudKitEntitlements) {
        container = CKContainer(identifier: entitlements.container)
        database = container.privateCloudDatabase
    }

    public func accountStatus() async throws -> CloudKitAccountStatus {
        do {
            switch try await container.accountStatus() {
            case .available: return .available
            case .noAccount: return .noAccount
            case .restricted: return .restricted
            case .temporarilyUnavailable: return .temporarilyUnavailable
            default: return .couldNotDetermine
            }
        } catch { throw CloudKitFailure(error) }
    }
    public func userRecordID() async throws -> String {
        do { return try await container.userRecordID().recordName } catch { throw CloudKitFailure(error) }
    }
    public func accountChanges() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { stream in
            let observer = Observer(NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) { _ in stream.yield() })
            stream.onTermination = { _ in NotificationCenter.default.removeObserver(observer.token) }
        }
    }
    /// `@unchecked`: the token of an observer is no type that Swift knows. It is only handed back to the center that made it, which takes it on any thread.
    private struct Observer: @unchecked Sendable {
        let token: NSObjectProtocol
        init(_ token: NSObjectProtocol) { self.token = token }
    }
    public func saveSubscription(_ id: String) async throws {
        let subscription = CKDatabaseSubscription(subscriptionID: id), info = CKSubscription.NotificationInfo()
        // Without an alert, so nobody has to be asked.
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        let operation = CKModifySubscriptionsOperation(subscriptionsToSave: [subscription], subscriptionIDsToDelete: nil)
        try await run(operation) { finish in operation.modifySubscriptionsResultBlock = finish }
    }

    public func saveZone(_ zone: String) async throws { try await modifyZones(CKModifyRecordZonesOperation(recordZonesToSave: [CKRecordZone(zoneID: Self.id(zone))], recordZoneIDsToDelete: nil)) }
    public func deleteZone(_ zone: String) async throws { try await modifyZones(CKModifyRecordZonesOperation(recordZonesToSave: nil, recordZoneIDsToDelete: [Self.id(zone)])) }
    private func modifyZones(_ operation: CKModifyRecordZonesOperation) async throws { try await run(operation) { finish in operation.modifyRecordZonesResultBlock = finish } }
    public func zones() async throws -> [String] {
        let operation = CKFetchRecordZonesOperation.fetchAllRecordZonesOperation(), found = OSAllocatedUnfairLock(initialState: (names: [String](), failure: CloudKitFailure?.none))
        operation.perRecordZoneResultBlock = { id, result in
            found.withLock { found in
                // A zone that is left out would read as a book that is gone.
                switch result {
                case .success: if id.zoneName != CKRecordZone.ID.defaultZoneName { found.names.append(id.zoneName) }
                case .failure(let error): found.failure = found.failure ?? CloudKitFailure(error)
                }
            }
        }
        try await run(operation) { finish in operation.fetchRecordZonesResultBlock = finish }
        return try found.withLock { found in
            if let failure = found.failure { throw failure }
            return found.names
        }
    }

    public func create(_ records: [CloudKitNewRecord], in zone: String, atomically: Bool, progress: (@Sendable (Double) -> Void)?) async throws -> [String: CloudKitFailure] {
        let operation = CKModifyRecordsOperation(recordsToSave: records.map { Self.record($0, in: zone) }, recordIDsToDelete: nil), failures = OSAllocatedUnfairLock(initialState: [String: CloudKitFailure]())
        // For a record that was not fetched before, this makes the save a conditional create.
        operation.savePolicy = .ifServerRecordUnchanged
        operation.isAtomic = atomically
        operation.perRecordProgressBlock = { _, fraction in progress?(fraction) }
        operation.perRecordSaveBlock = { id, result in if case .failure(let error) = result { failures.withLock { $0[id.recordName] = CloudKitFailure(error) } } }
        return try await modify(operation, failures)
    }
    public func delete(_ names: [String], in zone: String) async throws -> [String: CloudKitFailure] {
        let operation = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: names.map { CKRecord.ID(recordName: $0, zoneID: Self.id(zone)) }), failures = OSAllocatedUnfairLock(initialState: [String: CloudKitFailure]())
        operation.isAtomic = false
        operation.perRecordDeleteBlock = { id, result in if case .failure(let error) = result { failures.withLock { $0[id.recordName] = CloudKitFailure(error) } } }
        return try await modify(operation, failures)
    }
    private func modify(_ operation: CKModifyRecordsOperation, _ failures: OSAllocatedUnfairLock<[String: CloudKitFailure]>) async throws -> [String: CloudKitFailure] {
        try await run(operation) { finish in
            operation.modifyRecordsResultBlock = { result in finish(Result { try Self.failures(failures.withLock { $0 }, of: result) }) }
        }
    }

    public func fetch(_ name: String, in zone: String, _ content: CloudKitContent) async throws -> CloudKitRecord {
        let operation = CKFetchRecordsOperation(recordIDs: [CKRecord.ID(recordName: name, zoneID: Self.id(zone))]), found = OSAllocatedUnfairLock<Result<CloudKitRecord, CloudKitFailure>?>(initialState: nil)
        if case .header = content { operation.desiredKeys = Self.headerFields }
        operation.perRecordResultBlock = { _, result in
            // The file of an asset is CloudKit's and goes after the operation, so it is read here.
            let read = result.flatMap { record in Result { try Self.read(record, content) } }.mapError { CloudKitFailure($0) }
            found.withLock { $0 = read }
        }
        return try await run(operation) { finish in
            operation.fetchRecordsResultBlock = { result in
                finish(Result {
                    if let read = found.withLock({ $0 }) { return try read.get() }
                    try result.get()
                    throw CloudKitFailure("unknownItem")
                })
            }
        }
    }

    public func changes(in zone: String, since token: Data?, limit: Int?) async throws -> CloudKitChanges {
        let configuration = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
        if let token {
            // One that cannot be read is as good as one that CloudKit no longer accepts.
            guard let read = try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: token) else { throw CloudKitFailure("changeTokenExpired") }
            configuration.previousServerChangeToken = read
        }
        // No asset is downloaded.
        configuration.desiredKeys = Self.headerFields
        if let limit { configuration.resultsLimit = limit }
        let id = Self.id(zone), operation = CKFetchRecordZoneChangesOperation(recordZoneIDs: [id], configurationsByRecordZoneID: [id: configuration])
        // A page at a time, so each is retried on its own and a cancelled listing stops.
        operation.fetchAllChanges = false
        struct Page { var changed: [CloudKitRecord] = [], deleted: [String] = [], token: Data?, hasMore = false, failure: CloudKitFailure? }
        let page = OSAllocatedUnfairLock(initialState: Page())
        operation.recordWasChangedBlock = { _, result in
            page.withLockUnchecked { page in
                switch result {
                case .success(let record): page.changed.append(Self.describe(record))
                // It fails the page: the token must not move past a record that the caller did not get.
                case .failure(let error): page.failure = page.failure ?? CloudKitFailure(error)
                }
            }
        }
        operation.recordWithIDWasDeletedBlock = { id, _ in page.withLock { $0.deleted.append(id.recordName) } }
        operation.recordZoneFetchResultBlock = { _, result in
            page.withLockUnchecked { page in
                switch result {
                case .success(let end):
                    page.token = try? NSKeyedArchiver.archivedData(withRootObject: end.serverChangeToken, requiringSecureCoding: true)
                    page.hasMore = end.moreComing
                case .failure(let error): page.failure = CloudKitFailure(error)
                }
            }
        }
        return try await run(operation) { finish in
            operation.fetchRecordZoneChangesResultBlock = { result in
                finish(Result {
                    let page: Page = page.withLock { $0 }
                    if let failure = page.failure { throw failure }
                    try result.get()
                    return CloudKitChanges(changed: page.changed, deleted: page.deleted, token: page.token, hasMore: page.hasMore)
                })
            }
        }
    }

    // MARK: - Operations

    /// Adds an operation and waits for its end. `prepare` sets the block that CloudKit calls at the end to the function it is given.
    private func run<Answer: Sendable>(_ operation: CKDatabaseOperation, _ prepare: (@escaping @Sendable (Result<Answer, any Error>) -> Void) -> Void) async throws -> Answer {
        operation.qualityOfService = .userInitiated
        let isFinished = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let finish: @Sendable (Result<Answer, any Error>) -> Void = { result in
                    let isFirst: Bool = isFinished.withLock { isFinished in
                        defer { isFinished = true }
                        return !isFinished
                    }
                    if isFirst { continuation.resume(with: result.mapError { CloudKitFailure($0) }) }
                }
                prepare(finish)
                // In case CloudKit does not call the block of an operation that was cancelled before it began.
                operation.completionBlock = { if operation.isCancelled { finish(.failure(CloudKitFailure("operationCancelled"))) } }
                database.add(operation)
            }
        } onCancel: { operation.cancel() }
    }

    // MARK: - Records

    static let recordType = "Blob"
    private static let headerFields = ["size", "sha256"]
    static func id(_ zone: String) -> CKRecordZone.ID { CKRecordZone.ID(zoneName: zone, ownerName: CKCurrentUserDefaultName) }

    static func record(_ new: CloudKitNewRecord, in zone: String) -> CKRecord {
        let record = CKRecord(recordType: recordType, recordID: CKRecord.ID(recordName: new.name, zoneID: id(zone)))
        record["size"] = new.size
        record["sha256"] = new.sha256
        switch new.value {
        case .data(let bytes): record["data"] = bytes
        case .asset(let file): record["asset"] = CKAsset(fileURL: file)
        }
        return record
    }
    static func describe(_ record: CKRecord) -> CloudKitRecord {
        CloudKitRecord(name: record.recordID.recordName, size: record["size"] as? Int ?? 0, lastModified: record.modificationDate ?? Date(), sha256: record["sha256"] as? String)
    }
    static func read(_ record: CKRecord, _ content: CloudKitContent) throws -> CloudKitRecord {
        var read = describe(record)
        let bytes = record["data"] as? Data, asset = (record["asset"] as? CKAsset)?.fileURL
        if case .header = content { return read }
        // An empty object may come back without its field.
        if bytes == nil, asset == nil, read.size > 0 { throw CloudKitFailure("assetFileNotFound", "The record has no content.") }
        switch content {
        case .header: break
        case .bytes: read.bytes = try bytes ?? asset.map { try Data(contentsOf: $0) } ?? Data()
        case .file(let file):
            guard bytes == nil, let asset else { try (bytes ?? Data()).write(to: file, options: .withoutOverwriting); break }
            // The files of CloudKit are quarantined, which must not reach a book. `copyfile` hands that on also when it copies only the data.
            if copyfile(asset.path, file.path, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_EXCL)) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if removexattr(file.path, "com.apple.quarantine", 0) != 0, errno != ENOATTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        return read
    }

    /// The records of a request that failed, from what CloudKit said of each and at the end. Throws when it failed as a whole.
    static func failures(_ failures: [String: CloudKitFailure], of result: Result<Void, any Error>) throws -> [String: CloudKitFailure] {
        guard case .failure(let error) = result else { return failures }
        var all = failures
        if let error = error as? CKError, error.code == .partialFailure {
            for (id, error) in error.partialErrorsByItemID ?? [:] { if let id = id as? CKRecord.ID, all[id.recordName] == nil { all[id.recordName] = CloudKitFailure(error) } }
        }
        if all.isEmpty { throw CloudKitFailure(error) }
        return all
    }
}

extension CloudKitFailure {
    /// From an error of CloudKit, or of the system. For a request about one thing, a partial failure is the failure of that.
    init(_ error: any Error) {
        if let failure = error as? CloudKitFailure { self = failure; return }
        guard let cloudKit = error as? CKError else {
            let error = error as NSError
            self.init("\(error.domain):\(error.code)", error.localizedDescription)
            return
        }
        if cloudKit.code == .partialFailure, let first = cloudKit.partialErrorsByItemID?.values.first { self.init(first); return }
        self.init(Self.name(of: cloudKit.code), cloudKit.localizedDescription, retryAfter: cloudKit.retryAfterSeconds)
    }
    /// The names that the addon of the Electron app gives them, so messages and logs of the two can be compared.
    private static func name(of code: CKError.Code) -> String {
        switch code {
        case .internalError: return "internalError"
        case .partialFailure: return "partialFailure"
        case .networkUnavailable: return "networkUnavailable"
        case .networkFailure: return "networkFailure"
        case .badContainer: return "badContainer"
        case .serviceUnavailable: return "serviceUnavailable"
        case .requestRateLimited: return "requestRateLimited"
        case .missingEntitlement: return "missingEntitlement"
        case .notAuthenticated: return "notAuthenticated"
        case .permissionFailure: return "permissionFailure"
        case .unknownItem: return "unknownItem"
        case .invalidArguments: return "invalidArguments"
        case .serverRecordChanged: return "serverRecordChanged"
        case .serverRejectedRequest: return "serverRejectedRequest"
        case .assetFileNotFound: return "assetFileNotFound"
        case .assetFileModified: return "assetFileModified"
        case .incompatibleVersion: return "incompatibleVersion"
        case .constraintViolation: return "constraintViolation"
        case .operationCancelled: return "operationCancelled"
        case .changeTokenExpired: return "changeTokenExpired"
        case .batchRequestFailed: return "batchRequestFailed"
        case .zoneBusy: return "zoneBusy"
        case .badDatabase: return "badDatabase"
        case .quotaExceeded: return "quotaExceeded"
        case .zoneNotFound: return "zoneNotFound"
        case .limitExceeded: return "limitExceeded"
        case .userDeletedZone: return "userDeletedZone"
        case .accountTemporarilyUnavailable: return "accountTemporarilyUnavailable"
        default: return "ckError\(code.rawValue)"
        }
    }
}
