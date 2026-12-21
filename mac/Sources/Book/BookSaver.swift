import Foundation

/// A document's bytes on disk before and after a save; nil where there is no file. Equal when the save only relies on it.
struct FileChange: Equatable, Sendable {
    let path: String
    let before: Data?
    let after: Data?
}

/// The points between two changes to the disk. Tests stop a save at each of them.
enum SaveStep: Equatable, Sendable {
    case checked, staged(String), recorded, replaced(String), synced, forgotten
}

/// Replaces files of a book folder so that a reader finds the old book or the new one.
///
/// One file is one atomic `rename`. Several files cannot be exchanged at one instant (only the whole folder could, and a
/// new folder is another book to macOS and to Electron: its approvals, sync record and history hang on the folder's
/// inode). So a save of several files first writes down what it is about to do, in the state folder, and whoever opens
/// the book after a crash finishes it from there. An error, rather than a crash, takes the files back.
///
/// Each file is exchanged with its successor (`RENAME_SWAP`) rather than replaced, which leaves the displaced bytes in
/// hand: if they are not the ones the save was made from, another program wrote the file in the last instant, and its
/// version goes back in place.
struct BookSaver: Sendable {
    let folder: String
    let state: StateFolder
    /// False on volumes without `RENAME_SWAP` (exFAT, some network shares), found out by trying.
    var swaps = true
    var probe: @Sendable (SaveStep) throws -> Void = { _ in }

    private func at(_ name: String) -> String { folder + "/" + name }

    func save(_ changes: [FileChange]) throws {
        guard try PendingSave.find(folder: folder, state: state) == nil else {
            throw BookError.saveInterrupted("An earlier save is not finished yet.")
        }
        try replace(changes, recording: true)
    }

    private func replace(_ changes: [FileChange], recording: Bool) throws {
        let moved = try changes.filter { try read(at($0.path), as: $0.path) != $0.before }.map(\.path)
        guard moved.isEmpty else { throw BookError.changedOutside(moved.sorted()) }
        let writes = Self.ordered(changes.filter { $0.before != $0.after })
        guard !writes.isEmpty else { return }
        try probe(.checked)

        var slots: [String: String] = [:]
        var done: [FileChange] = []
        var record: PendingSave?
        do {
            for change in writes {
                let slot = at(BookPath.staging())
                slots[change.path] = slot
                guard let after = change.after else { continue }
                try makeParent(of: change.path)
                try BookFiles.writeDurably(after, to: slot, mode: mode(of: change.path))
                try probe(.staged(change.path))
            }
            if recording && writes.count > 1 {
                record = try PendingSave.publish(writes, state: state)
                try probe(.recorded)
            }
            for change in writes {
                guard try move(change.path, slot: slots[change.path]!, from: change.before, to: change.after) else {
                    throw BookError.changedOutside([change.path])
                }
                done.append(change)
                try probe(.replaced(change.path))
            }
            for parent in Set(writes.map { (at($0.path) as NSString).deletingLastPathComponent }).union([folder]) {
                try BookFiles.syncDirectory(parent)
            }
            try probe(.synced)
        } catch {
            do {
                for change in done.reversed() {
                    // False when another program has written the file since: its version stays.
                    _ = try move(change.path, slot: slots[change.path]!, from: change.after, to: change.before)
                }
                if !done.isEmpty { try BookFiles.syncDirectory(folder) }
                try record?.forget()
            } catch let second {
                // The record stays, and with it the way to the new book.
                if record != nil { throw BookError.saveInterrupted(second.localizedDescription) }
            }
            for slot in slots.values { unlink(slot) }
            throw error
        }
        // The new book is in place. A record that cannot be removed only says so again to the next open.
        try? record?.forget()
        try? probe(.forgotten)
        for slot in slots.values { unlink(slot) }
    }

    /// Texts first, then photos before the project that places them, then what goes: also a reader that knows nothing of
    /// the record finds each reference it follows.
    static func ordered(_ changes: [FileChange]) -> [FileChange] {
        func rank(_ change: FileChange) -> Int {
            if change.path == BookPath.photos { return 1 }
            if change.path == BookPath.project { return 2 }
            return change.after == nil ? 3 : 0
        }
        return changes.sorted { (rank($0), $0.path) < (rank($1), $1.path) }
    }

    /// Brings `path` from one content to the other, together with `slot`, which holds the new bytes and then the old ones.
    /// False, and nothing changed, when it did not hold `before`.
    private func move(_ path: String, slot: String, from before: Data?, to after: Data?) throws -> Bool {
        let target = at(path)
        switch (before, after) {
        case (nil, _):
            return try exclusiveRename(slot, target)
        case (.some, nil):
            guard try exclusiveRename(target, slot) else { return false }
            if (try? read(slot, as: path)) == before { return true }
            _ = try exclusiveRename(slot, target)
            return false
        case (let before?, let after?):
            if swaps {
                if renamex_np(slot, target, UInt32(RENAME_SWAP)) == 0 {
                    if (try? read(slot, as: path)) == before { return true }
                    renamex_np(slot, target, UInt32(RENAME_SWAP))
                    // A version newer still came out instead of ours: it is the one to stay.
                    if (try? read(slot, as: path)) != after { renamex_np(slot, target, UInt32(RENAME_SWAP)) }
                    return false
                }
                if errno == ENOENT { return false }
                guard [ENOTSUP, EOPNOTSUPP, EINVAL, ENOSYS].contains(errno) else { throw BookFiles.failure("Replacing", target) }
            }
            // Without an exchange, a write between this look and the rename is lost.
            guard try read(target, as: path) == before else { return false }
            guard rename(slot, target) == 0 else { throw BookFiles.failure("Replacing", target) }
            try BookFiles.writeDurably(before, to: slot)
            return true
        }
    }

    /// False when `target` exists, or `source` does not.
    private func exclusiveRename(_ source: String, _ target: String) throws -> Bool {
        if swaps {
            if renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 { return true }
            if errno == EEXIST || errno == ENOENT { return false }
            guard [ENOTSUP, EOPNOTSUPP, EINVAL, ENOSYS].contains(errno) else { throw BookFiles.failure("Replacing", target) }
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
            return try BookFiles.read(file, maximum: BookPath.maximumSize(path))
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

    // MARK: - After a crash

    /// Finishes saves this store or Electron left unfinished, then removes the staging files of dead saves. Only by the
    /// writer. Returns the files of a record of this store that was set aside, because they were changed since.
    @discardableResult
    func recover() throws -> [String] {
        var setAside: [String] = []
        while let pending = try PendingSave.find(folder: folder, state: state) {
            let files = try pending.files.map { file in (file, try read(at(file.path), as: file.path)) }
            let foreign = files.filter { file, now in
                let digest = now.map(BookFiles.digest)
                return digest != file.before && digest != file.after
            }.map(\.0.path).sorted()
            if foreign.isEmpty {
                try replace(files.compactMap { file, now in
                    switch file.content {
                    case .keep: return nil
                    case .write(let after): return FileChange(path: file.path, before: now, after: after)
                    case .remove: return FileChange(path: file.path, before: now, after: nil)
                    }
                }, recording: false)
                try pending.finish(folder: folder, state: state)
            } else if pending.isElectron {
                throw BookError.interruptedSave("\(foreign.joined(separator: " and ")) changed outside ImageFlow during an interrupted save. "
                    + "Preserve \(pending.path) and restore the file to its recorded original or saved bytes before reopening.")
            } else {
                // Each file is whole and the book reads, and what was written since is newer than this save.
                try pending.setAside()
                setAside += foreign
            }
        }
        for name in try FileManager.default.contentsOfDirectory(atPath: folder) where BookPath.isStaging(name) {
            if let info = try? BookFiles.info(at(name)), !BookFiles.isDirectory(info) { unlink(at(name)) }
        }
        return setAside
    }
}
