import CryptoKit
import Foundation
import ImageFlowBookCore

/// What a clean-up would delete, without having deleted anything (`SyncRemote.planCleanUp`).
public struct CleanUpPlan: Sendable {
    public struct Book: Sendable {
        public let bookID: String
        /// Deleted from sync: all goes that is left of it but the tombstone.
        public let isDeleted: Bool
        public let objects: [StoreEntry]
        public var bytes: Int { objects.reduce(0) { $0 + $1.size } }
    }
    public enum Skipped: Equatable, Sendable {
        /// Something was written within the last hour: a Mac may be in the middle of a push.
        case inUse
        /// A commit or a snapshot has not arrived, or is damaged, so what it names is not known.
        case incomplete
        /// A newer ImageFlow syncs it.
        case newerFormat
        /// The remote is full, so not even the object can be stored that asks for its time. What is left of deleted books can go all the same, and makes room.
        case full
    }
    public internal(set) var books: [Book] = []
    /// Books that were left alone.
    public internal(set) var skipped: [String: Skipped] = [:]
    /// The plan without what it would delete of these books: whoever has them open knows of versions the remote does not have.
    public func leaving(_ inUse: Set<String>) -> CleanUpPlan {
        var plan = self
        for book in books where !book.isDeleted && inUse.contains(book.bookID) { plan.skipped[book.bookID] = .inUse }
        plan.books.removeAll { !$0.isDeleted && inUse.contains($0.bookID) }
        return plan
    }
    public var bytes: Int { books.reduce(0) { $0 + $1.bytes } }
    public var objects: Int { books.reduce(0) { $0 + $1.objects.count } }
}

/// Clean Up (desktop/sync-sweep.ts, with stricter rules). It deletes originals, previews and covers, never a commit, a snapshot or other content, and only those that
///
/// 1. no commit of the book names, the oldest included. Every commit is a latest one or the past of one, so any version can be had back whole;
/// 2. no snapshot names that was stored within the last week, also when its commit is not there (yet);
/// 3. were stored more than a week ago, by the clock of the store;
/// 4. no other book names that lacks them, as a copy that is still to take them over.
///
/// A book is left alone in which anything was stored within the last hour, or of which anything cannot be read. All of that is looked at once more right before it deletes.
///
/// No clock of a Mac counts: what time it is the store says, by an object that is written for that (`probes/<uuid>`) and removed again.
///
/// What remains is a push that names something old that no version names yet, and that this does not see. It stores nothing for what it finds on the remote, nor does a push that is
/// tried again and finds everything there. So on the Mac that pushes the gap is open from the first such find to the commit, which can take minutes, and here from the listing in
/// `unused` to the deletion. What is lost then, the Mac that pushed has. Its next sync sends the same bytes again, or, if it would draw a preview or the cover differently
/// by now, a version that names what it has (`SyncEngine.moveOriginals`).
extension SyncRemote {
    static let cleanUpGrace: TimeInterval = 7 * 24 * 60 * 60, cleanUpQuiet: TimeInterval = 60 * 60
    /// The largest object that is read to see whether it is a snapshot. A manifest has at most 16 MB.
    private static let maximumSnapshotSize = 48 << 20

    /// Deletes nothing.
    public func planCleanUp() async throws -> CleanUpPlan {
        var plan = CleanUpPlan(), time: Date?
        let books = try await books()
        await relist(books)
        for book in books {
            try Task.checkCancellation()
            switch book.state {
            case .newer: plan.skipped[book.bookID] = .newerFormat
            case .deleted:
                let tombstone = try RemoteKey.tombstone(book.bookID), remains = try await objects(book.bookID, full: true).filter { $0.key != tombstone }
                if !remains.isEmpty { plan.books.append(.init(bookID: book.bookID, isDeleted: true, objects: remains)) }
            case .synced:
                do {
                    let now = try await storeTime(&time), unused = try await unused(book.bookID, now)
                    if !unused.isEmpty { plan.books.append(.init(bookID: book.bookID, isDeleted: false, objects: unused)) }
                } catch let reason as LeftAlone { plan.skipped[book.bookID] = reason.why }
            }
        }
        let wanted = try await wantedElsewhere(plan, books)
        plan.books = plan.books.compactMap { book in
            let left = book.isDeleted ? book.objects : book.objects.filter { !wanted.has($0) }
            return left.isEmpty ? nil : .init(bookID: book.bookID, isDeleted: book.isDeleted, objects: left)
        }
        return plan
    }

    /// Deletes what is in the plan, which the user has seen, and still may go. Cut off, it has deleted a part; the next plan has the rest.
    @discardableResult
    public func cleanUp(_ plan: CleanUpPlan) async throws -> (bytes: Int, objects: Int) {
        var bytes = 0, objects = 0, time: Date?
        let books = try await books()
        await relist(books)
        let wanted = try await wantedElsewhere(plan, books)
        for book in plan.books {
            try Task.checkCancellation()
            if book.isDeleted {
                // Asks for the tombstone once more. Nothing of a deleted book is used, also not what came since.
                let removed = try await deleteRemains(book.bookID)
                (bytes, objects) = (bytes + removed.bytes, objects + removed.objects)
                continue
            }
            let planned = Set(book.objects.map(\.key)), gone: [StoreEntry]
            do {
                let now = try await storeTime(&time)
                gone = try await unused(book.bookID, now).filter { planned.contains($0.key) && !wanted.has($0) }
            } catch is LeftAlone { continue }
            try await delete(gone.compactMap { BlobKey($0.key) })
            (bytes, objects) = (bytes + gone.reduce(0) { $0 + $1.size }, objects + gone.count)
        }
        return (bytes, objects)
    }

    /// Which commits there are says what may go. So for that no index counts that was made before.
    private func relist(_ books: [Book]) async { for book in books { await forgetIndex(book.bookID, keepingCommits: true) } }

    private struct LeftAlone: Error { let why: CleanUpPlan.Skipped }

    /// What time it is for the store, asked once. Later it only makes everything look younger. Without an answer nothing is cleaned up.
    private func storeTime(_ known: inout Date?) async throws -> Date {
        if let known { return known }
        let probes = "probes/", probe = probes + UUID().uuidString.lowercased()
        do { try await store.putIfAbsent(probe, .bytes(Data("ImageFlow asks what time it is".utf8))) } catch let error as SyncStoreError where error.kind == .full { throw LeftAlone(why: .full) }
        let object = try? await store.head(probe)
        // Also those of clean-ups that were cut off. What stays, the next one removes.
        let cutOff = (try? await store.list(probes)) ?? []
        let old = cutOff.filter { entry in object.map { $0.lastModified.timeIntervalSince(entry.lastModified) > Self.cleanUpQuiet } ?? false }
        try? await store.delete([probe] + old.map(\.key).filter { $0 != probe })
        try Task.checkCancellation()
        guard let object else { throw SyncStoreError(.unavailable) }
        known = object.lastModified
        return object.lastModified
    }

    /// What a book stores and nothing names, and is old enough to go.
    private func unused(_ bookID: String, _ now: Date) async throws -> [StoreEntry] {
        // The store itself is listed, not an index, and before the commits are read: a commit that comes in between counts.
        let entries = try await objects(bookID, full: true)
        if entries.contains(where: { now.timeIntervalSince($0.lastModified) < Self.cleanUpQuiet }) { throw LeftAlone(why: .inUse) }
        let commits: [CommitHeader]
        do { commits = try await self.commits(bookID) } catch SyncRemoteError.newerFormat { throw LeftAlone(why: .newerFormat) }
        let content = try RemoteKey.book(bookID) + BookFolder.content.rawValue + "/"
        // What is lacking may be a version that names something.
        guard try Self.isWhole(commits, entries, bookID) else { throw LeftAlone(why: .incomplete) }

        var left: [(entry: StoreEntry, blob: BlobKey)] = entries.compactMap { entry in
            guard now.timeIntervalSince(entry.lastModified) >= Self.cleanUpGrace, let blob = BlobKey(entry.key), blob.isSweepable else { return nil }
            return (entry, blob)
        }
        let covers = Set(commits.compactMap(\.coverDigest))
        left.removeAll { $0.blob.folder == .covers && $0.blob.digest.map(covers.contains) != false }
        // Only compiled template bundles of the latest versions stay; older ones are derived caches that can be rebuilt from content.
        let tips = Set(CommitHeader.tips(of: commits).map(\.stateDigest))
        var activeTemplates: Set<String> = []
        // Mostly nothing is left here, and no snapshot has to be read. Else the latest come first, which name the most.
        var known = Set(commits.map(\.stateDigest)), read: Set<String> = []
        for commit in commits.sorted(by: { $0.createdAt > $1.createdAt }) where !left.isEmpty && read.insert(commit.stateDigest).inserted {
            try Task.checkCancellation()
            guard let snapshot = try await snapshot(commit.stateDigest, of: bookID) else { throw LeftAlone(why: .incomplete) }
            let named = Named(snapshot)
            left.removeAll { named.has($0.blob) }
            if tips.contains(commit.stateDigest), left.contains(where: { $0.blob.folder == .bundles }) {
                if let hash = try await templateHash(of: snapshot.content, in: bookID) { activeTemplates.insert(hash) }
            }
            known.formUnion(snapshot.content.entries.compactMap(\.value.string))
        }
        if !activeTemplates.isEmpty {
            left.removeAll { $0.blob.folder == .bundles && activeTemplates.contains(String($0.blob.name.prefix(64))) }
        }
        guard !left.isEmpty else { return [] }
        // A push stores its snapshot before its commit, which may be under way for long.
        for entry in entries where StoreKey.has(entry.key, prefix: content) && now.timeIntervalSince(entry.lastModified) < Self.cleanUpGrace {
            let digest = String(entry.key.dropFirst(content.count))
            guard !known.contains(digest) else { continue }
            try Task.checkCancellation()
            guard entry.size <= Self.maximumSnapshotSize else { throw LeftAlone(why: .incomplete) }
            // Mostly it is a text or a file.
            guard let snapshot = try await snapshot(digest, of: bookID) else { continue }
            let named = Named(snapshot)
            left.removeAll { named.has($0.blob) }
            if left.contains(where: { $0.blob.folder == .bundles }), let hash = try await templateHash(of: snapshot.content, in: bookID) {
                left.removeAll { $0.blob.folder == .bundles && String($0.blob.name.prefix(64)) == hash }
            }
        }
        return left.map(\.entry)
    }
    /// The `TemplateFiles.templateHash` of a snapshot's `template/` files, computed from their content blobs. Throws `.incomplete` if any template file cannot be read.
    private func templateHash(of content: JObject, in bookID: String) async throws -> String? {
        let prefix = "template/"
        var files: [(path: String, digest: String)] = []
        for (path, value) in content.entries where path.hasPrefix(prefix) {
            guard let digest = value.string else { continue }
            files.append((String(path.dropFirst(prefix.count)), digest))
        }
        guard files.contains(where: { $0.path == "index.tsx" }) else { return nil }
        files.sort { $0.path.utf16.lexicographicallyPrecedes($1.path.utf16) }
        var hash = SHA256()
        for (path, digest) in files {
            try Task.checkCancellation()
            guard let bytes = try await blob(.content(bookID, digest: digest)) else { throw LeftAlone(why: .incomplete) }
            hash.update(data: Data((path + "\0" + String(bytes.count) + "\0").utf8))
            hash.update(data: bytes)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    /// nil when it is not there, or is no snapshot.
    private func snapshot(_ digest: String, of bookID: String) async throws -> StateBlob? {
        do { return try await blob(.content(bookID, digest: digest)).map { try StateBlob.read(Array($0), digest: digest) } } catch SyncFormatError.newer { throw LeftAlone(why: .newerFormat) }
        catch is SyncFormatError { return nil } catch SyncRemoteError.damaged { return nil }
    }

    /// What a snapshot names: by the digest of the original alone, whatever extension it is stored with.
    private struct Named {
        let originals: Set<String>, previews: Set<String>
        init(_ snapshot: StateBlob) {
            originals = Set(snapshot.originals.entries.map(\.value.digest))
            previews = Set(snapshot.previews.entries.map(\.key))
        }
        func has(_ blob: BlobKey) -> Bool {
            let digest = String(blob.name.prefix(64))
            switch blob.folder {
            case .originals: return originals.contains(digest)
            case .proxies: return previews.contains(digest)
            default: return false
            }
        }
    }

    private struct Wanted {
        /// By digest. nil when it cannot be told, and every original stays.
        var originals: Set<String>?
        func has(_ entry: StoreEntry) -> Bool {
            guard let blob = BlobKey(entry.key), blob.folder == .originals else { return false }
            return originals?.contains(String(blob.name.prefix(64))) ?? true
        }
    }
    /// The originals that the latest versions of any book name and that this book does not have: a copy of a book takes them over from the one it was made of.
    private func wantedElsewhere(_ plan: CleanUpPlan, _ books: [Book]) async throws -> Wanted {
        let hasOriginals = plan.books.contains { book in !book.isDeleted && book.objects.contains { BlobKey($0.key)?.folder == .originals } }
        guard hasOriginals else { return Wanted(originals: []) }
        var wanted: Set<String> = []
        for book in books {
            if book.state == .newer { return Wanted(originals: nil) }
            guard book.state == .synced else { continue }
            do {
                let there = Set(try await objects(book.bookID, in: .originals, full: true).map { $0.key.split(separator: "/").last.map { String($0.prefix(64)) } ?? "" })
                for tip in try await tips(book.bookID) {
                    guard let snapshot = try await snapshot(tip.stateDigest, of: book.bookID) else { return Wanted(originals: nil) }
                    wanted.formUnion(Named(snapshot).originals.subtracting(there))
                }
            } catch SyncRemoteError.newerFormat { return Wanted(originals: nil) } catch is LeftAlone { return Wanted(originals: nil) }
        }
        return Wanted(originals: wanted)
    }
}
