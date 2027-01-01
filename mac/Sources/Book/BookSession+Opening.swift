import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowLocations

/// Opening a book: what is found out and put right before there is a session.
extension BookSession {
    /// Opens the book at `folder`.
    ///
    /// For editing, it finds or makes the book's state on this Mac (`BookClaim`), takes its writer lock and finishes a
    /// save that was interrupted; otherwise nothing is written into the book. A book that has another book's `bookId`, or none,
    /// gets one of its own with its first save (`bookID`). Throws `notWritable` when the book can only be opened read-only.
    /// Read-only, it writes nothing anywhere, and refuses a book with an interrupted save.
    ///
    /// `finishingSyncHere`: the user has said that the book was moved to this folder, after an opening threw `unfinishedSyncElsewhere`. The pull is finished here, and this
    /// folder has the book's state from then on. Tell them before that the folder at the old place, if it comes back, is a copy that is not finished, and does
    /// not open by itself. Without such a pull it does nothing.
    ///
    /// `saving` is when edits are saved.
    ///
    /// `outsideChanges`: who tells the session that another program changed the folder.
    ///
    /// `folderAccess`: of the URL that the system gave the app for this folder, where `folder` was made of its path (`BookPlace.canonical`), which has no security scope. nil: that of `folder`.
    public static func open(_ folder: URL, locations: BookLocations, rules: any BookRules, outsideChanges: OutsideChanges, access: BookAccess = .edit, finishingSyncHere: Bool = false,
                            saving: BookSaving = BookSaving(), folderAccess: FileAccess? = nil) async throws -> BookSession {
        // Before the first look at the folder. It ends with the session, or here if the book does not open.
        let folderAccess = folderAccess ?? FileAccess(folder)
        defer { withExtendedLifetime(folderAccess) {} }
        let opened = try await offMain { try Opened(folder, locations, access, finishingSyncHere, rules.stagedStates) }
        let snapshot = BookSnapshot(revision: .next(), folder: opened.folder, bookID: opened.bookID, documents: opened.disk.documents,
                                    resources: opened.disk.resources)
        try await rules.validate(snapshot)
        let session = BookSession(opened, snapshot, rules, outsideChanges, access, locations, saving, folderAccess)
        if access == .edit {
            LiveSessions.shared.add(session)
            // `openNotices` has them.
            if let state = opened.state {
                KeptFiles.forget(state)
                try? await offMain { try locations.former?.forgetPull(opened.folder.path, locations, into: state) }
            }
        }
        await session.watch()
        return session
    }

    struct Opened: Sendable {
        let folder: URL
        let handle: FolderHandle
        let identity: FolderIdentity
        let state: StateFolder?
        let allowed: BookAllowances
        let home: BookHome?
        let lock: FileLock?
        let acrossApps: FolderLock?
        let disk: BookDisk
        let notices: [BookNotice]
        var bookID: String? { home == nil ? nil : state?.name }

        init(_ given: URL, _ locations: BookLocations, _ access: BookAccess, _ here: Bool, _ reader: (any StagedStateReader)?) throws {
            guard let path = try BookFiles.answer({ try BookFiles.realPath(given.path) }), let info = try BookFiles.answer({ try BookFiles.info(path) }) else {
                throw BookError.notABook("There is nothing at \(given.path).")
            }
            guard BookFiles.isDirectory(info) else { throw BookError.notABook("\(given.lastPathComponent) is not a folder.") }
            folder = URL(fileURLWithPath: path, isDirectory: true)
            handle = try FolderHandle(folder)
            identity = try FolderIdentity(path)
            if access == .edit {
                let result = try Coordinated().write(folder) { [identity] url in
                    // Only read, and asked again below: a folder that is no book gets no lock file either. One whose manifests are aside is a
                    // book, and they are put back once the lock is held.
                    if try !BookSaver.isManifestAside(url.path) { try Self.checkIsBook(url.path) }
                    var claim = BookClaim(url.path, locations)
                    // Before manifests are put back and a pull is finished: the Electron bridge may have the book.
                    let held = try claim.hold()
                    // The one that `handle` follows.
                    try held.check(identity)
                    // Here, since a save of another session may be under way until now.
                    if try BookSaver.isManifestAside(url.path) {
                        try BookFiles.checkWritable(url.path)
                        claim.restored = try BookSaver(folder: url.path, state: nil).restoreManifests()
                    }
                    try Self.checkIsBook(url.path)
                    // First, since the claim refuses a book that is half of one version and half of another.
                    let pulled = try PullRun.resume(url.path, locations, holding: held, here: here, reader: reader)
                    claim.restored.removeAll(where: pulled.finished.contains)
                    return (try claim.settle(), pulled.notices)
                }
                (state, home, lock, disk, notices) = (result.0.state, result.0.home, result.0.lock, result.0.disk, result.1 + result.0.notices)
                acrossApps = result.0.acrossApps
                allowed = try BookAllowances(result.0.state)
            } else {
                try Coordinated().read(folder) { url in
                    guard try BookSaver.isManifestAside(url.path) else { return try Self.checkIsBook(url.path) }
                    // Where it cannot be put back, it is read where it is.
                    do { try BookFiles.checkWritable(url.path) } catch BookError.notWritable { return }
                    throw BookError.interruptedSave("This book has an interrupted save. Open it for editing once to finish it.")
                }
                let (mine, former) = (try BookClaim.existing(path, locations), try locations.former?.book(at: path, locations))
                (state, home, lock, acrossApps, notices) = (mine?.0, nil, nil, nil, [])
                allowed = try mine.map { try BookAllowances($0.0) } ?? BookAllowances(approvals: try former?.isTaken == false ? former?.approvals() : nil)
                if try state?.sync()?.unfinished == true || former?.sync()?.unfinished == true { throw BookError.unfinishedSync }
                if let pending = try former?.unfinishedSave(in: path) ?? state.flatMap(PendingSave.find) {
                    throw BookError.interruptedSave("This book has an interrupted save. Open it for editing once to finish \(pending.path).")
                }
                let known = state
                disk = try Coordinated().read(folder) { url in
                    try PullSign.check(url.path, state: known, locations)
                    return try BookDisk.read(url, aside: true)
                }
                try BookFormat.check(disk.documents)
            }
        }

        /// Before anything is written for it anywhere: a folder that is no book gets no state folder and no lock file.
        private static func checkIsBook(_ path: String) throws {
            for name in [BookPath.project, BookPath.photos] where try BookFiles.infoIfPresent(path + "/" + name) == nil {
                throw BookError.notABook("Missing book file: \(name).")
            }
        }
    }
}
