import Foundation

/// The version of a pull that Electron staged, as the document core reads it from the bytes of its state.
public protocol StagedState: SyncedBook {
    /// What the version knows of its pictures, for a book with this `photos.json`: the ids of the photos in it, and the digest of the original of each that has one.
    func photos(_ photos: Data) throws -> (ids: Set<String>, digests: [String: String])
    /// The entries of `assets-meta.json` after the pull, by photo; nil for one that goes. `here`: the file as it is. `keepLocal`: photos whose original
    /// changed on this Mac, of which its own entry stays.
    func pictureFacts(photos: Data, here: Data?, keepLocal: Set<String>) throws -> [String: Data?]
}

/// What the store cannot do itself of finishing a pull of Electron's: read a book.
public protocol StagedStateReader: Sendable {
    /// Throws a `BookError` where another version of the app could read it, and any other error where none ever will.
    func state(_ bytes: Data, digest: String) throws -> any StagedState
    /// Throws if this is no book.
    func check(project: Data, photos: Data) throws
    /// As in `SyncedBook`, of the book on this Mac.
    func ownedFiles(_ project: Data) throws -> [String]
    func stateRevision(project: Data, photos: Data, files: [String: ContentReading], template: [String: ContentReading]) throws -> String
}

/// Ends a pull that Electron marked in its own state and did not finish: forward, by the same `PullRun` as the store's own pulls, or, where that cannot be done, by
/// giving it up as Electron does (`abandonPull`, desktop/sync-pull.ts). Either way the book opens, and `BookClaim` takes over a record without a marker.
///
/// Electron's record and what it staged stay where they are until the end, so that until then Electron could finish the pull, too. What the store needs of its own (its
/// plan, the journal of its save, its lock, notes of what it kept) is in a folder beside the books' state, `electron-pull-<key>`: in Electron's folder the
/// journal and the lock would have the names of Electron's own. That folder goes when the book has been opened (`forget`).
///
/// What is written, in this order; each is on the disk before the next:
/// 1. A save that Electron left unfinished is finished (`PendingSave.finishElectron`), as Electron does first.
/// 2. The version's manifests, into Electron's staging folder, each under its digest.
/// 3. The plan, which names Electron's marker by its digest. Until here a crash changes nothing: the next opening makes the plan anew.
/// 4. The sign in the book folder. Then the files (`PullRun.finish`), Electron's record without the marker, the note that the pull has ended, and the sign, plan and
///    staging folder go. A crash finds marker and plan, and the same run goes on.
///
/// Giving up is one rename: Electron's record without `pull` and `lastSynced`, and with `abandoned`. Everything before it can be done again, and what comes after it is
/// only cleaning up, which the next opening does.
struct ElectronPull {
    private let folder: String
    private let electron: ElectronState
    /// Electron's own state folder of the book.
    private let record: StateFolder
    /// The store's, for this pull.
    private let work: StateFolder
    private let reader: any StagedStateReader
    private let locations: BookLocations
    private let probe: @Sendable (SaveStep) throws -> Void
    private let found = BookSaver.Found()

    typealias Result = (notices: [BookNotice], finished: Set<String>)

    /// It can never be finished. Everything else that goes wrong is an error of today: the marker stays, and the book is not opened.
    private struct Hopeless: Error { let reason: String }

    private static func place(_ key: String, _ locations: BookLocations) -> URL { locations.books.appendingPathComponent("electron-pull-" + key, isDirectory: true) }

    /// Before the book is claimed. Without a pull of Electron's it only tidies up after one that has ended. `reader` nil: the marker stays, and the claim refuses the book.
    static func resume(_ folder: String, _ locations: BookLocations, reader: (any StagedStateReader)?, probe: @escaping @Sendable (SaveStep) throws -> Void) throws -> Result {
        let electron = try ElectronState(folder, locations), place = place(electron.key, locations)
        guard let record = electron.state, try record.sync()?.unfinished == true else {
            guard let work = try StateFolder(existing: place) else { return ([], []) }
            try BookFiles.checkWritable(folder)
            let lock = try FileLock.writer(work)
            defer { withExtendedLifetime(lock) {} }
            try PullSign.clear(folder, work)
            return (try KeptFiles.notices(work, in: folder), [])
        }
        guard let reader else { return ([], []) }
        try BookFiles.checkWritable(folder)
        guard try !electron.isOpen(folder) else { throw BookError.alreadyOpen }
        try FileManager.default.createDirectory(at: locations.books, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try BookFiles.makeFolder(place.path, mode: 0o700)
        guard let work = try StateFolder(existing: place) else { throw BookFiles.failure("Opening", place.path, ENOENT) }
        let lock = try FileLock.writer(work)
        defer { withExtendedLifetime(lock) {} }
        // Another session may have ended it meanwhile.
        guard try record.sync()?.unfinished == true else { return ([], []) }
        return try ElectronPull(folder: folder, electron: electron, record: record, work: work, reader: reader, locations: locations, probe: probe).end()
    }

    private init(folder: String, electron: ElectronState, record: StateFolder, work: StateFolder, reader: any StagedStateReader, locations: BookLocations,
                 probe: @escaping @Sendable (SaveStep) throws -> Void) {
        (self.folder, self.electron, self.record, self.work) = (folder, electron, record, work)
        (self.reader, self.locations, self.probe) = (reader, locations, probe)
    }

    /// The book is open, and the user has its notices. What is known of signs that may come back goes to the book's own state.
    static func forget(_ folder: String, _ locations: BookLocations, into state: StateFolder) throws {
        guard let work = try StateFolder(existing: place(try FolderIdentity.electronKey(of: folder), locations)) else { return }
        // Of a pull that has not ended, or of a file that could not be kept yet, it says what nothing else does.
        guard try PullPlan.kept(in: work) == nil, try !BookFiles.names(in: work.path).contains(where: { $0 == PendingSave.name || $0.hasPrefix(PendingSave.asidePrefix) || $0.hasPrefix(BookSaver.doubtPrefix) }) else { return }
        for marker in try PullPlan.ended(in: work) { try PullPlan.noteEnded(marker, in: state) }
        try FileManager.default.removeItem(atPath: work.path)
    }

    // MARK: -

    private func end() throws -> Result {
        let saved = Set(try PendingSave.findElectron(folder: folder, state: record)?.files.map(\.path) ?? [])
        try PendingSave.finishElectron(folder: folder, state: record, probe: probe)
        let marker = try Marker(record)
        do {
            // The journal of a run that was cut off, before anything is looked at.
            try BookSaver(folder: folder, state: work, probe: probe, found: found).recover()
            do {
                let plan: PullPlan
                if let begun = try PullPlan.marked(in: work, record: record) { plan = begun } else {
                    plan = try self.plan(marker)
                    try plan.write(to: work)
                    try PullSign.remove(from: folder)
                }
                if try PullSign.read(folder)?.marker != plan.marker { try PullSign(plan, in: folder, startsMixed: true).write(to: folder) }
                try probe(.pullSigned)
                var run = PullRun(folder: folder, state: work, record: record, plan: plan, probe: probe, found: found)
                defer { for slot in run.slots.values { BookFiles.remove(slot) } }
                _ = try run.finish()
            } catch BookError.unfinishedSync {
                // Of a file that was still to come, what was staged is gone. Nobody can bring it: Electron takes nothing from the remote here either.
                try giveUp(marker, "A staged sync blob is missing or damaged. Sync again.")
            } catch let hopeless as Hopeless { try giveUp(marker, hopeless.reason) }
        } catch {
            for case .kept(let path, let place) in found.all { try? KeptFiles.add(path, as: place.lastPathComponent, work) }
            throw BookError.stuck(error, (folder as NSString).lastPathComponent)
        }
        for case .kept(let path, let place) in found.all { try KeptFiles.add(path, as: place.lastPathComponent, work) }
        let others = found.all.filter { if case .kept = $0 { return false } else { return true } }
        return (try KeptFiles.notices(work, in: folder) + others, saved)
    }

    // MARK: - The marker

    /// `pull` in Electron's `sync.json` (`syncStateSchema`), and of `sync-marks.json` what belongs to it.
    private struct Marker {
        struct Pull: Decodable {
            let targetCommit: String, previousCommit: String?, stateDigest: String, bookStateRevision: String, templateChanged: Bool
            let staleOriginals: [String: String]?, keepLocal: [String]?, localDigests: [String: String]?, localKeys: [String: String]?, localProps: [String: String]?
            let conflictCopy: String?
        }
        private struct Marks: Decodable { let version: Int, record: String, pull: [String: String]? }
        private static let members: Set<String> = ["targetCommit", "previousCommit", "stateDigest", "bookStateRevision", "templateChanged", "staleOriginals", "keepLocal",
                                                   "localDigests", "localKeys", "localProps", "conflictCopy"]
        /// SHA-256 of its bytes.
        let digest: String
        let pull: Pull
        let localProps: [String: String]
        /// When it was written, or something of the record since.
        let written: Int64

        /// Electron opens no book whose record it cannot read, and neither does this.
        init(_ record: StateFolder) throws {
            guard let file = try record.bytes(PullPlan.recordName), let bytes = JSONObject(file)?.values["pull"], let object = JSONObject(bytes) else { throw BookError.unfinishedSync }
            guard Set(object.values.keys).isSubset(of: Self.members) else {
                throw BookError.unreadable(file: "sync.json", reason: "This book was synced by a newer version of ImageFlow than this one. Update ImageFlow to open it.")
            }
            guard let pull = try? JSONDecoder().decode(Pull.self, from: bytes), Self.isWellFormed(pull) else {
                throw BookError.unreadable(file: "sync.json", reason: "This book’s sync record is damaged.")
            }
            (digest, self.pull) = (BookFiles.digest(bytes), pull)
            let marks = try record.bytes(PullPlan.marksName).flatMap { try? JSONDecoder().decode(Marks.self, from: $0) }
            let own = marks.flatMap { $0.version == 1 && $0.record == BookFiles.digest(file) ? $0.pull : nil } ?? pull.localProps ?? [:]
            // Electron counts none of the file if one of it is not well formed.
            localProps = own.values.allSatisfy(PullPlan.isDigest) ? own : [:]
            written = nanoseconds(try BookFiles.info(record.path + "/" + PullPlan.recordName).st_mtimespec)
        }
        private static func isWellFormed(_ pull: Pull) -> Bool {
            let digests = [pull.staleOriginals, pull.localDigests, pull.localKeys, pull.localProps].flatMap { ($0 ?? [:]).values }
            return ([pull.targetCommit] + [pull.previousCommit].compactMap { $0 }).allSatisfy { UUID(uuidString: $0) != nil }
                && ([pull.stateDigest, pull.bookStateRevision] + digests).allSatisfy(PullPlan.isDigest)
        }
    }

    // MARK: - Forward

    /// What is still to be done, as Electron's `applyStagedPull` would do it to the folder as it is now. Changes nothing but the staging folder. Everything that can be known to stop
    /// the pull is found here, before the first file is moved.
    private func plan(_ marker: Marker) throws -> PullPlan {
        let staged = record.path + "/" + PullPlan.stagedName
        guard let bytes = try stagedBytes(marker.pull.stateDigest, in: staged) else { throw Hopeless(reason: "The staged state of the version is missing or damaged. Sync again.") }
        let version: any StagedState
        do { version = try reader.state(bytes, digest: marker.pull.stateDigest) } catch let error as BookError { throw error } catch { throw Hopeless(reason: error.localizedDescription) }

        guard let project = try BookDisk.manifest(BookPath.project, in: folder), let photos = try BookDisk.manifest(BookPath.photos, in: folder) else {
            throw BookError.notABook("One of its manifests is missing.")
        }
        // The version's paths of what is linked come from these. Electron would give the pull up and then not open the book either; here it can still be finished
        // when somebody has repaired the file.
        do { try reader.check(project: project, photos: photos) } catch {
            throw error as? BookError ?? BookError.unreadable(file: "project.json or photos.json", reason: error.localizedDescription)
        }
        let new: (project: Data, photos: Data), owned: [String], revision: String
        do {
            new = try version.manifests(project: project, photos: photos)
            owned = try version.ownedFiles(new.project)
            let files = Dictionary(owned.map { ($0, version.content[$0].map(ContentReading.digest) ?? .missing) }) { one, _ in one }
            let template = version.content.filter { $0.key.hasPrefix("template/") }.mapValues(ContentReading.digest)
            revision = try version.stateRevision(project: new.project, photos: new.photos, files: files, template: template)
        } catch { throw Hopeless(reason: error.localizedDescription) }
        guard revision == marker.pull.bookStateRevision else { throw Hopeless(reason: "The pulled book does not match its snapshot.") }

        let stale = marker.pull.staleOriginals ?? [:]
        let outside = version.content.keys.filter { !PullPlan.isContent($0) } + stale.keys.filter { !PullPlan.isOriginal($0) }
        guard outside.isEmpty else { throw Hopeless(reason: "A synced path must stay inside the book: " + outside.sorted()[0]) }

        // A file that was changed after the marker, and is not the version's, was changed by somebody else: Electron would replace it all the same. Without a `before`
        // it is kept beside the book.
        func before(_ path: String, _ digest: String?) throws -> String? {
            guard let info = try BookFiles.infoIfPresent(folder + "/" + path) else { return nil }
            // HFS+, exFAT and FAT cut off up to two seconds of the time. Where it may have been later it was.
            let isCoarse = info.st_ctimespec.tv_nsec % 10_000_000 == 0
            return nanoseconds(info.st_ctimespec) + (isCoarse ? 2_000_000_000 : 0) <= marker.written ? digest : nil
        }
        func file(_ path: String, _ now: String?, _ after: String?) throws -> PullPlan.File {
            PullPlan.File(path: path, before: try before(path, now), after: after, aside: BookPath.kept())
        }
        var resources: [PullPlan.File] = [], documents: [PullPlan.File] = []
        for (path, digest) in version.content.sorted(by: { $0.key < $1.key }) {
            // In the template a name counts byte for byte: the walk below takes away every other spelling.
            let now = try self.digest(of: path), isListed = try PullRun.isListed(path, in: folder, exactly: path.hasPrefix("template/"))
            guard now != digest || !isListed else { continue }
            if BookPath.isDocument(path) { documents.append(try file(path, now, digest)) } else { resources.append(try file(path, now, digest)) }
        }
        // Only in the template does a file go that the version lacks. Texts and files that nothing refers to stay, as with Electron.
        let kept = Set(version.content.keys.map { Array($0.utf8) })
        for path in try Self.template(folder).sorted() where !kept.contains(Array(path.utf8)) { resources.append(try file(path, try digest(of: path), nil)) }
        // The digest is Electron's: a file with another one stays where it is.
        for (path, digest) in stale.sorted(by: { $0.key < $1.key }) { resources.append(PullPlan.File(path: path, before: digest, after: nil, aside: BookPath.kept())) }
        if new.project != project || new.photos != photos {
            for (path, old, bytes) in [(BookPath.photos, photos, new.photos), (BookPath.project, project, new.project)] {
                documents.append(try file(path, BookFiles.digest(old), BookFiles.digest(bytes)))
            }
        }

        do { try PullPreparation.checkPlaces(resources + documents, folder: folder, version: version.content.keys, movesLinks: true) } catch SyncRefusal.cannotHold(let paths) {
            throw Hopeless(reason: "A synced file would replace a folder or link, or its name cannot be used here: " + paths[0])
        }
        for file in resources + documents where !BookPath.manifests.contains(file.path) {
            guard let digest = file.after else { continue }
            guard try isStaged(digest, in: staged) else { throw Hopeless(reason: "A staged sync blob is missing or damaged. Sync again.") }
        }
        for bytes in [new.project, new.photos] {
            let digest = BookFiles.digest(bytes)
            if try isStaged(digest, in: staged) { continue }
            BookFiles.remove(staged + "/" + digest)
            try BookFiles.writeDurably(bytes, to: staged + "/" + digest)
        }
        try BookFiles.syncDirectory(staged)

        // Only derived: without them the book is whole.
        let known = try? BookFiles.read(folder + "/" + PictureFactsFile.name, maximum: PictureFactsFile.maximumSize)
        let facts = (try? version.pictureFacts(photos: new.photos, here: known, keepLocal: Set(marker.pull.keepLocal ?? []))) ?? [:]
        let its: (ids: Set<String>, digests: [String: String])
        do { its = try version.photos(new.photos) } catch { throw Hopeless(reason: error.localizedDescription) }
        func own(_ record: [String: String]?) -> [String: String] { (record ?? [:]).filter { its.ids.contains($0.key) } }
        let synced = SyncedRecord(commitId: marker.pull.targetCommit, bookId: BookFormat.id(of: new.project), bookStateRevision: marker.pull.bookStateRevision, stateDigest: marker.pull.stateDigest,
                                  photoDigests: its.digests, localDigests: own(marker.pull.localDigests), localKeys: own(marker.pull.localKeys), localProps: own(marker.localProps))
        return PullPlan(marker: marker.digest, resources: resources, documents: documents, facts: facts, synced: synced)
    }

    /// Of a plain file. nil for anything else, and where nothing is.
    private func digest(of path: String) throws -> String? {
        guard let info = try BookFiles.infoIfPresent(folder + "/" + path), BookFiles.isRegular(info) else { return nil }
        return try BookContent.digest(of: folder + "/" + path)
    }
    private func isStaged(_ digest: String, in staged: String) throws -> Bool {
        guard let info = try BookFiles.infoIfPresent(staged + "/" + digest), BookFiles.isRegular(info) else { return false }
        return try BookContent.digest(of: staged + "/" + digest) == digest
    }
    private func stagedBytes(_ digest: String, in staged: String) throws -> Data? {
        guard try isStaged(digest, in: staged) else { return nil }
        return try BookFiles.read(staged + "/" + digest, maximum: 256 << 20)
    }

    /// Everything in the template that is no folder, links as what they are (`pruneTemplate`, desktop/sync-pull.ts).
    private static func template(_ root: String) throws -> [String] {
        var found: [String] = []
        func walk(_ path: String) throws {
            guard let info = try BookFiles.infoIfPresent(root + "/" + path) else { return }
            guard BookFiles.isDirectory(info) else { return found.append(path) }
            for name in try BookFiles.entries(of: root + "/" + path) where !BookPath.ignores(name) { try walk(path + "/" + name) }
        }
        try walk("template")
        return found
    }

    // MARK: - Giving up

    /// As `abandonPull`: the book stays as far as it got, and this Mac forgets what it last synced, so the next sync takes the book for this Mac's own version and keeps both. Nothing
    /// that is half pulled is ever sent as if it followed the last version.
    private func giveUp(_ marker: Marker, _ reason: String) throws {
        // Files that a run had moved away go back, or are kept.
        if let plan = try PullPlan.marked(in: work, record: record) { try PullRun(folder: folder, state: work, record: record, plan: plan, probe: probe, found: found).putBack() }
        struct Abandoned: Encodable { let targetCommit: String, error: String, at: String, bookStateRevision: String?, conflictCopy: String?, atOpen = true }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let trace = try encoder.encode(Abandoned(targetCommit: marker.pull.targetCommit, error: String(reason.prefix(500)), at: PictureFactsFile.instant(Date()), bookStateRevision: try? revision(),
                                                 conflictCopy: marker.pull.conflictCopy))
        // The book was taken over before, and Electron has synced it since. The store's own record is of the same folder: with its `lastSynced` the mixture would
        // count as edits of that version. First, since Electron's marker leads back here.
        if try electron.isTaken, let own = try BookClaim.existing(folder, locations)?.0, try own.sync()?.synced == true {
            let lock = try FileLock.writer(own)
            defer { withExtendedLifetime(lock) {} }
            try PullPlan.abandon(trace, in: own)
        }
        try probe(.pullSettled)
        try PullPlan.abandon(trace, in: record)
        try? probe(.pullRecorded)
        try PullPlan.noteEnded(marker.digest, in: work)
        try PullSign.remove(from: folder)
        BookFiles.remove(work.path + "/" + PullPlan.name)
        try? FileManager.default.removeItem(atPath: record.path + "/" + PullPlan.stagedName)
    }

    /// The state revision of the book as it is now, by which a sync finds later that nothing was added to the mixture.
    private func revision() throws -> String? {
        guard let project = try BookDisk.manifest(BookPath.project, in: folder), let photos = try BookDisk.manifest(BookPath.photos, in: folder) else { return nil }
        let content = try BookContent.read(folder, owned: reader.ownedFiles(project))
        return try reader.stateRevision(project: project, photos: photos, files: content.files, template: content.template)
    }
}
