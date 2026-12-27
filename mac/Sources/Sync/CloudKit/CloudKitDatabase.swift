import Foundation
import ImageFlowSync

/// What the iCloud store asks of CloudKit, and no more: records of one type, `Blob`, in the zones of the user's private database. `SystemCloudKitDatabase`
/// is the real one; the tests have one in memory (mac/Tests/SyncTests/FakeCloudKit.swift).
///
/// Calls answer as CloudKit does, with nothing made up for the store: what is missing is an error (`unknownItem`, `zoneNotFound`), and a request about several
/// records says of each why it failed. Every error is a `CloudKitFailure`. A call is stopped by cancelling its task, and then fails with `operationCancelled`.
public protocol CloudKitDatabase: Sendable {
    func accountStatus() async throws -> CloudKitAccountStatus
    /// The iCloud user in this container. Another Apple ID has another, and another private database.
    func userRecordID() async throws -> String
    /// Yields when CloudKit says that the account changed, which it also says when it did not.
    func accountChanges() -> AsyncStream<Void>
    /// Saves a subscription with silent pushes for every change in the database, replacing the one with this ID.
    func saveSubscription(_ id: String) async throws

    /// Makes a zone; one that is there stays as it is.
    func saveZone(_ zone: String) async throws
    /// Deletes a zone with its records; one that is not there is no error.
    func deleteZone(_ zone: String) async throws
    /// The zones there are, without the default one.
    func zones() async throws -> [String]

    /// Saves new records, at most `CloudKitSyncStore.requestLimit`, never replacing one: a record that exists fails with `serverRecordChanged`. The answer names the records that were not saved. With
    /// `atomically` all are saved or none, and those that were not at fault fail with `batchRequestFailed`.
    func create(_ records: [CloudKitNewRecord], in zone: String, atomically: Bool, progress: (@Sendable (_ fraction: Double) -> Void)?) async throws -> [String: CloudKitFailure]
    /// A record, with what `content` asks for.
    func fetch(_ name: String, in zone: String, _ content: CloudKitContent) async throws -> CloudKitRecord
    /// One page of what changed in a zone since a token, or without one of all it holds. `limit` is the most records the page should have.
    func changes(in zone: String, since token: Data?, limit: Int?) async throws -> CloudKitChanges
    /// Deletes at most `CloudKitSyncStore.requestLimit` records. One that is not there counts as deleted. The answer names those that were not deleted.
    func delete(_ names: [String], in zone: String) async throws -> [String: CloudKitFailure]
}

public enum CloudKitAccountStatus: String, Sendable { case available, noAccount, restricted, temporarilyUnavailable, couldNotDetermine }

/// A record to save. Its fields are those the Electron app writes: `size`, `sha256`, and either `data` or `asset`.
public struct CloudKitNewRecord: Sendable {
    public enum Value: Sendable {
        /// In the record itself, which holds at most 1 MB.
        case data(Data)
        /// Uploaded from a file, which must not change meanwhile.
        case asset(URL)
    }
    public let name: String, value: Value, size: Int, sha256: String
    public init(name: String, value: Value, size: Int, sha256: String) { (self.name, self.value, self.size, self.sha256) = (name, value, size, sha256) }
}

public enum CloudKitContent: Sendable {
    case header
    case bytes
    /// Written to a new file. One that fails may leave part of it.
    case file(URL)
}

public struct CloudKitRecord: Equatable, Sendable {
    public let name: String, size: Int, lastModified: Date, sha256: String?
    /// With `CloudKitContent.bytes`.
    public var bytes: Data?
    public init(name: String, size: Int, lastModified: Date, sha256: String?, bytes: Data? = nil) {
        (self.name, self.size, self.lastModified, self.sha256, self.bytes) = (name, size, lastModified, sha256, bytes)
    }
}

public struct CloudKitChanges: Sendable {
    public let changed: [CloudKitRecord], deleted: [String]
    /// Where this page ends: what the next one, or a later question, starts from.
    public let token: Data?
    public let hasMore: Bool
    public init(changed: [CloudKitRecord], deleted: [String], token: Data?, hasMore: Bool) { (self.changed, self.deleted, self.token, self.hasMore) = (changed, deleted, token, hasMore) }
}

/// An error of CloudKit. `code` is the name of the `CKError`, as the Electron app's addon has it, or `<domain>:<code>` for another error.
public struct CloudKitFailure: Error, Equatable, Sendable {
    public let code: String, message: String
    /// Seconds CloudKit asks to wait.
    public let retryAfter: TimeInterval?
    public init(_ code: String, _ message: String = "", retryAfter: TimeInterval? = nil) {
        (self.code, self.message) = (code, message)
        self.retryAfter = retryAfter.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    /// The same request may work a little later.
    var isRetryable: Bool { ["requestRateLimited", "zoneBusy", "serviceUnavailable", "networkFailure"].contains(code) }
    /// A zone that was never made, was deleted by a Mac that deleted its book, or was deleted by the user in System Settings. All read as holding nothing, and a
    /// write makes the zone again. What keeps this Mac from writing into a database that the user emptied is the identity of the remote (`remote.json`), which is gone too.
    var isMissingZone: Bool { code == "zoneNotFound" || code == "userDeletedZone" }
    var isMissing: Bool { isMissingZone || code == "unknownItem" }

    /// Of a request about several records, the failure that says why it failed: not that of a record that only failed with the others.
    static func cause(of failures: [String: CloudKitFailure]) -> CloudKitFailure? {
        let ordered = failures.sorted { $0.key < $1.key }.map(\.value)
        return ordered.first { $0.code == "serverRecordChanged" } ?? ordered.first { $0.code != "batchRequestFailed" } ?? ordered.first
    }

    /// What the store's caller gets.
    var storeError: SyncStoreError {
        let kind: SyncStoreError.Kind, text: String
        switch code {
        case "notEntitled", "missingEntitlement", "badContainer": (kind, text) = (.unavailable, "iCloud sync is not available in this build of ImageFlow.")
        // CloudKit does not tell the two apart.
        case "notAuthenticated", "noAccount": (kind, text) = (.signIn, "Sign in to iCloud, or turn on iCloud for ImageFlow.")
        case "restricted": (kind, text) = (.unavailable, "iCloud is restricted on this Mac.")
        case "networkUnavailable", "networkFailure": (kind, text) = (.offline, "This Mac is offline.")
        case "serviceUnavailable", "requestRateLimited", "zoneBusy", "temporarilyUnavailable", "accountTemporarilyUnavailable", "couldNotDetermine":
            (kind, text) = (.unavailable, "iCloud is not available at the moment. Sync again later.")
        case "quotaExceeded": (kind, text) = (.full, "iCloud storage full.")
        case "changeTokenExpired": return SyncStoreError(.changeTokenExpired)
        case "userDeletedZone": (kind, text) = (.failed(code: code), "The book’s data was deleted from iCloud.")
        default:
            // CloudKit names records and zones by their description, address in memory included: `Error saving record <CKRecordID: 0x…; recordName=…> to server: record too large`.
            let plain = message.replacingOccurrences(of: #"\s*<CK\w+: [^>]*>"#, with: "", options: .regularExpression), detail = plain.isEmpty ? "" : " " + plain
            (kind, text) = (.failed(code: code), "iCloud reported an error.\(detail) (\(code))")
        }
        return SyncStoreError(kind, text, retryAfter: retryAfter)
    }
}
