import Foundation
import ImageFlowSync
import ImageFlowSyncCloudKit
import ImageFlowSyncSchedule
import ImageFlowSyncSetup

/// The storage that the setting names, as it is now: what `SyncScheduler.use` gets.
///
/// A folder is there from the start: while its disk is away every sync fails, says so, and is tried again. iCloud has to be asked first whose it is, which can fail for as long as the Mac
/// is offline or nobody is signed in: `isToRetry` then says that asking again may help.
public struct SyncConnection: Sendable {
    public let storage: SyncStorage
    /// Of iCloud, once an account is there: for `subscribe` and `accountChanges`.
    public let cloud: CloudKitSyncStore?
    public let isToRetry: Bool

    private init(_ storage: SyncStorage, _ cloud: CloudKitSyncStore? = nil, isToRetry: Bool = false) { (self.storage, self.cloud, self.isToRetry) = (storage, cloud, isToRetry) }

    public static let notSetUp = "Sync is not set up."
    public static let noICloud = "iCloud sync is not available in this build of ImageFlow, so sync is off on this Mac."

    /// Whether this build may use iCloud at all.
    public static var hasICloud: Bool { CloudKitEntitlements.ofThisProcess() != nil }

    /// For the log: a build signed for development has a database of its own (docs/development/icloud-sync-test.md), which is not to be mistaken for the user's.
    public static var iCloudName: String { iCloudName(CloudKitEntitlements.ofThisProcess()?.environment) }
    static func iCloudName(_ environment: String?) -> String { environment.map { $0 == "Production" ? "iCloud" : "iCloud, \($0) environment" } ?? "iCloud" }

    /// The one of these that a book synced with (`SyncRecord.remoteID`), if it can be reached now. Nothing is written there.
    public static func remote(_ remoteID: String, among settings: [SyncSetting]) async -> SyncRemote? {
        for setting in settings {
            if case .ready(let remote, _) = await to(setting).storage, (try? await remote.identityIfAny()) == remoteID { return remote }
        }
        return nil
    }

    /// `before`: the connection there was to the same setting. What it knew of the storage is kept if that is still the same. `keeping`: a folder of the app's own for what
    /// iCloud has said of each book, for the next start (`FileRemoteCache`). A folder as storage has no change feed, and is listed each time. `open` makes the store of iCloud, and throws without entitlements.
    public static func to(_ setting: SyncSetting?, before: SyncConnection? = nil, keeping: URL? = nil, open: () throws -> CloudKitSyncStore = { try .iCloud() }) async -> SyncConnection {
        switch setting {
        case nil: return SyncConnection(.none(reason: notSetUp))
        case .folder(let folder): return before ?? SyncConnection(.ready(SyncRemote(FolderStore(root: folder, isExpected: true)), account: nil))
        case .iCloud:
            let store: CloudKitSyncStore
            do { store = try before?.cloud ?? open() } catch { return SyncConnection(.none(reason: noICloud)) }
            do {
                try await store.checkAccount()
                let user = try await store.userRecordID()
                if let before, case .ready(_, user) = before.storage { return before }
                let cache: any RemoteCache = keeping.map { FileRemoteCache($0, account: user) } ?? MemoryRemoteCache()
                return SyncConnection(.ready(SyncRemote(store, cache: cache, beforeCommit: store.accountCheck(for: user)), account: user), store)
            } catch {
                // One that was connected and cannot be asked just now is no other: its syncs say what is wrong.
                if let before, case .ready = before.storage, (error as? SyncStoreError)?.kind == .offline { return before }
                return SyncConnection(.none(reason: error.localizedDescription), store, isToRetry: true)
            }
        }
    }
}

/// Keeps attempts to connect from piling up behind a slow one: what asks for another meanwhile, such as each switch to the app, is one more attempt at its end.
public struct ConnectionAttempts: Sendable {
    private var running = 0, isWanted = false
    public init() {}
    public mutating func began() { running += 1 }
    /// Whether to ask the storage again now.
    public mutating func mayBegin() -> Bool {
        if running > 0 { isWanted = true }
        return running == 0
    }
    /// Whether to do so after the last one that ran.
    public mutating func ended() -> Bool {
        running -= 1
        guard running == 0, isWanted else { return false }
        isWanted = false
        return true
    }
}
