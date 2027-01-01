import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowLocations

/// Where the book is, copies of it, and which book it is.
extension BookSession {
    /// The document was told that the book is at `url` now (after Rename or Move To in the title bar, say). On the same
    /// disk the session follows by itself; this only makes it do so at once. On another disk the folder is a new one, and
    /// is taken for the book if the old one is gone and it holds what the session last read or wrote. State and unsaved
    /// edits stay.
    ///
    /// Throws `mayReturn` when the old folder's disk is only not connected (or is exFAT or FAT, which cannot tell a moved folder
    /// from a deleted one): then it may be a copy, so the app asks the user and calls again with `confirmed`. The old folder,
    /// if it comes back, is a copy then.
    ///
    /// `folderAccess`: as for `open`.
    public func moved(to url: URL, confirmed: Bool = false, folderAccess: FileAccess? = nil) async throws {
        let access = folderAccess ?? FileAccess(url)
        try await withFiles {
            try await follow(to: url, confirmed)
            self.folderAccess = access
        }
        changed()
    }

    private func follow(to url: URL, _ confirmed: Bool) async throws {
        if let pull { throw pull.problem }
        let place = try await offMain { URL(fileURLWithPath: try BookFiles.realPath(url.path), isDirectory: true) }
        if let folder = try await locateIfThere() {
            guard folder.path == place.path else { throw BookError.stillThere(folder) }
            return
        }
        guard interrupted == nil else { throw BookError.saveInterrupted("The book cannot be moved to another disk before that.") }
        let (coordination, old, last, locations, isWriter) = (self.coordination, identity, snapshot.folder, self.locations, acrossApps != nil)
        let (handle, identity, found, held) = try await offMain {
            if !confirmed, case .unknown = try old.place(lastSeen: last.path) { throw BookError.mayReturn(last) }
            // Another folder, so another lock across the apps: the old one goes when this one is held.
            let identity = try FolderIdentity(place.path), held = isWriter ? try FolderLock(identity, locations) : nil
            let (handle, found) = (try FolderHandle(place), try coordination.read(place) { try BookDisk.read($0) })
            // Still the one that is locked.
            guard try FolderIdentity(place.path).isSameFolder(identity) else { throw BookError.busy }
            return (handle, identity, found, held)
        }
        let sizes = { (disk: BookDisk) in disk.resources.mapValues(\.size) }
        let changed = Self.differing(found.documents, disk.documents).union(Self.differing(sizes(found), sizes(disk)))
        guard changed.isEmpty else { throw BookError.changedOutside(changed.sorted()) }
        (self.handle, self.identity) = (handle, identity)
        if let held { acrossApps = held }
        disk.resources = found.resources
        home?.folder = identity
        lost = false
        settled(at: place, found.resources)
        await noteHome()
    }

    /// Writes a copy of the book, with its unsaved edits, to a place where nothing is yet: Duplicate and Save As. The copy
    /// is a book of its own, with a new `bookId`. It keeps what the user allowed this one, and does not sync.
    /// Its record says where the originals are that this one has synced (`SyncRecord.CopySource`).
    ///
    /// `changing` is given the book as it is when its turn comes, and says what the copy has instead. What it throws ends the copy before anything is written.
    public func copy(to url: URL, changing: (@Sendable (BookSnapshot) throws -> CopyChanges)? = nil) async throws {
        await editsAskedFor()
        try await withFiles { try await writeCopy(to: url, changing) }
    }
    /// Makes a book of its own, with a new `bookId`, of the files in a folder: a version of this one that is in no other book. In the newest format it knows where the linked
    /// sources are that this book has, too, each under the same key and name: they are the same files. Nothing else in it was approved by the user.
    public func makeBook(of folder: URL, at url: URL) async throws {
        let (locations, own) = (self.locations, snapshot), legacy = isLegacy ? try await conversion(of: snapshot) : nil, allowed = try await currentAllowances()
        try await offMain {
            let documents = try BookDisk.read(folder).documents
            var places: Data?
            if !BookFormat.isLegacy(documents), var known = try? Self.locations(allowed, of: own.documents, follows: false) {
                var names = SourcePlaces.linkedNames(own.documents)
                if let legacy {
                    known.take(paths: legacy.paths, photos: [:])
                    names = SourcePlaces.linkedNames([BookPath.project: legacy.project, BookPath.photos: legacy.photos])
                }
                let shared = known.shared(with: SourcePlaces.linkedNames(documents), own: names)
                if !shared.entries.isEmpty { places = shared.file() }
            }
            try BookCopy(source: folder.path, documents: documents).write(to: url, allowed: BookAllowances(places: places), locations)
        }
    }
    /// Takes away a book that `copy` or `makeBook` has just made, with its state: it is not what it was to be, and nobody has seen it.
    public func removeCopy(_ url: URL) async throws {
        let locations = self.locations, own = bookID
        try await offMain {
            let path = try BookFiles.realPath(url.path)
            guard let project = try BookDisk.manifest(BookPath.project, in: path), let id = BookFormat.id(of: project), id != own else { return }
            try FileManager.default.removeItem(atPath: path)
            guard let state = try StateFolder(existing: BookClaim.url(id, locations)), try BookHome.read(state)?.path == path else { return }
            try FileManager.default.removeItem(atPath: state.path)
        }
    }

    private func writeCopy(to url: URL, _ changing: (@Sendable (BookSnapshot) throws -> CopyChanges)?) async throws {
        if let pull { throw pull.problem }
        guard interrupted == nil else { throw BookError.saveInterrupted("Save the book before copying it.") }
        let (folder, snapshot, coordination, locations, state) = (try await locate(), self.snapshot, self.coordination, self.locations, self.state)
        let allowed = try await currentAllowances()
        try await offMain {
            let change = try changing?(snapshot) ?? CopyChanges(documents: snapshot.documents)
            var copy = BookCopy(source: nil, documents: change.documents)
            if change.isWhole { copy.leavingOut = [BookMirror.index, BookMirror.folder] }
            if !change.files.isEmpty { copy.take(change.files) }
            let sync = state.flatMap { SyncRecord.ofCopy(of: snapshot.documents, in: $0) }
            try coordination.read(folder) { source in
                // A reader does not take part in the pull of the session that edits the book.
                try PullSign.check(source.path, state: state, locations)
                copy.source = source.path
                try copy.write(to: url, allowed: change.isWhole ? BookAllowances(approvals: allowed.approvals.map(TemplateTrust.onlyTrust)) : allowed, sync: sync, locations)
            }
        }
    }

    /// The last resort for a folder that `open` refuses with `unfinishedSync` or `unfinishedSyncElsewhere`, when no Mac is left that can finish it: writes the files as they
    /// are into a new book at `url`, where nothing is yet. The folder itself is only read: it stays as it is, and can still be finished if its state turns up.
    ///
    /// The copy is a book of its own, with a new `bookId` and no record of any sync, so it does not sync until the user starts that, and then as a new book: nothing of
    /// the mixture gets into the history of the old one. Returns the files in it that the sync, or a save, had moved aside (`.imageflow-write-…`, hidden in the
    /// Finder): some may be the only ones of the old version here. They are kept, and no part of the book.
    ///
    /// The app tells the user before that some pages, texts or the template may be of the new version and some of the old one, and may not fit together; that the
    /// whole version is still in the sync, where another Mac or a fresh download gets it; that the original stays; and that the copy does not sync by itself.
    /// Throws `nothingToAnswer` for a folder that opens as it is, and what is wrong with the manifests if even they cannot be read.
    public static func copyUnfinished(_ folder: URL, to url: URL, locations: BookLocations) async throws -> [URL] {
        try await offMain {
            let path = try BookFiles.realPath(folder.path)
            return try Coordinated().read(URL(fileURLWithPath: path, isDirectory: true)) { source in
                let state = try BookClaim.existing(path, locations)?.0
                do {
                    try PullSign.check(source.path, state: state, locations)
                    guard try locations.former?.book(at: path, locations).sync()?.unfinished == true else { throw BookError.nothingToAnswer }
                } catch BookError.unfinishedSync {} catch BookError.unfinishedSyncElsewhere {}
                let documents = try BookDisk.read(source, aside: true).documents
                try BookFormat.check(documents)
                try BookCopy(source: source.path, documents: documents, withAsides: true).write(to: url, allowed: state.map(BookAllowances.init) ?? BookAllowances(), locations)
                return try BookFiles.names(in: url.path).filter { BookPath.isKept($0) || BookPath.isAside($0) }.sorted().map(url.appendingPathComponent)
            }
        }
    }

    /// Writes what the session holds of a book whose folder is `missing` to a place where nothing is yet, so that unsaved
    /// edits are not lost with it: the manifests and texts, as a book of its own. Its template, pictures and files are not in
    /// memory; returns the paths of those that are lacking, which the user can bring from a backup.
    public func rescue(to url: URL) async throws -> [String] {
        await editsAskedFor()
        return try await withFiles {
            if let folder = try await locateIfThere() { throw BookError.stillThere(folder) }
            let (documents, locations, allowed) = (snapshot.documents, self.locations, try await currentAllowances())
            try await offMain { try BookCopy(source: nil, documents: documents).write(to: url, allowed: allowed, locations) }
            return disk.resources.keys.sorted()
        }
    }

    /// The app may have written them since the book was opened.
    func currentAllowances() async throws -> BookAllowances {
        guard let state else { return BookAllowances(approvals: approvals, places: sourceLocations.file()) }
        return try await offMain { try BookAllowances(state) }
    }

    // MARK: Which book this is

    /// Carries out what the user says to `question`. The state (`stateFolder`, `approvals`) and `bookID` may be others
    /// afterwards; edits and Undo stay, and `project.json` gets the id with the next save. Throws `stillThere` when the
    /// other book has turned up meanwhile, and `alreadyOpen` when it is open.
    public func answer(_ answer: BookAnswer) async throws {
        guard access == .edit else { throw BookError.readOnly }
        try await withFiles {
            guard question != nil, let state, let home else { throw BookError.nothingToAnswer }
            guard interrupted == nil else { throw BookError.saveInterrupted("Save the book first.") }
            if let pull { throw pull.problem }
            let (locations, folder) = (self.locations, try await locate().path)
            let (result, allowed) = try await offMain {
                if try PendingSave.find(state: state) != nil { throw BookError.saveInterrupted("Save the book first.") }
                var claim = BookClaim(folder, locations)
                let result = try claim.answer(answer, state, home)
                return (result, try BookAllowances(result.state))
            }
            await edits.enter()
            defer { edits.end() }
            if result.state != state { bookID = result.state.name }
            (self.state, self.home, approvals, question) = (result.state, result.home, allowed.approvals, nil)
            sourceLocations = Self.sourceLocations(allowed, of: snapshot.documents)
            if let lock = result.lock { self.lock = lock }
            renewID()
            changed()
            for notice in result.notices { say(.notice(notice)) }
        }
    }

    /// Makes this the first version of another book: the folder and its state stay, with a new `bookId`, which `project.json` gets with the next save. For one whose old id was
    /// deleted from sync, where no version of it is taken any more. Edits and Undo stay.
    public func becomeAnotherBook() async throws {
        guard access == .edit else { throw BookError.readOnly }
        try await withFiles {
            guard question == nil, let state, let home else { throw BookError.nothingToAnswer }
            guard interrupted == nil else { throw BookError.saveInterrupted("Save the book first.") }
            if let pull { throw pull.problem }
            let (locations, folder) = (self.locations, try await locate().path)
            let renamed = try await offMain {
                if try PendingSave.find(state: state) != nil { throw BookError.saveInterrupted("Save the book first.") }
                return try BookClaim(folder, locations).renamed(state, home)
            }
            await edits.enter()
            defer { edits.end() }
            (self.state, self.home, bookID) = (renamed.state, renamed.home, renamed.state.name)
            renewID()
            changed()
        }
    }

    /// Notes in the state folder what the book holds, by which it is recognized after a move to another disk. If that
    /// fails, such a book only starts with new state.
    func noteHome() async {
        guard let state, let current = home, access == .edit, interrupted == nil, pull == nil else { return }
        let (disk, folder, known) = (self.disk, snapshot.folder.path, templateDigest)
        let stamps = disk.resources.filter { $0.key.hasPrefix("template/") }
        let noted = try? await offMain { () -> (BookHome, String) in
            let template = known?.stamps == stamps ? known!.digest : try BookHome.template(of: disk, in: folder)
            var home = current
            try home.note(disk, in: folder, id: state.name, template: template)
            try home.write(state.path)
            return (home, template)
        }
        if let noted { (self.home, templateDigest) = (noted.0, (stamps, noted.1)) }
    }
}
