import Foundation

/// A document's bytes on disk before and after a save; nil where there is no file. Equal when the save only relies on it:
/// if another program changes that file before an interrupted save is finished, it is not finished.
struct FileChange: Equatable, Sendable {
    let path: String
    let before: Data?
    let after: Data?
}

/// The points between two changes to the disk. Tests stop a save at each of them; `exchanged` and `returned` are where the
/// look at a displaced file can fail. After `synced` a save has succeeded, and an error at a later point is ignored.
enum SaveStep: Equatable, Sendable {
    case checked, staged(String), recording, recorded, exchanged(String), replaced(String), synced, returned(String), forgotten, cleaned, noted
}

/// Replaces files of a book folder so that a reader finds the old book or the new one.
///
/// One file is one atomic `rename`. Several files cannot be exchanged at one instant (only the whole folder could, and a
/// new folder would not be the one the document, Finder and iCloud Drive know, and would cost a copy of every photo where
/// the volume cannot clone). So a save of several files first writes down what it is about to do, in the state folder,
/// and whoever opens the book after a crash finishes it from there. An error, rather than a crash, takes the files back.
///
/// Each file is exchanged with its successor (`RENAME_SWAP`) rather than replaced, which leaves the displaced bytes in
/// hand: if they are not the ones the save was made from, another program wrote the file in the last instant, and its
/// version goes back in place.
///
/// While it is not known what a file holds, because it could not be read, neither the record nor the staging file is
/// removed.
struct BookSaver: Sendable {
    let folder: String
    /// Where the record of a save of several files goes. Without it only one file can be saved.
    let state: StateFolder?
    /// False on volumes without `RENAME_SWAP` (exFAT, some network shares), found out by trying.
    var swaps = true
    var probe: @Sendable (SaveStep) throws -> Void = { _ in }

    private func at(_ name: String) -> String { folder + "/" + name }

    /// One file of a save and its staging file, which holds the new bytes first, and the old ones once `moved`.
    private struct Exchange {
        let change: FileChange
        var slot: String
        var moved = false
        /// The files were exchanged, so the way back is another exchange.
        var swapped = false
    }

    func save(_ changes: [FileChange]) throws {
        if let state, try PendingSave.find(state: state) != nil { throw BookError.saveInterrupted("An earlier save is not finished yet.") }
        try replace(changes, recording: true)
    }

    private func replace(_ changes: [FileChange], recording: Bool) throws {
        let elsewhere = try changes.filter { try read(at($0.path), as: $0.path) != $0.before }.map(\.path)
        guard elsewhere.isEmpty else { throw BookError.changedOutside(elsewhere.sorted()) }
        var files = Self.ordered(changes.filter { $0.before != $0.after }).map { Exchange(change: $0, slot: at(BookPath.staging())) }
        guard !files.isEmpty else { return }
        try probe(.checked)

        var record: PendingSave?
        do {
            for file in files {
                guard let after = file.change.after else { continue }
                try makeParent(of: file.change.path)
                try BookFiles.writeDurably(after, to: file.slot, mode: mode(of: file.change.path))
                try probe(.staged(file.change.path))
            }
            if recording && files.count > 1 {
                guard let state else { throw BookError.readOnly }
                record = try PendingSave.publish(changes, slots: Dictionary(uniqueKeysWithValues: files.map { ($0.change.path, $0.slot) }), state: state, probe: probe)
                try probe(.recorded)
            }
            for index in files.indices {
                try forward(&files[index])
                try probe(.replaced(files[index].change.path))
            }
            try syncFolders(of: files)
            try probe(.synced)
        } catch {
            var problem = error as? BookError
            if case .saveInterrupted = problem {} else { problem = nil }
            var trouble: Error? = problem
            let moved = files.contains(where: \.moved)
            for index in files.indices.reversed() where files[index].moved {
                do { try back(&files[index]) } catch { trouble = trouble ?? error }
            }
            if trouble == nil {
                do {
                    if moved { try syncFolders(of: files) }
                    try record?.forget()
                } catch { trouble = error }
            }
            if let trouble {
                // The record stays, and with it the way to the new book.
                if let trouble = trouble as? BookError, case .saveInterrupted = trouble { throw trouble }
                throw BookError.saveInterrupted(trouble.localizedDescription)
            }
            for file in files { unlink(file.slot) }
            throw error
        }
        // The new book is in place. A record that cannot be removed only says so again to the next open.
        try? record?.forget()
        try? probe(.forgotten)
        for file in files {
            unlink(file.slot)
            if file.change.after == nil { removeEmptyFolders(of: file.change.path) }
        }
        try? probe(.cleaned)
    }

    private func syncFolders(of files: [Exchange]) throws {
        // Of a new file also the folders above its own, which may be as new.
        let parents = files.flatMap { file in BookPath.folders(of: file.change.path).suffix(file.change.before == nil ? .max : 1) }
        for parent in Set(parents) { try BookFiles.syncDirectory(at(parent)) }
        try BookFiles.syncDirectory(folder)
    }

    /// Texts first, then photos before the project that places them, then what goes: also a reader that knows nothing of
    /// the record finds each reference it follows.
    /// A text that only changes the case of its name must go before it can come.
    static func ordered(_ changes: [FileChange]) -> [FileChange] {
        let created = Set(changes.filter { $0.before == nil }.map { BookPath.folded($0.path) })
        func rank(_ change: FileChange) -> Int {
            if change.after == nil && created.contains(BookPath.folded(change.path)) { return -1 }
            if change.path == BookPath.photos { return 1 }
            if change.path == BookPath.project { return 2 }
            return change.after == nil ? 3 : 0
        }
        return changes.sorted { (rank($0), $0.path) < (rank($1), $1.path) }
    }

    /// Puts the new file in place. Counts as `moved` from the moment it is, whatever fails after that. Throws
    /// `changedOutside` when the file did not hold what the save was made from; `back` then restores what it did hold.
    private func forward(_ file: inout Exchange) throws {
        let (change, target) = (file.change, at(file.change.path))
        switch (change.before, change.after) {
        case (nil, _):
            guard try exclusiveRename(file.slot, target) else { throw BookError.changedOutside([change.path]) }
            file.moved = true
            try probe(.exchanged(change.path))
            return
        case (.some, nil):
            guard try exclusiveRename(target, file.slot) else { throw BookError.changedOutside([change.path]) }
            file.moved = true
        case (let before?, .some):
            if swaps {
                if renamex_np(file.slot, target, UInt32(RENAME_SWAP)) == 0 {
                    (file.moved, file.swapped) = (true, true)
                    break
                }
                if errno == ENOENT { throw BookError.changedOutside([change.path]) }
                guard Self.unsupported.contains(errno) else { throw BookFiles.failure("Replacing", target) }
            }
            // Without an exchange, a write between this look and the rename is lost. The old bytes are written out first,
            // so that the way back is only a rename.
            let old = at(BookPath.staging())
            try BookFiles.writeDurably(before, to: old, mode: mode(of: change.path))
            guard try read(target, as: change.path) == before else {
                unlink(old)
                throw BookError.changedOutside([change.path])
            }
            guard rename(file.slot, target) == 0 else {
                let error = BookFiles.failure("Replacing", target)
                unlink(old)
                throw error
            }
            (file.moved, file.slot) = (true, old)
            try probe(.exchanged(change.path))
            return
        }
        try probe(.exchanged(change.path))
        guard try read(file.slot, as: change.path) == change.before else { throw BookError.changedOutside([change.path]) }
    }

    /// Takes `forward` back: what it displaced returns to its place, unless another program has written the file since,
    /// whose version stays. Throws when it cannot tell, and then every version is still in one of the two files.
    private func back(_ file: inout Exchange) throws {
        let (change, target) = (file.change, at(file.change.path))
        if file.swapped {
            guard renamex_np(file.slot, target, UInt32(RENAME_SWAP)) == 0 else { throw lost(file, BookFiles.failure("Restoring", target)) }
            do {
                try probe(.returned(change.path))
                // A version newer than ours came out: it is the one to stay.
                if try read(file.slot, as: change.path) != change.after {
                    guard renamex_np(file.slot, target, UInt32(RENAME_SWAP)) == 0 else { throw BookFiles.failure("Restoring", target) }
                }
            } catch { throw lost(file, error) }
        } else if change.after == nil {
            // Something newer in its place stays, and what it replaces is out of date.
            do { _ = try exclusiveRename(file.slot, target) } catch { throw lost(file, error) }
        } else if change.before == nil {
            guard try exclusiveRename(target, file.slot) else { file.moved = false; return }
            do {
                try probe(.returned(change.path))
                if try read(file.slot, as: change.path) != change.after { _ = try exclusiveRename(file.slot, target) }
            } catch { throw lost(file, error) }
        } else {
            try probe(.returned(change.path))
            if try read(target, as: change.path) == change.after {
                guard rename(file.slot, target) == 0 else { throw BookFiles.failure("Restoring", target) }
            }
        }
        file.moved = false
    }

    /// The staging file may hold the only copy of what another program wrote: gives it a name that is never swept.
    private func lost(_ file: Exchange, _ error: Error) -> BookError {
        let known = [file.change.before, file.change.after].map { $0.map(BookFiles.digest) }
        let place = keep(file.slot, as: file.change.path, unless: known)
        return .saveInterrupted(error.localizedDescription + (place.map { " \(file.change.path) as it was found is kept in \($0.lastPathComponent)." } ?? ""))
    }

    private func keep(_ slot: String, as path: String, unless known: [String?]) -> URL? {
        guard (try? BookFiles.info(slot)) != nil else { return nil }
        if let bytes = try? read(slot, as: path), known.contains(BookFiles.digest(bytes)) { return nil }
        let kept = at(BookPath.kept())
        return rename(slot, kept) == 0 ? URL(fileURLWithPath: kept) : nil
    }

    private static let unsupported = [ENOTSUP, EOPNOTSUPP, EINVAL, ENOSYS]

    /// False when `target` exists, or `source` does not.
    func exclusiveRename(_ source: String, _ target: String) throws -> Bool {
        if swaps {
            if renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 { return true }
            if errno == EEXIST || errno == ENOENT { return false }
            guard Self.unsupported.contains(errno) else { throw BookFiles.failure("Replacing", target) }
        }
        guard try BookFiles.infoIfPresent(target) == nil, try BookFiles.infoIfPresent(source) != nil else { return false }
        guard rename(source, target) == 0 else { throw BookFiles.failure("Replacing", target) }
        return true
    }

    /// The bytes at `file`, which is `path` or what was displaced from it; nil where there is no plain file.
    private func read(_ file: String, as path: String) throws -> Data? {
        do {
            // A manifest may be a link inside the book, and still is one in the slot beside it.
            if BookPath.manifests.contains(path) { return try BookDisk.manifest((file as NSString).lastPathComponent, in: folder) }
            return try BookFiles.read(file, maximum: BookPath.maximumSize(path), exactName: file == at(path))
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain
            && [ENOENT, ENOTDIR, ELOOP, EFTYPE, EFBIG].contains(Int32(error.code)) {
            return nil
        }
    }

    private func mode(of path: String) throws -> mode_t {
        try BookFiles.infoIfPresent(at(path), following: true).map { $0.st_mode & 0o777 } ?? 0o644
    }

    /// The folder of a new text, which must be the book's own and not a link out of it.
    private func makeParent(of path: String) throws {
        var folder = self.folder
        for name in path.split(separator: "/").dropLast() {
            folder += "/" + name
            if mkdir(folder, 0o755) != 0 && errno != EEXIST { throw BookFiles.failure("Creating", folder) }
            guard BookFiles.isDirectory(try BookFiles.info(folder)) else { throw BookFiles.failure("Opening", folder, ENOTDIR) }
        }
    }

    /// A folder left behind could later stand where a file of that name goes.
    private func removeEmptyFolders(of path: String) {
        for parent in BookPath.folders(of: path).reversed() where parent != BookPath.texts { rmdir(at(parent)) }
    }

    // MARK: - After a crash

    /// Finishes the save this store left unfinished, then removes the staging files of dead saves. Only by the writer.
    func recover() throws -> [BookNotice] {
        guard let state else { return [] }
        var notices: [BookNotice] = []
        while let pending = try PendingSave.find(state: state) {
            for file in pending.files {
                // The save died between an exchange and the look at what came out.
                if let slot = file.slot, let place = keep(at(slot), as: file.path, unless: [file.before, file.after]) {
                    notices.append(.kept(path: file.path, at: place))
                }
            }
            let foreign = try bring(pending)
            // Else each file is whole and the book reads, and what was written since is newer than this save.
            if foreign.isEmpty { try pending.forget() } else { notices.append(.saveSetAside(paths: foreign, record: try pending.setAside())) }
        }
        try PendingSave.sweep(state)
        try sweep()
        return notices
    }

    /// Puts the files as a record says, unless some hold neither what it found nor what it wrote: then these are
    /// returned, and nothing is changed.
    func bring(_ pending: PendingSave) throws -> [String] {
        let files = try pending.files.map { file in (file, try read(at(file.path), as: file.path)) }
        let foreign = files.filter { file, now in
            let digest = now.map(BookFiles.digest)
            return digest != file.before && digest != file.after
        }.map(\.0.path).sorted()
        guard foreign.isEmpty else { return foreign }
        try replace(files.compactMap { file, now in
            switch file.content {
            case .keep: return nil
            case .write(let after): return FileChange(path: file.path, before: now, after: after)
            case .remove: return FileChange(path: file.path, before: now, after: nil)
            }
        }, recording: false)
        return []
    }

    func sweep() throws {
        for name in try BookFiles.names(in: folder) where BookPath.isStaging(name) {
            if let info = try? BookFiles.info(at(name)), !BookFiles.isDirectory(info) { unlink(at(name)) }
        }
    }
}
