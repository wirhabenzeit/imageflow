import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency

// What a sync engine asks of an open book, beside `BookSession.takeIn`: the book as it is saved, the record of its sync on this Mac, and what is needed to go on
// with a pull whose staged files are lost. The engine is `SyncEngine` of `ImageFlowSync`.

/// A book as it is on the disk at one time (`BookSession.savedBook`).
public struct SavedBook: Sendable {
    public let folder: URL
    public let project: Data, photos: Data
    /// The texts and files that `project.json` has in the book's folder, and every file of the template.
    public let files: [String: FileReading], template: [String: FileReading]
    /// `assets-meta.json` and `mirror.json`; nil where they are not there, or cannot be read. They are derived.
    public let facts: Data?, mirror: Data?
    /// Which state of the session this is, where a session read it; nil when the disk has none of its states.
    public internal(set) var revision: BookRevision?

    init(_ url: URL, _ documents: [String: Data], owned: (Data) throws -> [String]) throws {
        guard let project = documents[BookPath.project], let photos = documents[BookPath.photos] else { throw BookError.notABook("A manifest is missing.") }
        let content = try BookContent.read(url.path, owned: owned(project))
        (folder, self.project, self.photos, files, template) = (url, project, photos, content.files, content.template)
        facts = try? BookFiles.read(url.path + "/" + PictureFactsFile.name, maximum: PictureFactsFile.maximumSize)
        mirror = try? BookFiles.read(url.path + "/" + BookMirror.index, maximum: 4 << 20)
    }

    /// A copy of a book (`BookSession.copy`) as its files are, before the original is written over: the disk has them when this returns. `project` has the `id` of
    /// the original in place of the copy's own, so both have one state revision if they are the same.
    public static func ofCopy(_ folder: URL, as id: String, ownedFiles: @escaping @Sendable (Data) throws -> [String]) async throws -> SavedBook {
        try await offMain { try flushed(folder, as: id, ownedFiles) }
    }
    static func flushed(_ folder: URL, as id: String, _ ownedFiles: (Data) throws -> [String]) throws -> SavedBook {
        var documents = try BookDisk.read(folder).documents
        documents[BookPath.project] = documents[BookPath.project].map { BookFormat.with(id: id, $0) }
        let book = try SavedBook(folder, documents, owned: ownedFiles)
        // All of it, the originals too: it may be the only copy.
        func flush(_ folder: String) throws {
            for name in try BookFiles.names(in: folder) where !BookPath.ignores(name) {
                let path = folder + "/" + name, info = try BookFiles.info(path)
                if BookFiles.isDirectory(info) { try flush(path) } else if BookFiles.isRegular(info) { try BookFiles.syncFile(path) }
            }
            try BookFiles.syncDirectory(folder)
        }
        try flush(folder.path)
        try BookFiles.syncDirectory(folder.deletingLastPathComponent().path)
        return book
    }
}

/// How a book syncs on this Mac: `sync.json`, in the form of Electron's `syncStateSchema`.
public struct SyncRecord: Equatable, Sendable {
    /// A pull of the app before this one that was given up when the book was opened (`FormerApp.resumePull`): the book is as far as that got.
    public struct Abandoned: Codable, Equatable, Sendable {
        public let targetCommit: String, error: String, at: String
        /// The state the book had then. While it still has it, there is nothing of the user's in it that is nowhere else.
        public let bookStateRevision: String?
        public let conflictCopy: String?
        /// The user has not been told yet.
        public let atOpen: Bool?
    }
    /// The book that this one is a copy of, and the originals it had last synced: they need not be uploaded again for the copy, only copied on the remote.
    public struct CopySource: Codable, Equatable, Sendable {
        public struct Original: Codable, Equatable, Sendable { public let digest: String, ext: String }
        public let bookId: String, remoteId: String
        /// By photo.
        public let originals: [String: Original]
    }
    public var remoteID: String?, isEnabled: Bool?
    /// Whose remote it is, where the storage has accounts (`SyncStorage.ready`). Electron does not write it.
    public var account: String?
    public var startsWith: String?
    public var lastSynced: SyncedRecord?
    public var abandoned: Abandoned?
    /// Only for the remote it names (`copySource`). It goes once the copy has these originals.
    public var copiedFrom: CopySource?
    /// The user took the book off the list of those that sync, as it was not to be found. It is on it again once it is opened (`Change.listed`).
    public var isUnlisted = false
    /// It has begun to sync with a remote on this Mac, and was not stopped.
    public var syncsHere: Bool { remoteID != nil && isEnabled != false }
    public var copySource: CopySource? { copiedFrom.flatMap { $0.remoteId == remoteID ? $0 : nil } }

    public enum Change: Sendable {
        /// The book syncs with this remote from now on, which is this account's.
        case start(remoteID: String, account: String? = nil)
        /// The same as `start`, and the record forgets what the book synced before: it has a history of its own from here on.
        case startAnew(remoteID: String, account: String? = nil)
        /// It does not sync on this Mac. What it last synced stays known.
        case stop
        /// The book, as it is or was, is this version on the remote.
        case synced(SyncedRecord)
        /// The user was told of the pull that was given up.
        case toldOfAbandoned
        /// The remote has the originals of `copiedFrom` for this book, too.
        case tookOriginals
        /// See `isUnlisted`.
        case unlisted, listed
    }

    /// nil when there is none. Throws for one that is damaged, or of a newer version: the book does not sync then.
    static func read(_ state: StateFolder) throws -> SyncRecord? {
        guard let bytes = try state.bytes(PullPlan.recordName) else { return nil }
        // Electron leaves out what is empty.
        struct Synced: Decodable {
            let commitId: String, bookId: String?, bookStateRevision: String, stateDigest: String
            let photoDigests: [String: String], localDigests: [String: String]?, localKeys: [String: String]?
        }
        struct File: Decodable { let version: Int, remoteId: String?, account: String?, enabled: Bool?, startWith: String?, lastSynced: Synced?, abandoned: Abandoned?, unlisted: Bool? }
        if let version = JSONObject(bytes)?.number("version"), version > 1 {
            throw BookError.unreadable(file: "sync.json", reason: "A newer version of ImageFlow wrote this book’s sync record.")
        }
        // Without it the originals are uploaded: a damaged one is no reason not to sync.
        struct Copied: Decodable { let copiedFrom: CopySource? }
        let copied = (try? JSONDecoder().decode(Copied.self, from: bytes))?.copiedFrom
        guard let file = try? JSONDecoder().decode(File.self, from: bytes), file.version == 1 else { throw BookError.unreadable(file: "sync.json", reason: "This book’s sync record is damaged.") }
        let synced = file.lastSynced.map {
            SyncedRecord(commitId: $0.commitId, bookId: $0.bookId, bookStateRevision: $0.bookStateRevision, stateDigest: $0.stateDigest, photoDigests: $0.photoDigests,
                         localDigests: $0.localDigests ?? [:], localKeys: $0.localKeys ?? [:], localProps: PullPlan.marks(of: bytes, in: state))
        }
        if let synced, !synced.isWellFormed { throw BookError.unreadable(file: "sync.json", reason: "This book’s sync record is damaged.") }
        return SyncRecord(remoteID: file.remoteId, isEnabled: file.enabled, account: file.account, startsWith: file.startWith, lastSynced: synced, abandoned: file.abandoned, copiedFrom: copied, isUnlisted: file.unlisted == true)
    }

    /// What the record of a copy of this book begins with, as this Mac knows it without the remote; nil for a book that does not sync, or has synced no originals.
    static func ofCopy(of documents: [String: Data], in state: StateFolder) -> Data? {
        guard let record = try? read(state), record.isEnabled != false, let remoteID = record.remoteID, let synced = record.lastSynced,
              let bookID = synced.bookId ?? documents[BookPath.project].flatMap(BookFormat.id), let photos = documents[BookPath.photos].flatMap(JSONObject.init) else { return nil }
        var originals: [String: CopySource.Original] = [:]
        for (id, digest) in synced.photoDigests {
            guard let photo = photos.object(id), !photo.isTrue("linked"), let path = photo.string("path"), path.hasPrefix("photos/") else { continue }
            let name = path.split(separator: "/").last ?? "", ext = name.lastIndex(of: ".").map { name[$0...].lowercased() } ?? ""
            originals[id] = CopySource.Original(digest: digest, ext: ext)
        }
        guard !originals.isEmpty, let source = try? JSONEncoder().encode(CopySource(bookId: bookID, remoteId: remoteID, originals: originals)) else { return nil }
        return try? PullPlan.changing(nil, setting: ("copiedFrom", source), removing: [])
    }

    /// The disk has the change when this returns; when it throws, there is the old record or the new one.
    static func apply(_ change: Change, in state: StateFolder) throws {
        let file = try state.bytes(PullPlan.recordName)
        switch change {
        case .start(let remoteID, let account):
            var record = try PullPlan.changing(file, setting: ("enabled", Data("true".utf8)), removing: ["startWith", "account"])
            record = try PullPlan.changing(record, setting: ("remoteId", JSONObject.quoted(remoteID)), removing: [])
            if let account { record = try PullPlan.changing(record, setting: ("account", JSONObject.quoted(account)), removing: []) }
            try PullPlan.store(record, marks: PullPlan.marks(of: file, in: state), in: state)
        case .startAnew(let remoteID, let account):
            // A pull that is not finished is not forgotten: the folder is half of one version and half of another until it is.
            if let file, let record = JSONObject(file), record.has("pull") || record.has("abandoned") { throw BookError.unfinishedSync }
            var record = try PullPlan.changing(file, setting: ("enabled", Data("true".utf8)), removing: ["startWith", "account", "lastSynced"])
            record = try PullPlan.changing(record, setting: ("remoteId", JSONObject.quoted(remoteID)), removing: [])
            if let account { record = try PullPlan.changing(record, setting: ("account", JSONObject.quoted(account)), removing: []) }
            try PullPlan.store(record, marks: [:], in: state)
        case .stop:
            try PullPlan.store(PullPlan.changing(file, setting: ("enabled", Data("false".utf8)), removing: ["startWith"]), marks: PullPlan.marks(of: file, in: state), in: state)
        case .synced(let record):
            guard record.isWellFormed else { throw BookError.unreadable(file: "sync.json", reason: "The new sync record has no valid form.") }
            try PullPlan.store(record, removing: ["abandoned"], in: state)
        case .toldOfAbandoned:
            guard let abandoned = file.flatMap(JSONObject.init)?.object("abandoned"), abandoned.has("atOpen") else { return }
            let told = PullPlan.object(abandoned.ordered.filter { $0.key != "atOpen" })
            try PullPlan.store(PullPlan.changing(file, setting: ("abandoned", told), removing: []), marks: PullPlan.marks(of: file, in: state), in: state)
        case .tookOriginals:
            guard let file, let record = JSONObject(file), record.has("copiedFrom") else { return }
            try PullPlan.store(PullPlan.changing(file, setting: ("version", Data("1".utf8)), removing: ["copiedFrom"]), marks: PullPlan.marks(of: file, in: state), in: state)
        case .unlisted:
            guard let file else { return }
            try PullPlan.store(PullPlan.changing(file, setting: ("unlisted", Data("true".utf8)), removing: []), marks: PullPlan.marks(of: file, in: state), in: state)
        case .listed:
            guard let file, let record = JSONObject(file), record.has("unlisted") else { return }
            try PullPlan.store(PullPlan.changing(file, setting: ("version", Data("1".utf8)), removing: ["unlisted"]), marks: PullPlan.marks(of: file, in: state), in: state)
        }
    }
}

/// A pull of this Mac's own that cannot be finished, as staged files are gone (`BookSession.lostFiles`).
public struct LostFiles: Sendable {
    public let version: SyncedRecord
    /// Where they go, each under its digest.
    public let staging: URL
    /// The digests that are lacking.
    public let digests: Set<String>
    /// Of those, the manifests', which are on no remote: what they are made from, and the digest each has to have.
    public let project: String?, photos: String?
    /// The manifests that are in the folder now.
    public let here: (project: Data, photos: Data)?

    /// nil when nothing is lost.
    init?(_ plan: PullPlan, in state: StateFolder, folder: String) throws {
        staging = state.url.appendingPathComponent(PullPlan.stagedName, isDirectory: true)
        version = plan.synced
        var lost: Set<String> = []
        for digest in (plan.resources + plan.documents).compactMap(\.after) {
            let place = staging.path + "/" + digest
            let isThere = try BookFiles.infoIfPresent(place).map(BookFiles.isRegular) == true && BookContent.digest(of: place) == digest
            if !isThere { lost.insert(digest) }
        }
        guard !lost.isEmpty else { return nil }
        digests = lost
        func digest(_ path: String) -> String? { plan.documents.first { $0.path == path }?.after.flatMap { lost.contains($0) ? $0 : nil } }
        (project, photos) = (digest(BookPath.project), digest(BookPath.photos))
        if let project = try BookDisk.manifest(BookPath.project, in: folder), let photos = try BookDisk.manifest(BookPath.photos, in: folder) { here = (project, photos) } else { here = nil }
    }
}

extension BookSession {
    /// How the book syncs on this Mac; an empty record for one that never did.
    public func syncRecord() async throws -> SyncRecord { try await withState { try SyncRecord.read($0) ?? SyncRecord() } }
    public func change(syncRecord change: SyncRecord.Change) async throws { try await withState { try SyncRecord.apply(change, in: $0) } }

    private static let sentName = "sync/push.json"
    /// What the engine wrote down of a commit before it sent it, until it is known what became of that.
    public func sentNote() async throws -> Data? { try await withState { try $0.bytes(Self.sentName) } }
    /// The disk has it when this returns.
    public func write(sentNote: Data?) async throws {
        try await withState { state in
            if let sentNote { try PullPlan.replaceDurably(state, Self.sentName, with: sentNote) } else { BookFiles.remove(state.path + "/" + Self.sentName) }
        }
    }

    /// Where this Mac has the book with this `bookId`, and how it syncs here, without opening it; nil for a book it does not have, or whose disk is not connected.
    public static func known(_ bookID: String, locations: BookLocations) async throws -> (folder: URL, record: SyncRecord)? {
        try await offMain {
            guard UUID(uuidString: bookID) != nil, let state = try StateFolder(existing: BookClaim.url(bookID, locations)), let home = try BookHome.read(state), home.creating == nil,
                  case .at(let path) = try home.folder.place(lastSeen: home.path) else { return nil }
            return (URL(fileURLWithPath: path, isDirectory: true), try SyncRecord.read(state) ?? SyncRecord())
        }
    }
    /// A book that syncs on this Mac, by its state here.
    public struct Syncing: Equatable, Sendable {
        public let bookID: String
        /// Where it is now, also if it was moved while nobody looked. If it is not found, where it was last seen.
        public let folder: URL
        /// False for one that is gone or in the Trash, or whose disk is not connected.
        public let isFound: Bool
    }
    /// The books that sync on this Mac, without opening them; the one that was last noted is the first. The state of each says so, and which folder it is of: no list of paths that a move would make wrong.
    /// One whose state cannot be read is left out, as it does not sync either.
    public static func syncing(locations: BookLocations) async -> [Syncing] {
        let found = try? await offMain { () -> [Syncing] in
            let books = locations.books
            guard try BookFiles.infoIfPresent(books.path) != nil else { return [] }
            return try BookFiles.names(in: books.path).compactMap { name -> (book: Syncing, noted: Int64)? in
                // Others are kept for an answer of the user.
                guard UUID(uuidString: name) != nil, let state = try? StateFolder(existing: books.appendingPathComponent(name, isDirectory: true)),
                      let record = try? SyncRecord.read(state), record.syncsHere, !record.isUnlisted, let home = try? BookHome.read(state), home.creating == nil,
                      let noted = try? BookFiles.info(state.path + "/" + BookHome.name).st_mtimespec else { return nil }
                var place = home.path, isFound = false
                if case .at(let path)? = try? home.folder.place(lastSeen: home.path.isEmpty ? nil : home.path) { (place, isFound) = (path, true) }
                guard !place.isEmpty else { return nil }
                return (Syncing(bookID: name.lowercased(), folder: URL(fileURLWithPath: place, isDirectory: true), isFound: isFound), nanoseconds(noted))
            }.sorted { $0.noted > $1.noted }.map(\.book)
        }
        return found ?? []
    }
    /// Takes a book that is not to be found off that list. Nothing else of it changes: if it comes back and is opened, it syncs on.
    public static func unlist(_ bookID: String, locations: BookLocations) async throws {
        try await offMain {
            guard UUID(uuidString: bookID) != nil, let state = try StateFolder(existing: BookClaim.url(bookID, locations)) else { return }
            try SyncRecord.apply(.unlisted, in: state)
        }
    }
    /// The `bookId` and the title in a folder, as they were saved last; nil where there is no book.
    public static func names(in folder: URL) async -> (id: String?, title: String)? {
        try? await offMain {
            guard let project = try BookDisk.manifest(BookPath.project, in: folder.path), let object = JSONObject(project) else { return nil }
            return (BookFormat.id(of: project), object.string("title") ?? "")
        }
    }

    /// For a book that `open` refuses with `unfinishedSync`: what is lacking to finish a pull of this Mac's own; nil when it is something else. Whoever has the remote
    /// puts the files into `LostFiles.staging` and opens the book again.
    public static func lostFiles(of folder: URL, locations: BookLocations) async throws -> LostFiles? {
        try await offMain {
            let path = try BookFiles.realPath(folder.path)
            guard let (state, _) = try BookClaim.existing(path, locations), let plan = try PullPlan.marked(in: state) else { return nil }
            return try LostFiles(plan, in: state, folder: path)
        }
    }
    /// Writes a file that is staged for a pull: only bytes that have the digest.
    public static func stage(_ bytes: Data, as digest: String, in staging: URL) async throws {
        try await offMain {
            guard BookFiles.digest(bytes) == digest else { throw SyncRefusal.notStaged([digest]) }
            try BookFiles.makeFolder(staging.path, mode: 0o700)
            let place = staging.path + "/" + digest, staged = staging.path + "/" + BookFiles.newName() + ".tmp"
            try BookFiles.writeDurably(bytes, to: staged)
            let code = try BookFiles.move(staged, place)
            guard code == 0 else { throw BookFiles.failure("Staging", place, code) }
        }
    }
}
