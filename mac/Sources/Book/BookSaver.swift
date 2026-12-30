import Foundation

/// A document's bytes on disk before and after a save; nil where there is no file. Equal when the save only relies on it:
/// if another program changes that file before an interrupted save is finished, it is not finished.
struct FileChange: Equatable, Sendable {
    let path: String
    let before: Data?
    let after: Data?
}

/// The points between two changes to the disk. Tests stop a save at each of them; `looked` is the last instant before a file is
/// replaced, `exchanged` and `returned` are where the look at a displaced file can fail. After `synced` a save has succeeded, and an error at a later point is ignored.
package enum SaveStep: Equatable, Sendable {
    case checked, staged(String), recording, recorded, looked(String), exchanged(String), replaced(String), synced, returned(String), forgotten, cleaned, noted
    /// Those of a pull (`PullRun`): all is staged beside the book, the book folder says that a pull is under way, the marker is there, a file of the template or the like has its new contents or is gone, the
    /// documents are saved, everything is in place and flushed, and the record says so.
    case pullPrepared, pullSigned, pullMarked, pullPlaced(String), pullRemoved(String), pullSaved, pullSettled, pullRecorded
}

/// Replaces files of a book folder so that a reader finds the old book or the new one.
///
/// One file is one atomic `rename`. Several files cannot be exchanged at one instant (only the whole folder could, and a
/// new folder would not be the one the document, Finder and iCloud Drive know, and would cost a copy of every photo where
/// the volume cannot clone). So a save of several files first writes down what it is about to do, in the state folder,
/// and whoever opens the book after a crash finishes it from there. An error, rather than a crash, takes the files back.
///
/// Each file is exchanged with its successor (`exchange`) rather than replaced, which leaves the displaced file in
/// hand: if it does not hold what the save was made from, another program wrote it in the last instant, and its
/// version goes back in place. A program that had the file open may still write into the displaced one. So it is looked at
/// again when all files are in place, and once more just before it is deleted.
///
/// A program may also replace the displaced file under the name it has here: `Data.write` with `.atomic` first asks the system where the
/// file it replaces is, and when that is while it is moved, the answer is the staging name (seen on macOS 26). It writes there when it is
/// ready, which may be after the last look. So a displaced file gets another name before that look (`leave`), and is deleted under that one.
/// Every such name is remembered while this process runs, and noted for the next opening (`Names`): a file there is deleted only when it holds what is known.
///
/// While it is not known what a file holds, because it could not be read, neither the record nor the staging file is
/// removed.
package struct BookSaver: Sendable {
    let folder: String
    /// Where the record of a save of several files goes. Without it only one file can be saved.
    let state: StateFolder?
    /// How a file gives way to its successor, by what the volume can do.
    package enum Way: CaseIterable, Sendable {
        /// Both are exchanged at one instant (APFS).
        case exchange
        /// It is moved aside, and the successor takes the name if nobody else has meanwhile (HFS+). For an instant there is no file,
        /// so a save of one file has a record, too.
        case aside
        /// It is replaced, right after a last look (exFAT, FAT, some network shares).
        case replace
    }
    /// Only set by tests; else what the volume can do.
    var way: Way?
    private var volumeWay: Way {
        let values = try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.volumeSupportsSwapRenamingKey, .volumeSupportsExclusiveRenamingKey])
        if values?.volumeSupportsSwapRenaming == true { return .exchange }
        return values?.volumeSupportsExclusiveRenaming == true ? .aside : .replace
    }
    var probe: @Sendable (SaveStep) throws -> Void = { _ in }
    /// What the user should know, also of a save that fails.
    var found = Found()

    package init(folder: String, state: StateFolder?, way: Way? = nil, probe: @escaping @Sendable (SaveStep) throws -> Void = { _ in }, found: Found = Found()) {
        (self.folder, self.state, self.way, self.probe, self.found) = (folder, state, way, probe, found)
    }

    package final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private var notices: [BookNotice] = []
        package init() {}
        package var all: [BookNotice] { lock.withLock { notices } }
        func add(_ notice: BookNotice) { lock.withLock { notices.append(notice) } }
    }

    private func at(_ name: String) -> String { folder + "/" + name }

    /// One file of a save and its staging file, which holds the new bytes first, and the old ones once `moved`.
    private struct Exchange {
        let change: FileChange
        var slot: String
        var moved = false
        /// The files were exchanged, so the way back is another exchange.
        var swapped = false
        /// It gave way (`giveWay`): the way back leaves an instant without a file, too, and the old one has a name that says so.
        var isAside = false
        /// The staging name may be known to another program, as a file of the book had it.
        var isShared: Bool { moved && held == nil }
        /// Without an exchange: the displaced file, which has no name any more.
        var held: HeldFile?
        /// The digests of what need not be kept.
        let known: [String?]
        /// All its hidden names, which are in the note of this save, and those of them that are for later.
        var names: [String] = [], spare: [String] = []

        init(_ change: FileChange, _ slot: String) {
            (self.change, self.slot, known) = (change, slot, [change.before, change.after].map { $0.map(BookFiles.digest) })
        }
    }

    /// A staging name for a file of a save that has begun. From now on what is found there is looked at before it is deleted.
    private func nextName(_ file: inout Exchange) -> String {
        let name = file.spare.popLast() ?? BookPath.staging()
        remember(name, file)
        return at(name)
    }
    private func remember(_ name: String, _ file: Exchange) { Self.unnoted[name] = Doubt(slot: name, path: file.change.path, known: file.known, names: file.names) }

    /// Returns the files that are not saved after all: another program wrote into the displaced one when the save was already
    /// done, and its version is in place again.
    @discardableResult
    func save(_ changes: [FileChange]) throws -> [String] {
        if let state, try PendingSave.find(state: state) != nil { throw BookError.saveInterrupted("An earlier save is not finished yet.") }
        // A save deletes nothing that it has not looked at itself, so it does not wait for what cannot be kept or removed now.
        try? settleNames()
        return try replace(changes, recording: true)
    }

    @discardableResult
    private func replace(_ changes: [FileChange], recording: Bool) throws -> [String] {
        let elsewhere = try changes.filter { try read(at($0.path), as: $0.path) != $0.before }.map(\.path)
        guard elsewhere.isEmpty else { throw BookError.changedOutside(elsewhere.sorted()) }
        var files = Self.ordered(changes.filter { $0.before != $0.after }).map { Exchange($0, at(BookPath.staging())) }
        guard !files.isEmpty else { return [] }
        try probe(.checked)
        let way = self.way ?? volumeWay
        let hasGap = way == .aside && state != nil && files.contains { $0.change.before != nil && $0.change.after != nil }

        var record: PendingSave?
        do {
            for file in files {
                guard let after = file.change.after else { continue }
                try makeParent(of: file.change.path)
                try BookFiles.writeDurably(after, to: file.slot, mode: mode(of: file.change.path))
                try probe(.staged(file.change.path))
            }
            if recording && (files.count > 1 || hasGap) {
                guard let state else { throw BookError.readOnly }
                record = try PendingSave.publish(changes, slots: Dictionary(uniqueKeysWithValues: files.map { ($0.change.path, $0.slot) }), state: state, probe: probe)
                try probe(.recorded)
            }
            for index in files.indices {
                files[index].spare = (0..<4).map { _ in BookPath.staging() }
                files[index].names = [(files[index].slot as NSString).lastPathComponent] + files[index].spare
            }
            note(files)
            for index in files.indices {
                remember((files[index].slot as NSString).lastPathComponent, files[index])
                do { try forward(&files[index], way) } catch let error as BookFiles.Unsure {
                    // The staging file may be ours or theirs.
                    throw lost(files[index], error)
                }
                try probe(.replaced(files[index].change.path))
            }
            try syncFolders(of: files)
            for index in files.indices { try check(&files[index]) }
            try probe(.synced)
        } catch {
            var problem = error as? BookError
            if case .saveInterrupted = problem {} else { problem = nil }
            var trouble: Error? = problem
            let moved = files.contains(where: \.moved)
            let shared = files.map(\.isShared)
            for index in files.indices.reversed() where files[index].moved {
                do { try back(&files[index]) } catch { trouble = trouble ?? (error is BookFiles.Unsure ? lost(files[index], error) : error) }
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
            for index in files.indices { if shared[index] { discard(files[index]) } else { BookFiles.remove(files[index].slot) } }
            throw error
        }
        // What was moved aside gets a name that is swept, as nothing says any more whose it is once the record is gone.
        for index in files.indices where files[index].slot == at(BookPath.aside(files[index].change.path)) {
            let slot = nextName(&files[index])
            if (try? BookFiles.move(files[index].slot, slot)) == 0 { files[index].slot = slot }
        }
        // The new book is in place. A record that cannot be removed only says so again to the next open.
        try? record?.forget()
        try? probe(.forgotten)
        var late: [String] = []
        var trouble: Error?
        for index in files.indices {
            let path = files[index].change.path
            let isShared = files[index].isShared
            if isShared && files[index].change.before != nil { leave(&files[index]) }
            do { try check(&files[index]) } catch {
                late.append(path)
                do { try back(&files[index]) } catch {
                    trouble = trouble ?? error
                    continue
                }
                try? syncFolders(of: [files[index]])
                if isShared { discard(files[index]) } else { BookFiles.remove(files[index].slot) }
                continue
            }
            BookFiles.remove(files[index].slot)
            if files[index].moved && files[index].change.after == nil { removeEmptyFolders(of: path) }
        }
        if let trouble { throw trouble }
        try? probe(.cleaned)
        return late
    }

    /// Throws `changedOutside` when the displaced file no longer holds what the save was made from.
    private func check(_ file: inout Exchange) throws {
        let change = file.change
        guard file.moved, let before = change.before else { return }
        guard let held = file.held else {
            guard try read(file.slot, as: change.path) == before else { throw BookError.changedOutside([change.path]) }
            return
        }
        let bytes = try held.read(maximum: BookPath.maximumSize(change.path))
        guard bytes != before else { return }
        // So that `back` puts their version in place, not the one before it.
        BookFiles.remove(file.slot)
        file.slot = nextName(&file)
        try BookFiles.writeDurably(bytes, to: file.slot, mode: mode(of: change.path))
        throw BookError.changedOutside([change.path])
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
    private func forward(_ file: inout Exchange, _ way: Way) throws {
        let (change, target) = (file.change, at(file.change.path))
        switch (change.before, change.after) {
        case (nil, _):
            try probe(.looked(change.path))
            guard try exclusiveRename(file.slot, target) else { throw BookError.changedOutside([change.path]) }
            file.moved = true
            try probe(.exchanged(change.path))
            return
        case (.some, nil):
            try probe(.looked(change.path))
            guard try exclusiveRename(target, file.slot) else { throw BookError.changedOutside([change.path]) }
            file.moved = true
        case (let before?, .some):
            if way == .aside {
                try giveWay(&file, before)
                break
            }
            if way == .exchange {
                try probe(.looked(change.path))
                let code = try Self.exchange(file.slot, target)
                if code == 0 {
                    (file.moved, file.swapped) = (true, true)
                    break
                }
                if code == ENOENT { throw BookError.changedOutside([change.path]) }
                guard Self.unsupported.contains(code) else { throw BookFiles.failure("Replacing", target, code) }
            }
            // Without an exchange a file that takes this one's place between the last look at it and the rename is lost. What is
            // written into this one is not. The old bytes are written out first, so that the way back is only a rename.
            let old = nextName(&file)
            try BookFiles.writeDurably(before, to: old, mode: mode(of: change.path))
            do {
                file.held = try HeldFile(target)
                guard try read(target, as: change.path) == before else { throw BookError.changedOutside([change.path]) }
                try probe(.looked(change.path))
                // The very last thing: from here to the rename is the time in which a write can be lost.
                guard try file.held?.isAt(target) != false else { throw BookError.changedOutside([change.path]) }
                let code = try BookFiles.move(file.slot, target)
                guard code == 0 else { throw BookFiles.failure("Replacing", target, code) }
            } catch {
                BookFiles.remove(old)
                throw error
            }
            (file.moved, file.slot) = (true, old)
            try probe(.exchanged(change.path))
            return try check(&file)
        }
        try probe(.exchanged(change.path))
        guard try read(file.slot, as: change.path) == change.before else { throw BookError.changedOutside([change.path]) }
    }

    /// Moves the file aside and puts the new one in its place. A file that somebody else has put there meanwhile stays.
    private func giveWay(_ file: inout Exchange, _ before: Data) throws {
        let (path, target, aside) = (file.change.path, at(file.change.path), at(BookPath.aside(file.change.path)))
        let known = [BookFiles.digest(before)]
        try endAside(path, unless: known, names: file.names)
        guard try exclusiveRename(target, aside) else { throw BookError.changedOutside([path]) }
        do {
            try probe(.looked(path))
            guard try exclusiveRename(file.slot, target) else { throw BookError.changedOutside([path]) }
        } catch {
            if (try? exclusiveRename(aside, target)) != true {
                // Without a file at its place the record stays, and the next save or opening brings the old one back.
                guard (try? BookFiles.infoIfPresent(target)) != nil else { throw BookError.saveInterrupted(error.localizedDescription) }
                // If it cannot be kept it stays aside, and the next save or opening sees to it.
                do {
                    try remove(aside, as: path, unless: known, names: file.names)
                } catch {}
            }
            throw error
        }
        (file.moved, file.slot, file.isAside) = (true, aside, true)
    }

    /// Ends what `giveWay` left undone when the process ended, or says that nothing is. `isCut`: no record says so, so it is news to the user.
    private func endAside(_ path: String, unless known: [String?], names: [String] = [], isCut: Bool = false) throws {
        let aside = at(BookPath.aside(path))
        guard try BookFiles.infoIfPresent(aside) != nil else { return }
        do {
            try makeParent(of: path)
            if try exclusiveRename(aside, at(path)) {
                if isCut { found.add(.broughtBack(path: path)) }
                return
            }
            // Only beside a file that is there is it one too many.
            guard try BookFiles.infoIfPresent(at(path)) != nil else { throw BookFiles.failure("Restoring", at(path), ENOENT) }
        } catch where BookFiles.isMissing(error) {
            // It has no place any more: a file is where its folder was, say.
            if let place = try keep(aside, as: path, unless: []) { found.add(.kept(path: path, at: place)) }
            return
        }
        try remove(aside, as: path, unless: known, names: names)
    }

    /// Ends every other save that was cut off with a file aside, of which no record here says anything: it ran on another Mac, or the record is
    /// lost. A file that is missing is brought back. If it was deleted after such a save, that brings it back too, which loses nothing.
    /// If there is one, it is not known which is newer: the one that is aside is kept.
    /// The same of what another program wrote under the name of a staging file that was gone (`leave`).
    func endAsides() throws {
        try settleNames()
        let project = try read(at(BookPath.project), as: BookPath.project)
        var paths: [String] = []
        for (name, path) in try BookDisk.asides(folder, project) {
            guard let path else {
                if let place = try keep(at(name), as: BookPath.project, unless: []) { found.add(.kept(path: BookPath.texts, at: place)) }
                continue
            }
            try endAside(path, unless: [try read(at(path), as: path).map(BookFiles.digest)], isCut: true)
            paths.append(path)
        }
        if !paths.isEmpty { try flush(paths) }
    }

    /// Whether a manifest is missing only because a save was cut off, perhaps on another Mac.
    static func isManifestAside(_ folder: String) throws -> Bool {
        try BookPath.manifests.contains {
            try BookFiles.infoIfPresent(folder + "/" + $0) == nil && BookFiles.infoIfPresent(folder + "/" + BookPath.aside($0)) != nil
        }
    }

    /// Brings such manifests back, and returns which.
    func restoreManifests() throws -> [String] {
        let restored = try BookPath.manifests.sorted().filter {
            try BookFiles.infoIfPresent(at($0)) == nil && exclusiveRename(at(BookPath.aside($0)), at($0))
        }
        try BookFiles.syncDirectory(folder)
        return restored
    }

    /// Takes `forward` back: what it displaced returns to its place, unless another program has written the file since,
    /// whose version stays. Throws when it cannot tell, and then every version is still in one of the two files.
    private func back(_ file: inout Exchange) throws {
        let (change, target) = (file.change, at(file.change.path))
        if file.swapped {
            let code = try Self.exchange(file.slot, target)
            guard code == 0 else { throw lost(file, BookFiles.failure("Restoring", target, code)) }
            do {
                try probe(.returned(change.path))
                // A version newer than ours came out: it is the one to stay.
                if try read(file.slot, as: change.path) != change.after {
                    let code = try Self.exchange(file.slot, target)
                    guard code == 0 else { throw BookFiles.failure("Restoring", target, code) }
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
        } else if file.isAside {
            try probe(.returned(change.path))
            try takeBack(&file)
        } else {
            try probe(.returned(change.path))
            // Without a name that is only taken if it is free, what takes this one's place between the last look and the rename is lost.
            let now = try HeldFile(target)
            if try read(target, as: change.path) == change.after, try now?.isAt(target) != false {
                let code = try BookFiles.move(file.slot, target)
                guard code == 0 else { throw BookFiles.failure("Restoring", target, code) }
            }
        }
        file.moved = false
    }

    /// The way back where nothing can be exchanged: the new file leaves, is looked at, and the old one takes the name if nobody else has meanwhile.
    /// The old one has the name again by which it is brought back if the process ends while there is no file.
    private func takeBack(_ file: inout Exchange) throws {
        let (path, target, aside) = (file.change.path, at(file.change.path), at(BookPath.aside(file.change.path)))
        if file.slot != aside {
            try remove(aside, as: path, unless: file.known, names: file.names)
            guard try exclusiveRename(file.slot, aside) else { throw BookFiles.failure("Restoring", target, EEXIST) }
            file.slot = aside
        }
        let out = nextName(&file)
        guard try exclusiveRename(target, out) else {
            // Somebody deleted it.
            _ = try exclusiveRename(aside, target)
            return
        }
        let isOurs: Bool
        do { isOurs = try read(out, as: path) == file.change.after } catch {
            _ = try? exclusiveRename(out, target)
            throw error
        }
        // A version newer than ours came out: it is the one to stay, unless there is one newer still.
        _ = try exclusiveRename(isOurs ? aside : out, target)
        try remove(out, as: path, unless: file.known, names: file.names)
    }

    /// The staging file may hold the only copy of what another program wrote: gives it a name that is never swept.
    private func lost(_ file: Exchange, _ error: Error) -> BookError {
        let known = file.known
        var place: URL?
        var name: String?
        do { place = try keep(file.slot, as: file.change.path, unless: known) } catch {
            doubt(file, known)
            name = (file.slot as NSString).lastPathComponent
        }
        name = place?.lastPathComponent ?? name
        return .saveInterrupted(error.localizedDescription + (name.map { " \(file.change.path) as it was found is kept in \($0)." } ?? ""))
    }

    // MARK: - Files in doubt

    /// A staging file that may hold the only copy of what another program wrote to `path`.
    private struct Doubt {
        let slot: String
        /// nil when that is not known.
        var path: String?
        /// The digests of what need not be kept.
        var known: [String?] = []
        /// The other hidden names of the same file, which are noted where this one is.
        var names: [String] = []
        /// It holds only what is known, but could not be removed when it was this file.
        var stuck: FileStamp?
    }
    package static let doubtPrefix = "doubt-"

    /// Those of which not even a note could be written, and names under which something may still arrive, for as long as this process runs.
    /// Staging names are never the same, and none is forgotten: nobody knows when the other program writes.
    private final class Unnoted: @unchecked Sendable {
        private let lock = NSLock()
        private var doubts: [String: Doubt] = [:]
        subscript(_ slot: String) -> Doubt? {
            get { lock.withLock { doubts[slot] } }
            set { lock.withLock { doubts[slot] = newValue } }
        }
        func forget() { lock.withLock { doubts = [:] } }
    }
    private static let unnoted = Unnoted()

    /// For tests, which open what a killed process left: the next one knows only what is noted.
    static func forgetNames() { unnoted.forget() }

    /// The hidden names of a save, noted before it moves the first file, so that the next opening looks at what it finds there. Not flushed, as every save would
    /// wait for it: it is there after the process ended in whatever way, but perhaps not after a power loss.
    private struct Names: Codable {
        struct File: Codable { let path: String, before: String?, after: String?, names: [String] }
        var version = 1
        let files: [File]
    }
    static let namesPrefix = "names-"
    /// So many saves are noted. A program that writes later than that is not reckoned with.
    private static let notedSaves = 8

    /// Without a note only this process knows them. That is no reason not to save.
    private func note(_ files: [Exchange]) {
        guard let state else { return }
        let names = Names(files: files.map { .init(path: $0.change.path, before: $0.known[0], after: $0.known[1], names: $0.names) })
        // Numbered, as the clock may be set back.
        let earlier = ((try? BookFiles.names(in: state.path)) ?? []).filter { $0.hasPrefix(Self.namesPrefix) }.sorted()
        let last = earlier.last.flatMap { Int($0.dropFirst(Self.namesPrefix.count).prefix(16)) } ?? 0
        let name = Self.namesPrefix + String(format: "%016ld-", last + 1) + BookFiles.newName() + ".json"
        guard (try? BookFiles.writeNew(JSONEncoder().encode(names), to: state.path + "/" + name)) != nil else { return }
        for old in earlier.dropLast(Self.notedSaves - 1) { BookFiles.remove(state.path + "/" + old) }
    }

    /// The names go where the next opening looks: `state` is not kept for them.
    package static func handOver(_ state: StateFolder, to other: StateFolder) throws {
        for name in try BookFiles.names(in: state.path) where name.hasPrefix(namesPrefix) { _ = try BookFiles.move(state.path + "/" + name, other.path + "/" + name) }
    }

    /// Whether a name in `folder` is one of these, so that `endAsides` has something to do. Not for a file it could do nothing about before, or each look would try.
    static func isUnsettled(_ name: String, in folder: String) -> Bool {
        guard let doubt = unnoted[name] else { return false }
        return doubt.stuck == nil || (try? BookFiles.info(folder + "/" + name)).map { FileStamp($0) } != doubt.stuck
    }

    /// Gives the staging file a name that no other program knows. What still arrives under the old one is kept at the next save or look.
    /// False when it could not: mostly as nothing is there.
    @discardableResult
    private func leave(_ file: inout Exchange) -> Bool {
        let slot = nextName(&file)
        guard (try? BookFiles.move(file.slot, slot)) == 0 else { return false }
        file.slot = slot
        return true
    }

    /// Removes the staging file of an exchange that was taken back, unless another program has put its version there.
    private func discard(_ file: Exchange) {
        var file = file
        // What arrives there from now on is not for this save to remove.
        guard leave(&file) else { return }
        do {
            if let place = try keep(file.slot, as: file.change.path, unless: file.known) { found.add(.kept(path: file.change.path, at: place)) }
            BookFiles.remove(file.slot)
        } catch { doubt(file, file.known) }
    }

    /// Removes the file that is aside, unless it holds what is not known: that is kept. Once more under a name that no other program knows, one of
    /// `names` if it is free, which the next opening looks at, too, if the process ends in between. `said`: the path the user is told.
    /// False when it holds only what is known and stays, as something holds on to it: it is in nobody's way. Throws when what is not known cannot be kept.
    @discardableResult
    private func remove(_ aside: String, as path: String, unless known: [String?], said: String? = nil, names: [String] = []) throws -> Bool {
        let said = said ?? path
        if let place = try keep(aside, as: path, unless: known, said: said) {
            found.add(.kept(path: said, at: place))
            return true
        }
        for name in names + [BookPath.staging()] where at(name) != aside {
            if Self.unnoted[name] == nil { Self.unnoted[name] = Doubt(slot: name, path: path, known: known, names: names) }
            do { guard try exclusiveRename(aside, at(name)) else { continue } } catch { return false }
            do {
                if let place = try keep(at(name), as: path, unless: known, said: said) { found.add(.kept(path: said, at: place)) }
                BookFiles.remove(at(name))
            } catch {
                _ = try? exclusiveRename(at(name), aside)
                throw error
            }
            return true
        }
        // Nothing is there, as the last name is always free.
        return true
    }

    /// The staging file could not get a name that is never swept. The state folder notes that it must get one first.
    private func doubt(_ file: Exchange, _ known: [String?]) {
        let doubt = Doubt(slot: (file.slot as NSString).lastPathComponent, path: file.change.path, known: known)
        do {
            guard let state else { throw BookError.readOnly }
            let lines = known.map { $0 ?? "" } + [file.change.path]
            try BookFiles.writeDurably(Data(lines.joined(separator: "\n").utf8), to: state.path + "/" + Self.doubtPrefix + doubt.slot)
        } catch { Self.unnoted[doubt.slot] = doubt }
    }

    /// `isWhole` is false when a note cannot be read, which is then no reason not to open the book.
    private static func doubts(_ state: StateFolder) throws -> (all: [Doubt], isWhole: Bool) {
        let names = try BookFiles.names(in: state.path)
        var isWhole = true
        var all = try names.filter { $0.hasPrefix(doubtPrefix) }.map { name in
            let slot = String(name.dropFirst(doubtPrefix.count)), note = try state.bytes(name).map { String(decoding: $0, as: UTF8.self) } ?? ""
            let lines = note.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            // The note was cut off, or is damaged: then it only says that there is a doubt.
            guard lines.count == 3, BookPath.isDocument(lines[2]) else { return Doubt(slot: slot) }
            return Doubt(slot: slot, path: lines[2], known: [lines[0], lines[1]])
        }
        for name in names where name.hasPrefix(namesPrefix) {
            let bytes: Data?
            // One that is busy can be read by the next try.
            do { bytes = try state.bytes(name) } catch where !BookFiles.isTransient(error) {
                isWhole = false
                continue
            }
            // One that was cut off is of a save that had not begun.
            guard let bytes, let noted = try? JSONDecoder().decode(Names.self, from: bytes) else { continue }
            for file in noted.files where BookPath.isDocument(file.path) {
                all += file.names.map { Doubt(slot: $0, path: file.path, known: [file.before, file.after], names: file.names) }
            }
        }
        return (all, isWhole)
    }

    /// Of a hidden file that no note tells of while one cannot be read, there is a doubt.
    private func learn(_ doubts: [Doubt], isWhole: Bool) throws {
        for doubt in doubts { Self.unnoted[doubt.slot] = doubt }
        guard !isWhole else { return }
        for slot in try staged() where Self.unnoted[slot] == nil { Self.unnoted[slot] = Doubt(slot: slot) }
    }

    private func staged() throws -> [String] { try BookFiles.names(in: folder).filter(BookPath.isStaging) }

    /// Keeps what is not known under the names that are remembered, and removes the rest if it can. Throws when one cannot be kept, after the others.
    func settleNames() throws {
        var problem: Error?
        for slot in try staged() {
            guard let doubt = Self.unnoted[slot] else { continue }
            do {
                let isGone = try remove(at(slot), as: doubt.path ?? BookPath.project, unless: doubt.known, said: doubt.path ?? BookPath.texts, names: doubt.names)
                Self.unnoted[slot]?.stuck = isGone ? nil : (try? BookFiles.info(at(slot))).map { FileStamp($0) }
            } catch { problem = problem ?? error }
        }
        if let problem { throw problem }
    }

    /// Before staging files are swept. Throws when one still cannot be kept: then none is swept.
    private func settleDoubts(_ state: StateFolder) throws {
        let doubts = try Self.doubts(state)
        try learn(doubts.all, isWhole: doubts.isWhole)
        try settleNames()
        // Unless something is still there, which the next opening has to know of. The notes of `Names` stay until later saves push them out: something may still come.
        guard try !staged().contains(where: { Self.unnoted[$0] != nil }) else { return }
        for name in try BookFiles.names(in: state.path) where name.hasPrefix(Self.doubtPrefix) { BookFiles.remove(state.path + "/" + name) }
    }

    /// Sweeps a folder that has no state yet. It may have been moved or copied: `others`, all state on this Mac, may know of files in it that are
    /// to be kept. What they say of them stays, as the book it is about may be another.
    package func sweep(asking others: () throws -> [StateFolder]) throws {
        let slots = Set(try staged())
        guard !slots.isEmpty else { return }
        for state in try others() {
            var (doubts, isWhole) = try Self.doubts(state)
            // Also those of a save that was cut off between an exchange and the look at what came out.
            var pending: PendingSave?
            do { pending = try PendingSave.find(state: state) } catch where BookFiles.isTransient(error) { throw error } catch {}
            for file in pending?.files ?? [] { if let slot = file.slot { doubts.append(Doubt(slot: slot, path: file.path, known: [file.before, file.after])) } }
            try learn(doubts.filter { slots.contains($0.slot) }, isWhole: isWhole)
        }
        try settleNames()
        try sweep()
    }

    /// Returns where it is kept; nil when nothing is there, or only what is known. Throws when that is not certain and it could not be
    /// kept: then it must stay where it is.
    private func keep(_ slot: String, as path: String, unless known: [String?], said: String? = nil) throws -> URL? {
        if let bytes = try? read(slot, as: path), known.contains(BookFiles.digest(bytes)) { return nil }
        guard try BookFiles.infoIfPresent(slot) != nil else { return nil }
        let name = BookPath.kept(), kept = at(name)
        // First, so that the next opening tells the user if this process does not get to it. Without that it is kept all the same.
        if let state { try? KeptFiles.add(said ?? path, as: name, state) }
        let code = try BookFiles.move(slot, kept)
        if code == ENOENT { return nil }
        guard code == 0 else { throw BookFiles.failure("Keeping", slot, code) }
        return URL(fileURLWithPath: kept)
    }

    private static let unsupported = [ENOTSUP, EOPNOTSUPP, EINVAL, ENOSYS]

    /// Exchanges two files at one instant. 0, or the error. Not with `exchangedata` where there is no `RENAME_SWAP`: HFS+ has it, but
    /// when another program replaces the file at the same time it can hang in the system, and the process then cannot even be killed.
    static func exchange(_ one: String, _ other: String) throws -> Int32 {
        try BookFiles.move(one, other, UInt32(RENAME_SWAP))
    }

    /// False when `target` exists, or `source` does not.
    func exclusiveRename(_ source: String, _ target: String) throws -> Bool {
        if way != .replace {
            let code = try BookFiles.move(source, target, UInt32(RENAME_EXCL))
            if code == 0 { return true }
            if code == EEXIST || code == ENOENT { return false }
            guard Self.unsupported.contains(code) else { throw BookFiles.failure("Replacing", target, code) }
        }
        guard try BookFiles.infoIfPresent(target) == nil, try BookFiles.infoIfPresent(source) != nil else { return false }
        let code = try BookFiles.move(source, target)
        guard code == 0 else { throw BookFiles.failure("Replacing", target, code) }
        return true
    }

    /// The bytes at `file`, which is `path` or what was displaced from it; nil where there is no plain file.
    func read(_ file: String, as path: String) throws -> Data? {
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
            try BookFiles.makeFolder(folder, mode: 0o755)
            guard BookFiles.isDirectory(try BookFiles.info(folder)) else { throw BookFiles.failure("Opening", folder, ENOTDIR) }
        }
    }

    /// A folder left behind could later stand where a file of that name goes.
    private func removeEmptyFolders(of path: String) {
        for parent in BookPath.folders(of: path).reversed() where parent != BookPath.texts { rmdir(at(parent)) }
    }

    // MARK: - After a crash

    /// Finishes the save this store left unfinished, then removes the staging files of dead saves. Only by the writer.
    @discardableResult
    package func recover() throws -> [BookNotice] {
        guard let state else { return [] }
        let doubts = try Self.doubts(state)
        try learn(doubts.all, isWhole: true)
        while let pending = try PendingSave.find(state: state) {
            for file in pending.files {
                try endAside(file.path, unless: [file.before, file.after], names: file.slot.flatMap { Self.unnoted[$0]?.names } ?? [])
                // The save died between an exchange and the look at what came out.
                if let slot = file.slot, let place = try keep(at(slot), as: file.path, unless: [file.before, file.after]) {
                    found.add(.kept(path: file.path, at: place))
                }
            }
            let foreign = try bring(pending)
            // Else each file is whole and the book reads, and what was written since is newer than this save.
            if foreign.isEmpty {
                try flush(pending.files.map(\.path))
                try pending.forget()
            } else { found.add(.saveSetAside(paths: foreign, record: try pending.setAside())) }
        }
        try PendingSave.sweep(state)
        try settleDoubts(state)
        try sweep()
        return found.all
    }

    /// Has the disk take what is at `paths` now, also where nothing is: a save that ended half-way may have put it there without.
    package func flush(_ paths: [String]) throws {
        for path in paths where try BookFiles.infoIfPresent(at(path), following: true) != nil { try BookFiles.syncFile(at(path)) }
        var folders = Set(paths.flatMap(BookPath.folders))
        folders = try folders.filter { try BookFiles.infoIfPresent(at($0), following: true).map(BookFiles.isDirectory) ?? false }
        for parent in folders { try BookFiles.syncDirectory(at(parent)) }
        try BookFiles.syncDirectory(folder)
    }

    /// Puts the files as a record says, unless some hold neither what it found nor what it wrote: then these are
    /// returned, and nothing is changed.
    package func bring(_ pending: PendingSave) throws -> [String] {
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

    /// What has arrived at a remembered name since the look at those is for the next look.
    package func sweep() throws {
        for name in try staged() where Self.unnoted[name] == nil {
            if let info = try? BookFiles.info(at(name)), !BookFiles.isDirectory(info) { BookFiles.remove(at(name)) }
        }
    }
}

/// A file that is kept open, so that it can still be read when it has lost its name.
final class HeldFile: @unchecked Sendable {
    private let file: Int32
    private let path: String

    /// nil for a link, which is not the file itself, and where nothing is. Any other error is one: without the open file, a write
    /// into the displaced one would go unseen.
    init?(_ path: String) throws {
        self.path = path
        do { file = try BookFiles.opened(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) } catch let error as NSError where BookFiles.isMissing(error) || error.code == Int(ELOOP) {
            return nil
        }
    }
    deinit { Darwin.close(file) }

    /// Whether the name still leads to it.
    func isAt(_ path: String) throws -> Bool {
        let info = try BookFiles.info(of: file, path)
        guard let now = try BookFiles.infoIfPresent(path) else { return false }
        return now.st_ino == info.st_ino
    }

    func read(maximum: Int) throws -> Data { try BookFiles.read(file, path, maximum: maximum) }
}
