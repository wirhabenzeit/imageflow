import Foundation

/// A version of a book that this Mac does not have, downloaded and checked, to become a book in a new folder.
public struct DownloadedBook: Sendable {
    public let id: String
    public let project: Data, photos: Data
    /// `assets-meta.json`; nil for a version that knows nothing of its photos.
    public let facts: Data?
    /// The digest of each text, file and template file, by its path in the book. `staged` has each under its digest.
    public let files: [String: String], staged: URL
    public let remoteID: String, account: String?, record: SyncedRecord
    /// The copies of linked texts and files that had arrived. The first sync gets the others.
    public var mirror: [MirrorCopy] = []
    public init(id: String, project: Data, photos: Data, facts: Data?, files: [String: String], staged: URL, remoteID: String, account: String? = nil, record: SyncedRecord) {
        (self.id, self.project, self.photos, self.facts, self.files, self.staged, self.remoteID, self.account, self.record) = (id, project, photos, facts, files, staged, remoteID, account, record)
    }

    /// Makes the book at `url`, where nothing is yet. It is made in a hidden folder beside that, with all the state it will have on this Mac, its sync record among it, and
    /// gets its name last: at any time there is no book at `url`, or a whole one that syncs. What a crash leaves the next opening of any book clears away, or the next download.
    ///
    /// `check` is given the book as it was read again from the disk, which has it by then; if it throws, there is no book. Throws `BookError.stillThere` when this Mac has the
    /// book already, `mayReturn` when it may be on a disk that is not connected. The template is one the user trusts, as it comes from a book of theirs (docs/decisions/0012).
    public func make(at url: URL, locations: BookLocations, ownedFiles: @escaping @Sendable (Data) throws -> [String], check: @escaping @Sendable (SavedBook) throws -> Void) async throws {
        let probe = Self.probe
        try await offMain { try write(to: url, locations, ownedFiles, check, probe: probe) }
    }

    enum Moment: CaseIterable, Sendable { case begun, filled, named }
    /// For tests, which cut it off there.
    @TaskLocal static var probe: @Sendable (Moment) throws -> Void = { _ in }
    func write(to url: URL, _ locations: BookLocations, _ ownedFiles: (Data) throws -> [String], _ check: (SavedBook) throws -> Void, probe: (Moment) throws -> Void) throws {
        guard UUID(uuidString: id) != nil, id == id.lowercased(), files.allSatisfy({ PullPlan.isContent($0.key) && PullPlan.isDigest($0.value) }) else {
            throw BookError.notABook("A path or an identifier in it is not valid.")
        }
        let parent = try BookFiles.realPath(url.deletingLastPathComponent().path), target = parent + "/" + url.lastPathComponent
        guard try BookFiles.infoIfPresent(target) == nil else { throw BookFiles.failure("Creating", target, EEXIST) }
        let hidden = parent + "/" + BookCopy.prefix + BookFiles.newName()
        try BookFiles.makeNewFolder(hidden, mode: 0o755)
        var made: StateFolder?
        do {
            let (state, lock) = try BookClaim.beginDownload(id, at: target, in: hidden, locations) { state in
                try BookClaim.put(Data(#"{"trust:book":{"path":"trusted"}}"#.utf8), state.path, BookClaim.approvals)
                try SyncRecord.apply(.start(remoteID: remoteID, account: account), in: state)
                try SyncRecord.apply(.synced(record), in: state)
            }
            made = state
            defer { withExtendedLifetime(lock) {} }
            try probe(.begun)
            try fill(hidden)
            let folder = URL(fileURLWithPath: hidden, isDirectory: true)
            try check(try SavedBook.flushed(folder, as: id, ownedFiles))
            let disk = try BookDisk.read(folder)
            try BookFormat.check(disk.documents)
            guard var home = try BookHome.read(state) else { throw BookFiles.failure("Reading", state.path, ENOENT) }
            try home.note(disk, in: hidden, id: id, template: try BookHome.template(of: disk, in: hidden))
            try probe(.filled)
            // Never over something that appeared meanwhile.
            guard try BookSaver(folder: hidden, state: nil).exclusiveRename(hidden, target) else { throw BookFiles.failure("Creating", target, EEXIST) }
            // The book is there, and nothing takes it away any more. What fails now is made up for when a book is opened.
            try? BookFiles.syncDirectory(parent)
            try probe(.named)
            (home.path, home.creating) = (target, nil)
            try? home.write(state.path)
        } catch where !(error is Abandoned) {
            // Without the hidden folder the book has its name already, and needs its state.
            if try BookFiles.infoIfPresent(hidden) != nil {
                try? FileManager.default.removeItem(atPath: hidden)
                if let made, try BookFiles.infoIfPresent(hidden) == nil { try? FileManager.default.removeItem(atPath: made.path) }
            }
            throw error
        }
    }
    /// What a test throws for a crash: nothing is cleared away after it.
    struct Abandoned: Error {}

    private func fill(_ folder: String) throws {
        func place(_ path: String) throws -> String {
            for parent in BookPath.folders(of: path) where try BookFiles.infoIfPresent(folder + "/" + parent) == nil { try BookFiles.makeNewFolder(folder + "/" + parent, mode: 0o755) }
            // Also when two paths differ only in what this volume does not tell apart.
            guard try BookFiles.infoIfPresent(folder + "/" + path) == nil else { throw SyncRefusal.cannotHold([path]) }
            return folder + "/" + path
        }
        for (path, digest) in files.sorted(by: { $0.key < $1.key }) { try PlacedOriginal.copy(staged.path + "/" + digest, digest, to: try place(path)) }
        let manifests = [(BookPath.project, BookFormat.with(id: id, project)), (BookPath.photos, photos)] + (facts.map { [(PictureFactsFile.name, $0)] } ?? [])
        for (name, bytes) in manifests { try BookFiles.writeDurably(bytes, to: folder + "/" + name, mode: 0o644) }
        _ = try BookMirror.take(mirror, in: folder)
    }
}

/// What came of putting an original in its place in a book (`BookSession.place`).
public enum PlacedOriginal: Equatable, Sendable {
    case placed
    /// The very same bytes were there.
    case wasThere
    /// Another file is there, which is this Mac's own. It stays as it is.
    case keptOther

    /// Copies a staged file, by reference where the volume can. The copy is flushed, and has the digest.
    static func copy(_ source: String, _ digest: String, to target: String) throws {
        guard copyfile(source, target, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_EXCL | COPYFILE_CLONE)) == 0 else { throw BookFiles.failure("Copying", source) }
        do {
            guard try BookContent.digest(of: target) == digest else { throw SyncRefusal.notStaged([digest]) }
            guard chmod(target, 0o644) == 0 else { throw BookFiles.failure("Copying", target) }
            try BookFiles.syncFile(target)
        } catch {
            BookFiles.remove(target)
            throw error
        }
    }

    static func put(_ staged: String, _ digest: String, at path: String, replacing old: String?, in folder: String, probe: () throws -> Void = {}) throws -> PlacedOriginal {
        guard PullPlan.isOriginal(path), PullPlan.isDigest(digest) else { throw BookError.invalidChange("\(path) is no place for an original.") }
        let target = folder + "/" + path
        func digestThere() throws -> String? {
            guard let info = try BookFiles.infoIfPresent(target), BookFiles.isRegular(info) else { return nil }
            return try BookContent.digest(of: target)
        }
        for parent in BookPath.folders(of: path) {
            if try BookFiles.infoIfPresent(folder + "/" + parent) == nil { try BookFiles.makeNewFolder(folder + "/" + parent, mode: 0o755) }
            // Not through a link, which may lead out of the book.
            guard BookFiles.isDirectory(try BookFiles.info(folder + "/" + parent)) else { return .keptOther }
        }
        let isTaken = try BookFiles.infoIfPresent(target) != nil
        if isTaken {
            let there = try digestThere()
            if there == digest { return .wasThere }
            guard let old, there == old else { return .keptOther }
        }
        // A name that is swept when the book is opened: nothing but a copy has it.
        let beside = folder + "/" + BookPath.staging()
        try copy(staged, digest, to: beside)
        defer { BookFiles.remove(beside) }
        let saver = BookSaver(folder: folder, state: nil)
        let parent = (target as NSString).deletingLastPathComponent
        guard isTaken else {
            guard try saver.exclusiveRename(beside, target) else { return .keptOther }
            try BookFiles.syncDirectory(parent)
            return .placed
        }
        // The old file goes to a name that nothing sweeps, and is removed only once it was seen to be the old version: another program may have written it since.
        let aside = folder + "/" + BookPath.kept()
        try probe()
        guard try saver.exclusiveRename(target, aside) else { return .keptOther }
        func putBack() throws {
            // If something has the place by now, both stay, the old one under its hidden name.
            _ = try saver.exclusiveRename(aside, target)
            try BookFiles.syncDirectory(parent)
        }
        do {
            guard try BookContent.digest(of: aside) == old else {
                try putBack()
                return .keptOther
            }
            guard try saver.exclusiveRename(beside, target) else { return .keptOther }
            // The disk has the new one under its name before the old one goes.
            try BookFiles.syncDirectory(parent)
        } catch {
            try? putBack()
            throw error
        }
        BookFiles.remove(aside)
        return .placed
    }
}

extension BookSession {
    /// Puts a downloaded original into `photos/`. `staged` is on any volume and stays. Where a file is already it stays, unless its digest is `old`: an older version of
    /// the photo, which whoever calls this knows to be elsewhere, too. It is no edit and has no undo. A save waits for the copy, which takes no time on the same APFS volume.
    public func place(original staged: URL, digest: String, at path: String, replacing old: String? = nil) async throws -> PlacedOriginal {
        let answer = Answer()
        try await replaceResources { folder in
            let placed = try PlacedOriginal.put(staged.path, digest, at: path, replacing: old, in: folder.path)
            answer.lock.withLock { answer.placed = placed }
        }
        return answer.lock.withLock { answer.placed }
    }
    private final class Answer: @unchecked Sendable {
        let lock = NSLock()
        var placed = PlacedOriginal.keptOther
    }
    /// Where originals wait that were downloaded and are not at their place yet, each under its digest; made if it is not there. It outlives the app.
    public func originalsFolder() async throws -> URL {
        try await withState { state in
            for name in ["sync", "sync/originals"] { try BookFiles.makeFolder(state.path + "/" + name, mode: 0o700) }
            return state.url.appendingPathComponent("sync/originals", isDirectory: true)
        }
    }
}
