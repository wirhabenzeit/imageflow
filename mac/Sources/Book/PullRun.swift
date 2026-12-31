import Foundation
import ImageFlowBookCore

/// Finds out, without changing the book, what taking in a version would do to it, and has everything ready that it takes.
///
/// It writes only staging files into the book folder, which the next opening sweeps, and the version's manifests into `sync/staged/`.
package struct PullPreparation: Sendable {
    let plan: PullPlan, marker: Data
    /// The contents of the documents of the plan; nil for one that goes.
    let documents: [String: Data?]
    /// The files as they were compared with the merge's local input.
    let content: BookContent
    /// Copies of the staged resources in the book folder, by path.
    let slots: [String: String]

    enum Outcome: Sendable {
        case ready(PullPreparation)
        /// The book has this state revision, and not the one the version was made from.
        case otherInput(String)
        /// Another program is writing into the book: the folder is not what the session last read.
        case changedMeanwhile
    }

    /// `known`: the documents as the session last read or wrote them. Throws a `SyncRefusal` or another error.
    static func make(_ version: StagedVersion, folder: String, state: StateFolder, known: [String: Data], bookID: String, probe: (SaveStep) throws -> Void) throws -> Outcome {
        guard try BookDisk.read(URL(fileURLWithPath: folder, isDirectory: true)).documents == known,
              let project = known[BookPath.project], let photos = known[BookPath.photos] else { return .changedMeanwhile }
        let book = version.book, record = version.record

        // The local input. A file that could not be read throws here: without it the book would look as if it had been removed.
        let content = try BookContent.read(folder, owned: book.ownedFiles(project))
        let revision = try book.stateRevision(project: project, photos: photos, files: content.files, template: content.template)
        guard revision == version.basedOn else { return .otherInput(revision) }

        guard record.isWellFormed, version.previousCommit.map({ UUID(uuidString: $0) != nil }) != false else { throw SyncRefusal.invalid("Its record has no valid form.") }
        var badPaths = book.content.filter { !PullPlan.isContent($0.key) || !PullPlan.isDigest($0.value) }.map(\.key)
        badPaths += version.staleOriginals.filter { !PullPlan.isOriginal($0.key) || !PullPlan.isDigest($0.value) }.map(\.key)
        guard badPaths.isEmpty else { throw SyncRefusal.cannotHold(badPaths.sorted()) }

        // The version as this Mac would hold it is the version it says it is. From here on that is a matter of bytes: when every file has the digest the
        // plan gives it, the book has this state revision.
        let manifests = try book.manifests(project: project, photos: photos)
        guard BookFormat.id(of: manifests.project) == bookID else { throw SyncRefusal.otherBook }
        let owned = try book.ownedFiles(manifests.project)
        let files = Dictionary(owned.map { ($0, book.content[$0].map(FileReading.digest) ?? .missing) }) { one, _ in one }
        let template = book.content.filter { $0.key.hasPrefix("template/") }.mapValues(FileReading.digest)
        guard try book.stateRevision(project: manifests.project, photos: manifests.photos, files: files, template: template) == version.stateRevision ?? record.bookStateRevision else {
            throw SyncRefusal.invalid("Its state revision is another one.")
        }

        let differences = try Differences(version, content, folder: folder, known: known, manifests: manifests, owned: owned)
        try checkPlaces(differences.resources + differences.documents, folder: folder, version: book.content.keys)

        // Every byte that is to be written, checked and on the disk.
        let staged = state.path + "/" + PullPlan.stagedName
        for (digest, bytes) in differences.manifests where try stagedBytes(digest, for: BookPath.project, in: staged) == nil {
            try BookFiles.makeFolder(state.path + "/sync", mode: 0o700)
            try BookFiles.makeFolder(staged, mode: 0o700)
            BookFiles.remove(staged + "/" + digest)
            try BookFiles.writeDurably(bytes, to: staged + "/" + digest)
        }
        var missing: [String] = [], documents: [String: Data?] = [:], slots: [String: String] = [:]
        do {
            for file in differences.documents {
                guard let digest = file.after else { documents[file.path] = .some(nil); continue }
                guard let bytes = try stagedBytes(digest, for: file.path, in: staged) else { missing.append(file.path); continue }
                try BookFiles.syncFile(staged + "/" + digest)
                documents[file.path] = bytes
            }
            for file in differences.resources {
                guard let digest = file.after else { continue }
                guard let slot = try PullRun.copy(digest, for: file.path, from: staged, to: folder) else { missing.append(file.path); continue }
                slots[file.path] = slot
                try BookFiles.syncFile(staged + "/" + digest)
            }
            guard missing.isEmpty else { throw SyncRefusal.notStaged(missing.sorted()) }
            if try BookFiles.infoIfPresent(staged) != nil { for folder in [staged, state.path + "/sync", state.path] { try BookFiles.syncDirectory(folder) } }
            try checkRoom(documents.values.reduce(0) { $0 + ($1?.count ?? 0) }, folder, state)

            let templateChanged = differences.resources.contains { $0.path.hasPrefix("template/") }
            let marker = try PullPlan.marker(of: version, templateChanged: templateChanged)
            let plan = PullPlan(marker: BookFiles.digest(marker), resources: differences.resources, documents: differences.documents, facts: version.pictureFacts, synced: record)
            try probe(.pullPrepared)
            return .ready(PullPreparation(plan: plan, marker: marker, documents: documents, content: content, slots: slots))
        } catch {
            for slot in slots.values { BookFiles.remove(slot) }
            throw error
        }
    }

    func discard() { for slot in slots.values { BookFiles.remove(slot) } }

    enum Result: Sendable {
        /// Nothing was changed.
        case changedMeanwhile, refused(Error)
        /// The marker is there, or may be.
        case unfinished(Error)
        case finished(resources: [String: FileStamp], folderModified: Date?)
    }

    /// Marks the pull and carries it out. First the plan, then the sign in the book folder, then the marker: each of them says nothing without the
    /// one before, and the sign that a crash leaves is taken for what it is by the plan. The caller holds the folder and holds back edits, and nothing is unsaved.
    func carryOut(folder: String, state: StateFolder, way: BookSaver.Way?, probe: @escaping @Sendable (SaveStep) throws -> Void, found: BookSaver.Found) -> Result {
        do {
            // An unfinished save would be finished over the version.
            guard try PendingSave.find(state: state) == nil, try content.isAsRead(in: folder) else { return .changedMeanwhile }
            // One of an earlier attempt goes while there is still the plan by which it is known.
            try PullSign.remove(from: folder)
            try plan.write(to: state)
        } catch { return .refused(error) }
        do {
            try PullSign(plan, in: folder).write(to: folder)
            try probe(.pullSigned)
        } catch {
            try? PullSign.remove(from: folder)
            return .refused(error)
        }
        do { try PullPlan.mark(marker, in: state) } catch {
            // It may be there all the same. Where that cannot be told, it counts as there: `finish` writes it if it is not.
            do {
                if try PullPlan.marker(in: state) != plan.marker {
                    try? PullSign.remove(from: folder)
                    return .refused(error)
                }
            } catch {}
            return .unfinished(error)
        }
        var run = PullRun(folder: folder, state: state, plan: plan, marker: marker, way: way, probe: probe, found: found, slots: slots)
        do {
            try probe(.pullMarked)
            return .finished(resources: try run.finish(), folderModified: try? BookFiles.modified(folder))
        } catch {
            for slot in run.slots.values { BookFiles.remove(slot) }
            return .unfinished(error)
        }
    }

    /// A document's bytes; nil when they are not there, or not these.
    static func stagedBytes(_ digest: String, for path: String, in staged: String) throws -> Data? {
        let bytes: Data
        do { bytes = try BookFiles.read(staged + "/" + digest, maximum: BookPath.maximumSize(path)) } catch where BookFiles.isMissing(error) { return nil }
        return BookFiles.digest(bytes) == digest ? bytes : nil
    }

    /// The resources are copied already. The documents are written after the marker, and a disk that is full by then would leave the pull half done.
    private static func checkRoom(_ size: Int, _ folder: String, _ state: StateFolder) throws {
        guard try hasRoom(documents: size, resources: 0, folder, state) else { throw SyncRefusal.book(.diskFull) }
    }
    /// `resources`: of those that are still to be copied into the book folder.
    package static func hasRoom(documents: Int, resources: Int, _ folder: String, _ state: StateFolder) throws -> Bool {
        // The journal has the documents in Base64, beside the staging files of a save.
        let needed = UInt64(documents * 3 + (1 << 20))
        return try room(folder) > needed + UInt64(resources) && room(state.path) > needed
    }
    /// Tests say here how much a volume has.
    @TaskLocal static var givenRoom: (@Sendable (String) -> UInt64?)?
    private static func room(_ path: String) throws -> UInt64 {
        if let given = givenRoom?(path) { return given }
        var info = statfs()
        guard statfs(path, &info) == 0 else { throw BookFiles.failure("Reading", path) }
        return UInt64(info.f_bavail) * UInt64(info.f_bsize)
    }

    // MARK: -

    /// The files that are others in the version than on this Mac.
    private struct Differences {
        var resources: [PullPlan.File] = [], documents: [PullPlan.File] = []
        /// By digest.
        var manifests: [String: Data] = [:]

        /// `owned`: the texts and files the version refers to.
        init(_ version: StagedVersion, _ here: BookContent, folder: String, known: [String: Data], manifests new: (project: Data, photos: Data), owned: [String]) throws {
            let wanted = version.book.content, local = here.digests
            func file(_ path: String, _ before: String?, _ after: String?) -> PullPlan.File { .init(path: path, before: before, after: after, aside: BookPath.kept()) }
            func add(_ file: PullPlan.File) { if BookPath.isDocument(file.path) { documents.append(file) } else { resources.append(file) } }

            for (path, digest) in wanted.sorted(by: { $0.key < $1.key }) where local[path] != digest || !Self.isSpelled(path, in: local) {
                // A file that the book does not refer to may lie there already. It is only known what it is if the book refers to it.
                add(file(path, local[path], digest))
            }
            // What goes: files that the book on this Mac consists of, and the version neither has nor refers to. One that it refers to without having it was
            // missing on the Mac that sent the version: that says nothing of the file here, which stays.
            // Also under a name that differs in case, where the volume takes both for one.
            let ignoresCase = pathconf(folder, _PC_CASE_SENSITIVE) != 1
            func name(_ path: String) -> String { ignoresCase ? BookPath.folded(path) : path }
            let kept = Set(owned.filter { wanted[$0] == nil }.map(name))
            for (path, digest) in local.sorted(by: { $0.key < $1.key }) {
                let isTemplate = path.hasPrefix("template/")
                let isRenamed = isTemplate && wanted[path] != nil && !Self.isSpelled(path, in: wanted)
                if isRenamed || (wanted[path] == nil && (isTemplate || !kept.contains(name(path)))) { add(file(path, digest, nil)) }
            }
            for (path, digest) in version.staleOriginals.sorted(by: { $0.key < $1.key }) { resources.append(file(path, digest, nil)) }

            let pairs = [(BookPath.photos, known[BookPath.photos]!, new.photos), (BookPath.project, known[BookPath.project]!, new.project)]
            if pairs.contains(where: { $0.1 != $0.2 }) {
                for (path, old, bytes) in pairs {
                    let digest = BookFiles.digest(bytes)
                    manifests[digest] = bytes
                    documents.append(file(path, BookFiles.digest(old), digest))
                }
            }
        }

        /// Swift takes two spellings of an accent for one string; a file name in the template and the state revision do not.
        private static func isSpelled(_ path: String, in files: [String: String]) -> Bool {
            guard path.hasPrefix("template/"), !path.utf8.allSatisfy({ $0 < 0x80 }), let key = files.index(forKey: path).map({ files[$0].key }) else { return true }
            return key.utf8.elementsEqual(path.utf8)
        }
    }

    /// Refuses what could not be put in place, as long as nothing has been changed.
    /// `movesLinks`: a link where the version has no file is moved away and kept, and does not stop it.
    package static func checkPlaces(_ files: [PullPlan.File], folder: String, version: some Collection<String>, movesLinks: Bool = false) throws {
        var bad: Set<String> = []
        // Two names that this volume takes for one, and a file where another needs a folder.
        let ignoresCase = pathconf(folder, _PC_CASE_SENSITIVE) != 1
        func name(_ path: String) -> String { ignoresCase ? BookPath.folded(path) : path }
        var names: [String: String] = [:]
        for path in version {
            for one in BookPath.folders(of: path) + [path] {
                // A folder is told from a file of the same name by the stroke.
                let spelled = one == path ? one : one + "/"
                if let other = names[name(one)], other != spelled { bad.insert(path) }
                names[name(one)] = spelled
            }
        }
        let going = Set(files.filter { $0.after == nil }.map(\.path))
        for file in files {
            let parents = BookPath.folders(of: file.path)
            for parent in parents {
                guard let info = try BookFiles.infoIfPresent(folder + "/" + parent) else { break }
                // A file there may be one that goes.
                if !BookFiles.isDirectory(info) && !(file.after != nil && going.contains(parent)) { bad.insert(file.path) }
                // The folder of a text is not renamed: the save would look for its files under the old name.
                if file.after != nil, BookPath.isDocument(file.path), try !PullRun.isListed(parent, in: folder) { bad.insert(file.path) }
            }
            guard let info = try BookFiles.infoIfPresent(folder + "/" + file.path), !BookFiles.isRegular(info) else { continue }
            if movesLinks && file.after == nil && info.st_mode & S_IFMT == S_IFLNK { continue }
            // A manifest may be a link inside the book.
            if BookPath.manifests.contains(file.path) { continue }
            let isEmptied = try BookFiles.isDirectory(info) && file.after != nil && entries(in: file.path, folder).allSatisfy(going.contains)
            if !isEmptied { bad.insert(file.path) }
        }
        if !bad.isEmpty { throw SyncRefusal.cannotHold(bad.sorted()) }
        // What is locked now would stop the pull half-way, and then until the user finds the file. The manifests are looked at with the book folder.
        for file in files where !BookPath.manifests.contains(file.path) { try BookFiles.checkReplaceable(file.path, in: folder) }
    }

    private static func entries(in path: String, _ folder: String) throws -> [String] {
        try BookFiles.entries(of: folder + "/" + path).flatMap { name -> [String] in
            let inner = path + "/" + name
            return BookFiles.isDirectory(try BookFiles.info(folder + "/" + inner)) ? try entries(in: inner, folder) : [inner]
        }
    }
}

/// Carries out a plan whose marker is in place: at once, in a later try of the same session, or when the book is opened after a crash. It is always the same
/// work: every step looks at what is there and does what is still missing, so it may be cut off anywhere and begun again.
///
/// **It ends with the version, and nothing is lost.** What lies where the version has something is one of three: the version's file, which stays; the file
/// the pull began with, which goes; or something else, which another program wrote since. That is kept under a name that is never swept, and reported
/// (`BookNotice.kept`). A file is never replaced after a look at it, since it could change in between: it is moved to such a name first, and looked at there.
///
/// Only by the writer of the book, in its turn for the folder.
package struct PullRun {
    let folder: String
    /// Where the store writes what it needs for this: the plan, the journal of its save, what it kept.
    let state: StateFolder
    /// Where the marker and the staged files are. The same folder, but for a pull of the app before this one (`FormerApp`).
    let record: StateFolder
    let plan: PullPlan
    /// The marker itself, when the session that made it goes on. An opening found it on the disk.
    var marker: Data?
    var way: BookSaver.Way?
    var probe: @Sendable (SaveStep) throws -> Void = { _ in }
    var found = BookSaver.Found()
    /// Copies in the book folder that are ready to be renamed, by path. One that is lacking is made.
    package var slots: [String: String] = [:]
    private var saver: BookSaver { BookSaver(folder: folder, state: state, way: way, probe: probe, found: found) }

    package init(folder: String, state: StateFolder, record: StateFolder? = nil, plan: PullPlan, marker: Data? = nil, way: BookSaver.Way? = nil, probe: @escaping @Sendable (SaveStep) throws -> Void = { _ in },
         found: BookSaver.Found = .init(), slots: [String: String] = [:]) {
        (self.marker, self.record) = (marker, record ?? state)
        (self.folder, self.state, self.plan, self.way, self.probe, self.found, self.slots) = (folder, state, plan, way, probe, found, slots)
    }

    private func at(_ path: String) -> String { folder + "/" + path }
    private var staged: String { record.path + "/" + PullPlan.stagedName }

    /// Throws with the marker in place, or with the pull concluded and only not known to be on the disk: either way it can be run again. Returns the resources as they are after it.
    /// `settled` runs when every file is in place and flushed, right before the marker goes: the last moment at which a crash leads back here.
    package mutating func finish(settled: () throws -> Void = {}) throws -> [String: FileStamp] {
        try assertMarked()
        // The documents' own journal goes first, as at every opening.
        if try PendingSave.find(state: state) != nil { try saver.recover() }
        // Before anything is moved, and before `settle` deletes a file that a run which was cut off has moved.
        try checkStaged()
        for file in plan.resources + plan.documents { try naming(file) { try settle(file) } }
        var round = 1
        while true {
            // First what stands where a new file or folder goes: `Foo.css` before `foo.css`.
            for file in plan.resources where file.after == nil && isInTheWay(file) && (round == 1 || !isRespelled(file)) { try naming(file) { try remove(file) } }
            for file in plan.resources where file.after != nil { try naming(file) { try place(file) } }
            do { try saveDocuments() } catch where BookFiles.isForbidden(error) {
                for file in plan.documents { try BookFiles.checkReplaceable(file.path, in: folder) }
                throw error
            }
            for file in plan.resources where file.after == nil && !isInTheWay(file) { try naming(file) { try remove(file) } }
            // As late as can be: a program that has a displaced file open may still have written to it.
            for file in plan.resources + plan.documents { try naming(file) { try settle(file) } }
            if try isInPlace() { break }
            // Another program wrote into it just now.
            guard round < 5 else { throw BookError.changedOutside((plan.resources + plan.documents).map(\.path)) }
            round += 1
        }
        try saver.flush((plan.resources + plan.documents).map(\.path))
        // They are derived, and in no revision: a file that cannot be written must not keep the book from being whole.
        if !plan.facts.isEmpty { _ = try? PictureFactsFile.write(plan.facts, in: folder) }
        let resources = try BookDisk.read(URL(fileURLWithPath: folder, isDirectory: true)).resources
        try probe(.pullSettled)
        try settled()
        try plan.conclude(in: record)
        try? probe(.pullRecorded)
        for slot in slots.values { BookFiles.remove(slot) }
        slots = [:]
        // The sign in the book folder first: by the plan it is known for one that was left over, and by the note also when it comes back later. If one of these
        // fails the plan stays, and the session tries again (`PullSign.clear`).
        do {
            try PullPlan.noteEnded(plan.marker, in: state)
            try PullSign.remove(from: folder)
        } catch { return resources }
        // Nothing refers to these any more. What a crash leaves of them counts for nothing.
        BookFiles.remove(state.path + "/" + PullPlan.name)
        try? FileManager.default.removeItem(atPath: staged)
        return resources
    }

    /// The files have names of their own while they are moved. Whoever has to unlock one needs that of the book.
    private func naming<T>(_ file: PullPlan.File, _ body: () throws -> T) throws -> T {
        do { return try body() } catch where BookFiles.isForbidden(error) { throw BookError.notWritable(file.path) }
    }

    /// No file is touched before the disk has the marker. It can be missing when neither writing it nor looking for it came through. Of a pull that was
    /// concluded, and only not known to be, it is written once more: every file is in place then, and it is concluded again.
    private func assertMarked() throws {
        let found = try PullPlan.marker(in: record)
        if found == nil, let marker { return try PullPlan.mark(marker, in: record) }
        guard found == plan.marker else { throw BookError.unfinishedSync }
        // It may be there without the disk having it, if the flush after it failed.
        try BookFiles.syncDirectory(record.path + "/sync")
    }

    /// Whether every file that is still to come can be had. Otherwise nothing is moved: the old one may be the only one.
    private func checkStaged() throws {
        for file in plan.resources + plan.documents {
            guard let wanted = file.after else { continue }
            if let slot = slots[file.path], try BookFiles.infoIfPresent(slot) != nil { continue }
            let isDocument = BookPath.isDocument(file.path)
            let now = try isDocument ? saver.read(at(file.path), as: file.path).map(BookFiles.digest) : digest(file.path)
            // Under just this name: what a volume finds under another case is the file that is about to be moved away.
            if try now == wanted && (isDocument || Self.isListed(file.path, in: folder, exactly: true)) { continue }
            let source = staged + "/" + wanted
            guard let info = try BookFiles.infoIfPresent(source), BookFiles.isRegular(info), try BookContent.digest(of: source) == wanted else { throw BookError.unfinishedSync }
        }
    }

    // MARK: - Resources

    private mutating func place(_ file: PullPlan.File) throws {
        for _ in 0..<5 {
            try makeParents(of: file.path)
            if try Self.isListed(file.path, in: folder), try digest(file.path) == file.after { return }
            // The new one is in hand before the old one is moved.
            let slot = try self.slot(for: file)
            slots[file.path] = slot
            try displace(file)
            if try saver.exclusiveRename(slot, at(file.path)) {
                slots[file.path] = nil
                try probe(.pullPlaced(file.path))
                return
            }
        }
        throw BookError.changedOutside([file.path])
    }

    private mutating func remove(_ file: PullPlan.File) throws {
        guard try Self.isListed(file.path, in: folder, exactly: true) else { return }
        // In the template every file counts. A photo or file elsewhere that is not the one meant is no part of the version, and in nobody's way.
        if try !file.path.hasPrefix("template/") && !isInTheWay(file) && digest(file.path) != file.before { return }
        try displace(file)
        for parent in BookPath.folders(of: file.path).reversed() where parent.contains("/") { rmdir(at(parent)) }
        try probe(.pullRemoved(file.path))
    }

    /// Moves whatever is at the path to the name the plan has for it. It is looked at there.
    private func displace(_ file: PullPlan.File) throws {
        guard try BookFiles.infoIfPresent(at(file.path)) != nil else { return }
        // Of an earlier round.
        try settle(file)
        _ = try saver.exclusiveRename(at(file.path), at(file.aside))
    }

    /// Looks at what was displaced: the file the pull began with, or the version's own, is no longer needed. Anything else is kept.
    private func settle(_ file: PullPlan.File) throws {
        let aside = at(file.aside)
        guard let info = try BookFiles.infoIfPresent(aside) else { return }
        if BookFiles.isRegular(info) {
            let digest = try BookContent.digest(of: aside)
            if digest == file.before || digest == file.after {
                guard BookFiles.remove(aside) else { throw BookFiles.failure("Removing", aside) }
                return
            }
        } else if BookFiles.isDirectory(info), rmdir(aside) == 0 { return }
        try keep(aside, of: file.path)
    }

    /// For a pull that is given up: what a run had moved away goes back where nothing is, and else is kept, but for what the version has too.
    package func putBack() throws {
        for file in plan.resources + plan.documents {
            let aside = at(file.aside)
            guard let info = try BookFiles.infoIfPresent(aside), try !saver.exclusiveRename(aside, at(file.path)) else { continue }
            if try BookFiles.isRegular(info) && BookContent.digest(of: aside) == file.after { BookFiles.remove(aside) } else { try keep(aside, of: file.path) }
        }
        try BookFiles.syncDirectory(folder)
    }

    private func keep(_ place: String, of path: String) throws {
        let name = BookPath.kept(), kept = at(name)
        try KeptFiles.add(path, as: name, state)
        let code = try BookFiles.move(place, kept)
        if code == ENOENT { return }
        guard code == 0 else { throw BookFiles.failure("Keeping", place, code) }
        found.add(.kept(path: path, at: URL(fileURLWithPath: kept)))
    }

    /// The folders a file goes into, with the case the version has. What is there instead of one is displaced and kept.
    private func makeParents(of path: String) throws {
        for parent in BookPath.folders(of: path) {
            if let info = try BookFiles.infoIfPresent(at(parent)) {
                if !BookFiles.isDirectory(info) { try keep(at(parent), of: parent) } else if try !Self.isListed(parent, in: folder) {
                    // The same folder in another case.
                    let code = try BookFiles.move(at(try Self.actualName(of: parent, in: folder)), at(parent))
                    guard code == 0 else { throw BookFiles.failure("Renaming", at(parent), code) }
                }
            }
            try BookFiles.makeFolder(at(parent), mode: 0o755)
        }
    }

    private func slot(for file: PullPlan.File) throws -> String {
        if let slot = slots[file.path], try BookFiles.infoIfPresent(slot) != nil { return slot }
        // Only the engine can bring it again.
        guard let digest = file.after, let slot = try Self.copy(digest, for: file.path, from: staged, to: folder) else { throw BookError.unfinishedSync }
        return slot
    }

    /// A staged file beside the book, whole and flushed, with the permissions of the file it replaces. nil when it is not staged, or has other contents.
    static func copy(_ digest: String, for path: String, from staged: String, to folder: String) throws -> String? {
        let source = staged + "/" + digest, slot = folder + "/" + BookPath.staging()
        guard let info = try BookFiles.infoIfPresent(source), BookFiles.isRegular(info), info.st_size <= BookContent.maximumSize(path) else { return nil }
        do {
            guard copyfile(source, slot, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_EXCL)) == 0 else { throw BookFiles.failure("Copying", path) }
            let old = try BookFiles.infoIfPresent(folder + "/" + path)
            guard chmod(slot, old.flatMap { BookFiles.isRegular($0) ? $0.st_mode & 0o777 : nil } ?? 0o644) == 0 else { throw BookFiles.failure("Copying", path) }
            try BookFiles.syncFile(slot)
            if try BookContent.digest(of: slot) == digest { return slot }
        } catch {
            BookFiles.remove(slot)
            throw error
        }
        BookFiles.remove(slot)
        return nil
    }

    // MARK: - Documents

    /// By the save journal, all at one stroke. It refuses to replace a file that does not hold what it was made from; then this looks again.
    private func saveDocuments() throws {
        for _ in 0..<5 {
            let now = try Dictionary(uniqueKeysWithValues: plan.documents.map { ($0.path, try saver.read(at($0.path), as: $0.path)) })
            var changes: [FileChange] = []
            for file in plan.documents {
                let bytes = now[file.path] ?? nil, digest = bytes.map(BookFiles.digest)
                if digest == file.after { continue }
                if let bytes, digest != file.before {
                    // A text that the version does not have, and that somebody has written since, is no part of it and in nobody's way.
                    if file.after == nil && !isInTheWay(file) { continue }
                    try keepCopy(of: bytes, from: file.path)
                }
                var after: Data?
                if let wanted = file.after {
                    after = try PullPreparation.stagedBytes(wanted, for: file.path, in: staged)
                    guard after != nil else { throw BookError.unfinishedSync }
                }
                changes.append(FileChange(path: file.path, before: bytes, after: after))
            }
            guard !changes.isEmpty else { return try probe(.pullSaved) }
            let going = Set(changes.filter { $0.after == nil }.map { BookPath.folded($0.path) })
            for change in changes where change.after != nil {
                try makeParents(of: change.path)
                // Something the journal does not take for the text: a folder, a link, or on some volumes a name in another case.
                guard change.before == nil, !going.contains(BookPath.folded(change.path)), try BookFiles.infoIfPresent(at(change.path)) != nil else { continue }
                try keep(at(change.path), of: change.path)
            }
            do { try saver.save(changes) } catch BookError.changedOutside { continue }
        }
        throw BookError.changedOutside(plan.documents.map(\.path))
    }

    /// Under a name made from what it is, so that a save that fails again and again leaves one copy.
    private func keepCopy(of bytes: Data, from path: String) throws {
        var name = BookPath.kept(as: BookFiles.digest(Data(path.utf8) + bytes))
        if let info = try BookFiles.infoIfPresent(at(name)) {
            if try BookFiles.isRegular(info) && BookContent.digest(of: at(name)) == BookFiles.digest(bytes) { return }
            name = BookPath.kept()
        }
        let kept = at(name)
        try KeptFiles.add(path, as: name, state)
        try BookFiles.writeDurably(bytes, to: kept, mode: 0o644)
        found.add(.kept(path: path, at: URL(fileURLWithPath: kept)))
    }

    // MARK: - Looking

    /// Whether every file of the plan is as the version has it. With the check before the marker (`PullPreparation.make`) this is the proof that the book's
    /// state revision is the version's, unless another program has changed a file the pull has nothing to do with.
    private func isInPlace() throws -> Bool {
        for file in plan.resources + plan.documents {
            if file.after != nil {
                let digest = BookPath.manifests.contains(file.path) ? try saver.read(at(file.path), as: file.path).map(BookFiles.digest) : try digest(file.path)
                guard try digest == file.after && Self.isListed(file.path, in: folder) else { return false }
            } else if !isRespelled(file), try Self.isListed(file.path, in: folder) {
                guard try !file.path.hasPrefix("template/") && !isInTheWay(file) && digest(file.path) != file.before else { return false }
            }
        }
        return true
    }

    /// nil when no plain file is there.
    private func digest(_ path: String) throws -> String? {
        guard let info = try BookFiles.infoIfPresent(at(path)), BookFiles.isRegular(info) else { return nil }
        return try BookContent.digest(of: at(path))
    }

    /// Whether a new file takes this one's name in another case, goes into a folder of its name, or is a folder's name that it is in.
    private func isInTheWay(_ file: PullPlan.File) -> Bool {
        let mine = BookPath.folded(file.path)
        return (plan.resources + plan.documents).contains { other in
            guard other.after != nil else { return false }
            let theirs = BookPath.folded(other.path)
            return theirs == mine || theirs.hasPrefix(mine + "/") || mine.hasPrefix(theirs + "/")
        }
    }
    /// Whether a new file has the same name but for how its accents are written. After the first round that is the new file.
    private func isRespelled(_ file: PullPlan.File) -> Bool { plan.resources.contains { $0.after != nil && $0.path == file.path } }

    /// Whether the path is there in just this case. Many volumes find a file under another one, too.
    package static func isListed(_ path: String, in folder: String, exactly: Bool = false) throws -> Bool {
        var parent = folder
        for name in path.split(separator: "/").map(String.init) {
            guard let info = try BookFiles.infoIfPresent(parent), BookFiles.isDirectory(info) else { return false }
            guard try BookFiles.entries(of: parent).contains(where: { exactly ? $0.utf8.elementsEqual(name.utf8) : $0 == name }) else { return false }
            parent += "/" + name
        }
        return true
    }
    private static func actualName(of path: String, in folder: String) throws -> String {
        let parent = (path as NSString).deletingLastPathComponent, name = BookPath.folded((path as NSString).lastPathComponent)
        let actual = try BookFiles.entries(of: folder + "/" + parent).first { BookPath.folded($0) == name }
        guard let actual else { throw BookFiles.failure("Finding", path, ENOENT) }
        return parent.isEmpty ? actual : parent + "/" + actual
    }

    // MARK: - When the book is opened

    /// Finishes the pull that a crash cut off in this folder, and refuses a folder that is still half of one version and half of another. Before the book is
    /// claimed (`BookClaim.settle`), which refuses a book with a marker: one that is still there then belongs to a book whose place is not certain.
    ///
    /// `holding`: the lock of the folder that the bridge takes too. Nothing here is done without it, since the bridge finishes such things itself.
    ///
    /// `here`: the user says that the book was moved to this folder, where that cannot be told (`Other.doubtful`).
    ///
    /// `reader` reads what the app before this one staged: with it a pull of that app's is ended here, too (`FormerApp.resumePull`).
    ///
    /// `notices` has what earlier runs kept, too: `KeptFiles.forget` once the user has them.
    static func resume(_ folder: String, _ locations: BookLocations, holding held: FolderLock, here: Bool = false, reader: (any StagedStateReader)? = nil,
                       probe: @escaping @Sendable (SaveStep) throws -> Void = { _ in }) throws -> (notices: [BookNotice], finished: Set<String>) {
        try held.check(folder)
        let sign = try PullSign.read(folder), own = try BookClaim.existing(folder, locations)
        var result: (notices: [BookNotice], finished: Set<String>) = ([], []), elsewhere = Other.none
        if let (state, home) = own, try PullPlan.marker(in: state) != nil {
            // Another id came while the book was closed: whose the folder is, is for the claim to find out, unless the folder says that this pull is its own.
            let id = BookFormat.id(of: try BookDisk.manifest(BookPath.project, in: folder))
            if try id == nil || id == state.name || home.aliases.contains(id!) || sign != nil && sign?.marker == PullPlan.marker(in: state) {
                result = try finish(folder, state, held, probe)
            }
        } else if let sign, try own.map({ try sign.isLeftOver(in: $0.0, folder) }) != true {
            elsewhere = try other(than: own?.0, by: sign, in: folder, locations, here: here)
            switch elsewhere {
            case .begun(let state, let home): result = try finish(folder, state, held, probe, moved: home)
            // From here on it is as if it had always been in this folder.
            case .begunBefore(let key, let home) where reader != nil: try locations.former?.followPull(folder, from: key, home, locations, holding: held)
            default: break
            }
        }
        // Later than one of the store's own: the store opens no book whose pull in the app before this one is unfinished. And before the sign is judged, which may be of this one.
        if let former = try locations.former?.resumePull(folder, locations, holding: held, reader: reader, probe: probe) {
            result = (result.notices + former.notices, result.finished.union(former.finished))
        }
        // Looked for again: the state may have become this folder's just now.
        let state = try BookClaim.existing(folder, locations)?.0
        var standing = try PullSign.standing(of: folder, state: state)
        if case .over = elsewhere, standing == .mixed { standing = .whole }
        switch standing {
        case .unsigned: break
        case .mixed:
            if case .doubtful(let place) = elsewhere { throw BookError.unfinishedSyncElsewhere(place) }
            throw BookError.unfinishedSync
        case .leftOver:
            try BookFiles.checkWritable(folder)
            let lock = try state.map(FileLock.writer)
            defer { withExtendedLifetime(lock) {} }
            // This state knows it for what it is, however the book changes. The session tries again.
            if let state { _ = try? PullSign.clear(folder, state) }
        // The user will edit the book, and then it is neither version.
        case .whole:
            try BookFiles.checkWritable(folder)
            // Not while another session may be at it.
            let lock = try state.map(FileLock.writer)
            defer { withExtendedLifetime(lock) {} }
            try PullSign.remove(from: folder)
        }
        if let state { result.notices += try KeptFiles.notices(state, in: folder).filter { !result.notices.contains($0) } }
        return result
    }

    /// What this Mac knows, in the state of another folder, of the pull that a sign names.
    enum Other {
        case none
        /// It is unfinished, and was begun in this very folder, which was moved to another disk: nothing is at the old place.
        case begun(StateFolder, BookHome)
        /// The same of a pull of the app before this one, which this store was finishing: the key of the old folder, and what is known of that.
        case begunBefore(String, BookHome)
        /// It has ended, or never began, and the old place is gone: the sign was left over, and the book moved with it.
        case over
        /// The state is there, but whether the old folder is gone cannot be told: its disk is not connected, or cannot say. If it is not, this one is a copy.
        case doubtful(URL)
    }

    /// If the old folder is there, this one is a copy, the state is not its own, and this is `none`. `here`: the user has said that a doubtful one was moved.
    static func other(than own: StateFolder?, by sign: PullSign, in folder: String, _ locations: BookLocations, here: Bool = false) throws -> Other {
        var found = Other.none
        for (key, home) in try locations.former?.pullsBegun(by: sign, locations) ?? [] {
            switch try home.folder.place(lastSeen: home.path) {
            case .at: continue
            case .unknown where !here: found = .doubtful(URL(fileURLWithPath: home.path, isDirectory: true))
            case .gone, .unknown: return .begunBefore(key, home)
            }
        }
        for name in try BookFiles.names(in: locations.books.path) where UUID(uuidString: name) != nil {
            guard let state = try StateFolder(existing: BookClaim.url(name, locations)), state != own, let home = try BookHome.read(state) else { continue }
            let isBegun = try !sign.marker.isEmpty && PullPlan.marker(in: state) == sign.marker
            guard try isBegun || sign.isLeftOver(in: state, folder) else { continue }
            switch try home.folder.place(lastSeen: home.path) {
            case .at: continue
            case .unknown where !here: found = .doubtful(URL(fileURLWithPath: home.path, isDirectory: true))
            case .gone, .unknown: return isBegun ? .begun(state, home) : .over
            }
        }
        return found
    }

    /// `moved`: the state's home, if that is another folder than this one, which is it from now on.
    private static func finish(_ folder: String, _ state: StateFolder, _ held: FolderLock, _ probe: @escaping @Sendable (SaveStep) throws -> Void,
                               moved: BookHome? = nil) throws -> (notices: [BookNotice], finished: Set<String>) {
        try BookFiles.checkWritable(folder)
        try held.check(folder)
        let lock = try FileLock.writer(state)
        defer { withExtendedLifetime(lock) {} }
        // Now that nobody else can be at it.
        guard let plan = try PullPlan.marked(in: state) else { return ([], []) }
        // Also when no save was cut off: the staging files of the pull are swept.
        let found = BookSaver.Found(), saved = Set(try PendingSave.find(state: state)?.files.map(\.path) ?? [])
        do {
            try BookSaver(folder: folder, state: state, probe: probe, found: found).recover()
            var run = PullRun(folder: folder, state: state, plan: plan, probe: probe, found: found)
            defer { for slot in run.slots.values { BookFiles.remove(slot) } }
            _ = try run.finish {
                // Before the marker goes. After it nothing would say that the state is this folder's, and the book would count as a copy without its sync.
                guard var home = moved else { return }
                // What it held when it was in its old place says nothing any more.
                (home.path, home.folder, home.content) = (folder, try FolderIdentity(folder), "")
                try home.write(state.path)
                try BookFiles.syncDirectory(state.path)
            }
        } catch {
            // What the save journal kept is said by the opening that succeeds, too.
            for case .kept(let path, let place) in found.all { try? KeptFiles.add(path, as: place.lastPathComponent, state) }
            throw BookError.stuck(error, (folder as NSString).lastPathComponent)
        }
        return (found.all, saved)
    }
}
