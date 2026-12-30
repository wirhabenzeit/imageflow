import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules

/// The book on this Mac, as one step of a sync sees it: saved, read from the disk, and with what is known of its pictures.
struct LocalBook {
    let saved: SavedBook, id: String
    let state: SyncState
    /// `assets-meta.json` and `mirror.json`, by photo and by source.
    let facts: JObject, mirror: JObject
    let pictures: SyncPicturesHere
    var revision: String { state.revision }
    /// Whether this is the state that a commit names, of either version of the format.
    func isNamed(by revision: String) -> Bool { state.isNamed(by: revision) }
    var title: String { state.project.string("title") ?? "" }

    /// Throws `SnapshotRefused.unreadable` when a file of the book could not be read: without it the book would look as if the file had been removed.
    init(_ saved: SavedBook, id: String, pictures: SyncPicturesHere) throws {
        (self.saved, self.id, self.pictures) = (saved, id, pictures)
        state = try Self.state(saved)
        facts = PushedFacts.read(saved.facts.map(Array.init))
        mirror = MirrorReadings.read(saved.mirror.map(Array.init))
    }
    static func state(_ saved: SavedBook) throws -> SyncState {
        func readings(_ files: [String: ContentReading]) -> [ExactString: FileReading] {
            Dictionary(files.map { path, reading in
                switch reading {
                case .digest(let digest): return (ExactString(path), .digest(digest))
                case .missing: return (ExactString(path), .missing)
                case .danglingLink: return (ExactString(path), .danglingLink)
                case .unreadable: return (ExactString(path), .unreadable)
                }
            }) { one, _ in one }
        }
        return try SyncState.read(project: Array(saved.project), photos: Array(saved.photos), files: readings(saved.files), template: readings(saved.template))
    }
    /// The texts and files a `project.json` has in the book's folder.
    @Sendable static func ownedFiles(_ project: Data) throws -> [String] { try SyncedSnapshot.ownedFiles(project) }

    /// What is seen of the photos, as far as the book's facts are of just that. Where the app has not recorded yet what it sees, there is nothing to send.
    var observed: ObservedPhotos {
        var observed = ObservedPhotos()
        for (id, file) in pictures.files where facts.object(id)?.string("digest") == file.digest { observed.digests[ExactString(id)] = file.digest }
        for (id, key) in pictures.keys {
            guard pictures.files[id] == nil, let digest = facts.object(id)?.string("digest") else { continue }
            observed.digests[ExactString(id)] = digest
            observed.keys[ExactString(id)] = key
        }
        // One without a fact has nothing that could carry its marks.
        for (id, marks) in pictures.marks where facts.has(id) { observed.marks[ExactString(id)] = marks.digest }
        return observed
    }
    /// The photos whose original was changed here since. One that is the version last synced is not, also when this Mac had an older one then: it was fetched
    /// (`SyncEngine.fetchOriginals`), and a crash came before that was written down.
    func changedOriginals(since synced: SyncedRecord?) -> Set<ExactString> {
        let observed = observed
        return observed.changedOriginals(since: synced?.synced).filter { id in
            observed.keys[id] != nil || synced == nil || observed.digests[id] != synced?.photoDigests[id.text]
        }
    }
    /// Those of these photos, of a library that has answered, of which the snapshot has the same content.
    func sameContent(_ ids: Set<ExactString>, as blob: StateBlob) -> Set<ExactString> {
        ids.filter { id in
            pictures.keys[id.text] != nil && PushedFacts.haveSameContent((state.photos.object(id.text), facts.object(id.text)), (blob.photos.object(id.text), blob.facts.object(id.text)))
        }
    }
    /// A file of the book with these contents.
    func place(of digest: String) -> URL? {
        state.content.entries.first { $0.value.string == digest }.map { saved.folder.appendingPathComponent($0.key) }
    }
    /// When the user's last edit was saved.
    var savedAt: Date? {
        ["project.json", "photos.json"].compactMap { try? FileManager.default.attributesOfItem(atPath: saved.folder.appendingPathComponent($0).path)[.modificationDate] as? Date }.max()
    }
}

extension SyncedRecord {
    var synced: SyncedCommit {
        func exact(_ map: [String: String]) -> [ExactString: String] { Dictionary(map.map { (ExactString($0.key), $0.value) }) { one, _ in one } }
        return SyncedCommit(commitID: commitId, bookStateRevision: bookStateRevision, photoDigests: exact(photoDigests), localDigests: exact(localDigests), localKeys: exact(localKeys),
                            localMarks: exact(localProps))
    }

    /// What is recorded once this Mac's book holds a version whose facts of the photos are `facts`. What a photo in `ahead` was compared with stays as it was, so that it
    /// still counts as changed here until it was sent.
    init(_ header: CommitHeader, revision: String, facts: JObject, local: LocalBook, before: SyncedRecord?, photos: JObject, ahead: (originals: Set<ExactString>, marks: Set<ExactString>)) {
        self.init(commitId: header.commitID, bookId: header.bookID, bookStateRevision: revision, stateDigest: header.stateDigest)
        for (id, digest) in PushedFacts.digests(facts) { photoDigests[id.text] = digest }
        // Also of those the app has not looked at yet: a newer version replaces only a file that is known here.
        for (id, digest) in before?.localDigests ?? [:] where photos.has(id) && !ahead.originals.contains(ExactString(id)) { localDigests[id] = digest }
        for (id, file) in local.pictures.files where photos.has(id) && !ahead.originals.contains(ExactString(id)) {
            // A file that the facts of the book do not know yet may be one the user has just put there. Recorded, it would count as synced, and give way to the version's.
            let isKnown = local.facts.object(id)?.string("digest") == file.digest || before?.localDigests[id] == file.digest
            // What the version last synced had is none of the user's either, also when another file was here in between.
            let wasSynced = before?.photoDigests[id] == file.digest || photoDigests[id] == file.digest
            guard isKnown || wasSynced else { continue }
            localDigests[id] = file.digest
        }
        func kept(_ old: [String: String]?, _ new: [String: String], _ ahead: Set<ExactString>) -> [String: String] {
            (old ?? [:]).merging(new.filter { !ahead.contains(ExactString($0.key)) }) { $1 }.filter { photos.has($0.key) }
        }
        localKeys = kept(before?.localKeys, local.pictures.keys, ahead.originals)
        localProps = kept(before?.localProps, local.pictures.marks.mapValues(\.digest), ahead.marks)
    }
}
