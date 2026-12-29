import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// What goes when a book is deleted from the remote, as the remote is now, for the app to say before.
public struct SyncDeletionWarning: Sendable {
    /// Of the version this Mac last synced: the photos, by ID, whose original it does not have. `SyncEngine.fetchOriginals` gets them; those that no other Mac has are lost else.
    public internal(set) var originalsNotHere: [String] = []
    /// The latest versions on the remote that are not in the book here.
    public internal(set) var versionsNotHere: [SyncDivergence.Version] = []
    /// The photos of those versions, by ID, whose original this Mac does not have. It gets them only once it has synced.
    public internal(set) var originalsOfVersions: [String] = []
    /// The versions, by commit, that the remote lists and that cannot be read: their files are damaged, or have not all arrived.
    var unread: Set<String> = []
    /// Something of the book on the remote cannot be read, or has not arrived: there may be more than is said here.
    public internal(set) var isIncomplete = false
    /// Whether this Mac syncs, or synced, the book with this remote. Else its own book has no part in the deletion.
    public internal(set) var isSyncedHere = false
    let remoteID: String

    init(remoteID: String) { self.remoteID = remoteID }

    /// Whether nothing would go that was not said.
    func covers(_ now: SyncDeletionWarning) -> Bool {
        func holds(_ said: [String], _ all: [String]) -> Bool { Set(said).isSuperset(of: all) }
        return remoteID == now.remoteID && isSyncedHere == now.isSyncedHere && holds(versionsNotHere.map(\.id), now.versionsNotHere.map(\.id)) && holds(originalsNotHere, now.originalsNotHere)
            && holds(originalsOfVersions, now.originalsOfVersions) && unread.isSuperset(of: now.unread) && (isIncomplete || !now.isIncomplete)
    }
}

private extension SyncDeletionWarning {
    /// `commits`: those that can be read. The deletion takes all that the remote lists.
    mutating func look(for commits: [CommitHeader], of bookID: String, on remote: SyncRemote) async throws {
        // The store itself, not the key index: nothing may go that the user was not told of.
        let listed = try await remote.objects(bookID, in: .snapshots, full: true)
        unread = try SyncRemote.unread(commits, listed, bookID)
        if try !SyncRemote.isWhole(commits, listed, bookID) { isIncomplete = true }
    }
}

extension SyncEngine {
    /// Asks the remote, and throws when it cannot be asked.
    public func deletionWarning() async throws -> SyncDeletionWarning {
        guard let bookID = await session.bookID else { throw SyncEngineError.notSynced }
        var warning = SyncDeletionWarning(remoteID: try await remote.identity())
        let record = try await session.syncRecord()
        let synced = record.remoteID == warning.remoteID ? record.lastSynced : nil
        warning.isSyncedHere = record.remoteID == warning.remoteID && record.hasHistory
        let commits = try await remote.commits(bookID), history = CommitHistory(commits.map(\.commit)), revision = try await localBook().revision
        let book = await session.current.snapshot, index = try JSONParser.parse(Array(book.photos)).object ?? JObject()
        let here = Set((await pictures?.here().files ?? [:]).values.map(\.digest))
        let places = Dictionary(uniqueKeysWithValues: index.keys.compactMap { photo in PushedFacts.place(of: index.object(photo)).map { (ExactString(photo), $0) } })
        func isMissing(_ photo: String) -> Bool {
            places[ExactString(photo)].map { !FileManager.default.fileExists(atPath: book.folder.appendingPathComponent($0).path) } ?? false
        }

        var last: StateBlob?
        if let synced {
            do { last = try await snapshot(synced.stateDigest, of: bookID) } catch is SyncFormatError { warning.isIncomplete = true }
            warning.originalsNotHere = (last?.originals.keys ?? []).filter { isMissing($0) }.sorted()
        }
        let tips = CommitHeader.tips(of: commits)
        try await warning.look(for: commits, of: bookID, on: remote)
        var others: Set<String> = []
        for tip in tips {
            if let synced, tip.commitID == synced.commitId || history.isAncestor(ExactString(tip.commitID), of: ExactString(synced.commitId)) { continue }
            if tip.bookStateRevision != revision { warning.versionsNotHere.append(.init(id: tip.commitID, title: tip.title.text, savedAt: SyncTime.date(tip.createdAt), mac: nil)) }
            let blob: StateBlob
            do { blob = try await snapshot(tip).blob } catch is SyncFormatError {
                warning.isIncomplete = true
                continue
            }
            for (photo, original) in blob.originals.entries where !here.contains(original.digest) {
                // The file of this photo is that original, unless another Mac has replaced it since.
                let isSame = last?.originals[photo]?.digest == original.digest
                if isSame ? isMissing(photo) && !warning.originalsNotHere.contains(photo) : true { others.insert(photo) }
            }
        }
        warning.originalsOfVersions = others.sorted()
        return warning
    }

    /// Of a book that this Mac does not have: all of its versions are news here.
    public static func deletionWarning(of bookID: String, on remote: SyncRemote) async throws -> SyncDeletionWarning {
        var warning = SyncDeletionWarning(remoteID: try await remote.identity())
        let commits = try await remote.commits(bookID)
        try await warning.look(for: commits, of: bookID, on: remote)
        warning.versionsNotHere = CommitHeader.tips(of: commits).map { .init(id: $0.commitID, title: $0.title.text, savedAt: SyncTime.date($0.createdAt), mac: nil) }
        return warning
    }
    public static func delete(_ bookID: String, from remote: SyncRemote, after warning: SyncDeletionWarning, now: Date) async throws {
        guard try await warning.covers(deletionWarning(of: bookID, on: remote)) else { throw SyncEngineError.warningOutdated }
        try await remote.deleteBook(bookID, now: now)
    }

    /// The photos of the book, by ID, whose original belongs into its folder and is not there, whatever remote has it. Asks no remote.
    public static func missingOriginals(of session: BookSession) async -> [String] {
        let book = await session.current.snapshot
        guard let index = (try? JSONParser.parse(Array(book.photos)))?.object else { return [] }
        return index.keys.filter { photo in
            PushedFacts.place(of: index.object(photo)).map { !FileManager.default.fileExists(atPath: book.folder.appendingPathComponent($0).path) } ?? false
        }.sorted()
    }
}
