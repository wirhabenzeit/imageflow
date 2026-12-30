import Foundation
import ImageFlowLocations

/// Finds the state of a book folder that is opened for editing, by the book's `bookId`, or makes it.
///
/// The rule behind every case: a state folder belongs to one book folder, its home. Another folder with the same id gets it
/// only when the home is certainly gone and the book is the same one in the same version, or when the user says so. In doubt
/// a folder is a copy: a copy taken for the original would mix two books' sync and history, which nothing could take apart
/// again.
///
/// The book itself is not written, except to finish an interrupted save: an id it is given here is in its state folder
/// until the first save.
package struct BookClaim: Sendable {
    let folder: String
    let locations: BookLocations
    var probe: @Sendable (SaveStep) throws -> Void = { _ in }

    private(set) var notices: [BookNotice] = []
    /// What the app before this one has of the folder, once `claim` has asked.
    private var formerBook: (any FormerBook)?

    struct Result: Sendable {
        let state: StateFolder
        let lock: FileLock
        /// The lock of the folder that the Electron bridge takes too (BridgeLock.swift).
        let acrossApps: FileLock
        let home: BookHome
        let disk: BookDisk
        let notices: [BookNotice]
    }

    init(_ folder: String, _ locations: BookLocations, probe: @escaping @Sendable (SaveStep) throws -> Void = { _ in }) {
        (self.folder, self.locations, self.probe) = (folder, locations, probe)
    }

    private var books: String { locations.books.path }

    package static func url(_ id: String, _ locations: BookLocations) -> URL { locations.books.appendingPathComponent(id, isDirectory: true) }
    /// Manifests that were put back before the claim began. It is news, unless a save of this Mac had moved them away.
    var restored: [String] = []

    private func states() throws -> [StateFolder] { try Self.states(locations) }
    /// All state on this Mac, whatever it is of: for what may know of a file that is to be kept.
    package static func states(_ locations: BookLocations) throws -> [StateFolder] {
        let books = locations.books.path
        return try BookFiles.names(in: books).filter { try BookFiles.infoIfPresent(books + "/" + $0).map(BookFiles.isDirectory) ?? false }
            .compactMap { try StateFolder(existing: url($0, locations)) }
    }
    private func state(_ name: String) throws -> StateFolder? { try StateFolder(existing: Self.url(name, locations)) }

    /// The state whose home is this folder, without changing anything. A folder can have several, when it held different
    /// books: first the one of the id it has now, then the one used last.
    package static func existing(_ folder: String, _ locations: BookLocations) throws -> (StateFolder, BookHome)? {
        let (identity, id) = (try FolderIdentity(folder), BookFormat.id(of: try BookDisk.manifest(BookPath.project, in: folder)))
        var found: [(state: StateFolder, home: BookHome, rank: Int, used: Int64)] = []
        for name in (id.map { [$0] } ?? []) + (try BookFiles.names(in: locations.books.path).filter { $0 != id && UUID(uuidString: $0) != nil }) {
            guard let state = try StateFolder(existing: url(name, locations)), let home = try BookHome.read(state), home.folder == identity else { continue }
            if name == id { return (state, home) }
            let used = nanoseconds(try BookFiles.info(state.path + "/" + BookHome.name).st_mtimespec)
            found.append((state, home, id.map(home.aliases.contains) == true ? 1 : 0, used))
        }
        return found.max { ($0.rank, $0.used) < ($1.rank, $1.used) }.map { ($0.state, $0.home) }
    }

    /// Two folders with one id, opened at once, are settled one after the other.
    private static func turn(_ locations: BookLocations) throws -> FileLock {
        try FileManager.default.createDirectory(at: locations.books, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return try FileLock(locations.books.path + "/claims.lock", patience: 30, otherwise: .busy)
    }

    // MARK: - Opening

    /// Everything here can be interrupted and repeated: a new state folder is built beside its place and renamed into it
    /// when complete, and nothing refers to it before that.
    mutating func settle() throws -> Result {
        try hold()
        let result = try claim()
        // The older app looks for this lock only after taking its own, and so does this one: whichever came second in
        // a race sees the other. Read anew, since its state folder may be minutes or moments old.
        guard try locations.former?.book(at: folder, locations).isOpen(folder) != true else { throw BookError.alreadyOpen }
        // The folder as it was after the book had been read.
        try checkHolds(result.home.folder)
        return result
    }

    /// Takes the lock of the folder that the Electron bridge takes too, if this claim has not yet. Before anything of the
    /// book is finished or put back, since the bridge may be at just that; so the session calls it ahead of the claim.
    mutating func hold() throws {
        if acrossApps == nil {
            let identity = try FolderIdentity(folder)
            (acrossApps, held) = (try FileLock.acrossApps(identity, locations), identity)
        }
        try checkHolds(try FolderIdentity(folder))
    }
    private var acrossApps: FileLock?
    /// The folder that `acrossApps` is of.
    private var held: FolderIdentity?

    /// Refuses a folder that another program, which does not coordinate, has put in the place of the one whose lock is held: the other app could have
    /// that one open. Nothing is wrong with it, so the next try takes its own lock.
    func checkHolds(_ identity: FolderIdentity) throws {
        guard held?.isSameFolder(identity) == true else { throw BookError.busy }
    }

    private mutating func claim() throws -> Result {
        try BookFiles.checkWritable(folder)
        let former = try locations.former?.book(at: folder, locations)
        guard try former?.isOpen(folder) != true else { throw BookError.alreadyOpen }
        formerBook = former
        let turn = try Self.turn(locations)
        defer { withExtendedLifetime(turn) {} }
        try tidy()
        let theirs = try former?.sync()
        if theirs?.unfinished == true { throw BookError.unfinishedSync }
        try former?.finishSave(in: folder, probe: probe)

        let identity = try FolderIdentity(folder)
        let found = BookFormat.id(of: try BookDisk.manifest(BookPath.project, in: folder))
        var previous: String?
        if var (state, home) = try Self.existing(folder, locations) {
            if let former, home.formerKey == former.key { try former.noteTaken() }
            let known = state.name
            guard let found, found != known, !home.aliases.contains(found) else { return try stay(state, home) }
            // Another id came while the book was closed. Nothing of either book is read or finished before it is clear whose
            // the folder is.
            switch try owner(of: found, identity, former) {
            case .at, .unfound:
                home.aliases.insert(found)
                notices.append(.idKept(known, found: found))
                return try stay(state, home)
            case .none where !home.assigned:
                // The book had none yet and another Mac gave it this one. Two Macs then agree.
                let lock = try FileLock.writer(state)
                let place = Self.url(found, locations)
                try Self.move(state.path, place.path, RENAME_EXCL, "Renaming")
                state = try StateFolder(existing: place)!
                return try stay(state, home, lock)
            case .none, .gone: previous = known
            }
        }

        var manifests: [String: Data] = [:]
        for name in BookPath.manifests { manifests[name] = try BookDisk.manifest(name, in: folder) }
        try BookFormat.check(manifests)
        let saver = BookSaver(folder: folder, state: nil)
        try saver.sweep(asking: states)
        notices += saver.found.all

        // 1.0 knew it by this one, and something took it out of the file.
        guard let id = found ?? theirs?.id else { return try make(BookFiles.newName(), from: former) }
        let own = try setAside(id).first { $0.home?.folder == identity }
        switch try owner(of: id, identity, former) {
        case .at(let other):
            if let own {
                let question = BookQuestion(kind: .displaced(by: other), id: id, state: own.state.name)
                return try make(BookFiles.newName(), aliases: [id], question, from: former, own: own.state)
            }
            notices.append(.newID(previous: id, original: other))
            return try make(BookFiles.newName(), aliases: [id], from: former)
        case .unfound(let last, let connected, let key):
            let question = BookQuestion(kind: .moved(lastSeen: last, diskConnected: connected), id: id, state: key == nil ? id : nil, formerKey: key)
            return try make(BookFiles.newName(), aliases: [id], question, from: former)
        case .gone(let state, let home):
            // Held when the book is open and its folder was taken away under it.
            let lock = try FileLock.writer(state)
            let unfinished = try state.bytes(PendingSave.name) != nil
            if own == nil, !unfinished, let home {
                let disk = try BookDisk.read(URL(fileURLWithPath: folder, isDirectory: true))
                if home.content == BookHome.content(of: disk, template: try BookHome.template(of: disk, in: folder)) { return try stay(state, home, lock) }
            }
            let aside = try putAside(state)
            if let own { return try reclaim(own.state, id) }
            return try make(id, BookQuestion(kind: .restored(unfinishedSave: unfinished), id: id, state: aside), from: former)
        case .none:
            if let own { return try reclaim(own.state, id) }
            if let previous { return try make(id, BookQuestion(kind: .otherID, id: previous, state: previous), from: former) }
            // Also what a crash left between setting state aside and making new.
            if let last = try setAside(id).first?.state {
                let unfinished = try last.bytes(PendingSave.name) != nil
                return try make(id, BookQuestion(kind: .restored(unfinishedSave: unfinished), id: id, state: last.name), from: former)
            }
            let known = try former?.hasState == true || former?.approvals() != nil
            return try make(id, known ? nil : BookQuestion(kind: .unseen, id: id), from: former)
        }
    }

    /// The state is this folder's, and the book on disk is the one it belongs to.
    private mutating func stay(_ state: StateFolder, _ home: BookHome, _ lock: FileLock? = nil) throws -> Result {
        let lock = try lock ?? FileLock.writer(state)
        if try state.sync()?.unfinished == true { throw BookError.unfinishedSync }
        if let pending = try PendingSave.find(state: state) { restored.removeAll(where: pending.files.map(\.path).contains) }
        notices += try BookSaver(folder: folder, state: state, probe: probe).recover()
        try BookImport.recover(folder, state)
        var home = home
        if let question = home.question, try !stands(question) { home.question = nil }
        return try result(state, lock, home)
    }

    /// Whether a question asked before is still one.
    private func stands(_ question: BookQuestion) throws -> Bool {
        if let name = question.state, try state(name) == nil { return false }
        if case .moved = question.kind, case .at = try owner(of: question.id, try FolderIdentity(folder), formerBook) { return false }
        return true
    }

    private enum Owner {
        case at(URL), unfound(URL?, connected: Bool, formerKey: String?), gone(StateFolder, BookHome?), none
    }

    /// Which other folder a `bookId` belongs to on this Mac.
    private func owner(of id: String, _ identity: FolderIdentity, _ former: (any FormerBook)?) throws -> Owner {
        guard let state = try state(id) else { return try formerOwner(of: id, identity, former) }
        guard let home = try BookHome.read(state) else { return .gone(state, nil) }
        switch try home.folder.place(lastSeen: home.path.isEmpty ? nil : home.path) {
        case .at(let path) where home.folder != identity && Self.isBook(path, id, home): return .at(URL(fileURLWithPath: path, isDirectory: true))
        case .at, .gone: return .gone(state, home)
        case .unknown(let connected): return .unfound(home.path.isEmpty ? nil : URL(fileURLWithPath: home.path, isDirectory: true), connected: connected, formerKey: nil)
        }
    }

    /// Whether the folder still holds the book. One that cannot be read counts as if.
    private static func isBook(_ path: String, _ id: String, _ home: BookHome? = nil) -> Bool {
        guard let project = try? BookDisk.manifest(BookPath.project, in: path), let found = BookFormat.id(of: project) else { return true }
        return found == id || home?.aliases.contains(found) == true
    }

    /// The state of the app before this one says nothing of where a book is, but its sync record names the `bookId`. There a copy and its original
    /// had one id and state each. The one that syncs is the book, whichever is opened first; then the one that did.
    private func formerOwner(of id: String, _ identity: FolderIdentity, _ own: (any FormerBook)?) throws -> Owner {
        guard let app = locations.former else { return .none }
        var mine = 0
        if let sync = try own?.sync(), sync.id ?? id == id { mine = sync.claim }
        var best: (claim: Int, owner: Owner) = (mine, .none)
        for name in try app.keys().sorted() {
            guard let theirs = try BookFiles.answer({ try app.book(key: name, locations) }), let other = theirs.identity, other != identity, try !theirs.isTaken,
                  let sync = try BookFiles.answer({ try theirs.sync() }) ?? nil, sync.claim > best.claim, sync.id == nil || sync.id == id else { continue }
            switch try other.place(lastSeen: nil) {
            case .at(let path):
                // Without an id in the record it is of the book that is there.
                let there = BookFormat.id(of: try BookFiles.answer { try BookDisk.manifest(BookPath.project, in: path) } ?? nil)
                if there == id || there == nil && sync.id == id { best = (sync.claim, .at(URL(fileURLWithPath: path, isDirectory: true))) }
            case .unknown(let connected) where sync.id == id: best = (sync.claim, .unfound(nil, connected: connected, formerKey: name))
            case .unknown, .gone: continue
            }
        }
        return best.owner
    }

    // MARK: - State folders

    private static func move(_ source: String, _ target: String, _ flag: Int32, _ what: String) throws {
        let code = try BookFiles.move(source, target, UInt32(flag))
        guard code == 0 else { throw BookFiles.failure(what, source, code) }
    }

    /// Folders with this in their name are kept for the user's answer, or for the book folder they belong to.
    private static let aside = "-set-aside-"

    private func setAside(_ id: String) throws -> [(state: StateFolder, home: BookHome?)] {
        try BookFiles.names(in: books).filter { $0.hasPrefix(id + Self.aside) }
            .compactMap { name in try state(name).map { ($0, try BookHome.read($0), try BookFiles.info($0.path).st_ctimespec) } }
            .sorted { nanoseconds($0.2) > nanoseconds($1.2) }.map { ($0.0, $0.1) }
    }

    /// `reason` other than `aside`: what an answer of the user replaced. It is kept, and not offered again.
    private func putAside(_ state: StateFolder, _ reason: String = aside) throws -> String {
        let name = state.name.prefix(36) + reason + BookFiles.newName()
        try Self.move(state.path, books + "/" + name, RENAME_EXCL, "Setting aside")
        try BookFiles.syncDirectory(books)
        return String(name)
    }
    private static let replaced = "-replaced-"

    /// The folder has come back and nobody else has its id.
    private mutating func reclaim(_ own: StateFolder, _ id: String) throws -> Result {
        let home = try BookHome.read(own)!
        try Self.move(own.path, books + "/" + id, RENAME_EXCL, "Renaming")
        return try stay(try state(id)!, home)
    }

    /// New state under `id`, from what the app before this one has of this folder, or of `folder` in another place, and has not given yet.
    /// `own` is state of this same folder that cannot be used whole.
    private func make(_ id: String, aliases: Set<String> = [], _ question: BookQuestion? = nil, from former: (any FormerBook)?, own: StateFolder? = nil) throws -> Result {
        try build(id) { staged in
            var home = BookHome(path: folder, folder: try FolderIdentity(folder))
            (home.aliases, home.question) = (aliases, question)
            try fill(staged, id, &home, from: former, own: own)
            try probe(.staged("state"))
            return home
        }
        try probe(.recorded)
        try former?.noteTaken()
        let state = try state(id)!
        return try result(state, try FileLock.writer(state), try BookHome.read(state)!)
    }

    private func build(_ id: String, _ fill: (String) throws -> BookHome) throws {
        let staged = books + "/" + Self.building + id
        try? FileManager.default.removeItem(atPath: staged)
        try BookFiles.makeNewFolder(staged, mode: 0o700)
        do {
            // Its home last: without it the folder is nobody's.
            try fill(staged).write(staged)
            try BookFiles.syncDirectory(staged)
            try Self.move(staged, books + "/" + id, RENAME_EXCL, "Creating")
            try BookFiles.syncDirectory(books)
        } catch {
            try? FileManager.default.removeItem(atPath: staged)
            throw error
        }
    }
    private static let building = "new-"

    private func fill(_ staged: String, _ id: String, _ home: inout BookHome, from former: (any FormerBook)?, own: StateFolder?) throws {
        home.formerKey = former?.key
        var files: [String: Data?] = [:]
        if let former, try !former.isTaken {
            files[Self.approvals] = try former.approvals()
            files[Self.sources] = try former.sources()
            files[Self.ledger] = try former.ledger(of: folder)
            if let sync = try former.sync() {
                let found = BookFormat.id(of: try BookDisk.manifest(BookPath.project, in: folder))
                if sync.id ?? found ?? id == id {
                    // Byte for byte: sync-marks.json names the sync.json it belongs to by its digest.
                    for (name, bytes) in try former.syncFiles() { files[name] = bytes }
                } else { files[PullPlan.recordName] = try former.choices() }
            }
        }
        if let own {
            for name in [Self.approvals, Self.places, Self.sources, Self.ledger] { if let bytes = try own.bytes(name) { files[name] = bytes } }
            home.formerKey = try BookHome.read(own)?.formerKey ?? home.formerKey
        }
        for (name, bytes) in files { if let bytes { try Self.put(bytes, staged, name) } }
    }

    static let approvals = "approvals.json"
    /// Where the linked sources are. It goes wherever `approvals` goes.
    static let places = SourceLocations.fileName
    static let sources = "sources.json"
    static let ledger = "history/ledger.jsonl"

    package static func put(_ bytes: Data, _ folder: String, _ name: String) throws {
        let parent = ((folder + "/" + name) as NSString).deletingLastPathComponent
        try BookFiles.makeFolder(parent, mode: 0o700)
        try BookFiles.writeDurably(bytes, to: folder + "/" + name)
        try BookFiles.syncDirectory(parent)
    }

    /// Reads the book as it is now and notes where it is.
    private func result(_ state: StateFolder, _ lock: FileLock, _ found: BookHome) throws -> Result {
        let saver = BookSaver(folder: folder, state: state)
        try saver.endAsides()
        let disk = try BookDisk.read(URL(fileURLWithPath: folder, isDirectory: true))
        try BookFormat.check(disk.documents)
        var home = found
        home.folder = try FolderIdentity(folder)
        try home.note(disk, in: folder, id: state.name, template: try BookHome.template(of: disk, in: folder))
        let older = found.folder == home.folder && !found.content.isEmpty && found.content != home.content && home.changed < found.changed
        if home != found { try home.write(state.path) }
        // `settle` holds it before the claim.
        return Result(state: state, lock: lock, acrossApps: acrossApps!, home: home, disk: disk, notices: restored.map { .broughtBack(path: $0) } + notices + saver.found.all + (older ? [.olderBook] : []))
    }

    // MARK: - Copies that are being made

    /// State for a copy that `BookCopy` begins in the hidden folder `staged`, and the lock that says it is still at it. With
    /// its home known from the start, a copy of the copy cannot take its place, and what a crash leaves can be found.
    static func begin(_ id: String, at target: String, in staged: String, allowed: BookAllowances, sync: Data? = nil, _ locations: BookLocations) throws -> (StateFolder, FileLock) {
        let turn = try turn(locations)
        defer { withExtendedLifetime(turn) {} }
        try BookClaim(target, locations).build(id) { folder in
            if let approvals = allowed.approvals { try put(approvals, folder, Self.approvals) }
            if let places = allowed.places { try put(places, folder, Self.places) }
            if let sync { try put(sync, folder, PullPlan.recordName) }
            var home = BookHome(path: target, folder: try FolderIdentity(staged))
            home.creating = staged
            return home
        }
        let state = try StateFolder(existing: url(id, locations))!
        return (state, try FileLock.writer(state))
    }
    /// The same for a book that is downloaded (`DownloadedBook`), which has its id already. Throws `stillThere` or `mayReturn` when this Mac has the book, or may have it
    /// on a disk that is not connected. State of one that is gone is set aside, not removed: it may hold an unfinished save. `fill` writes what the state begins with.
    static func beginDownload(_ id: String, at target: String, in staged: String, _ locations: BookLocations, _ fill: (StateFolder) throws -> Void) throws -> (StateFolder, FileLock) {
        let turn = try turn(locations)
        defer { withExtendedLifetime(turn) {} }
        let claim = BookClaim(target, locations)
        // Also what an earlier download left that was cut off.
        try claim.tidy()
        switch try claim.owner(of: id, try FolderIdentity(staged), locations.former?.book(at: staged, locations)) {
        case .at(let place): throw BookError.stillThere(place)
        case .unfound(let place, _, _): throw BookError.mayReturn(place ?? locations.books.appendingPathComponent(id))
        case .gone(let state, _):
            let lock = try FileLock.writer(state)
            defer { withExtendedLifetime(lock) {} }
            _ = try claim.putAside(state)
        case .none: break
        }
        try claim.build(id) { folder in
            try fill(StateFolder(existing: URL(fileURLWithPath: folder, isDirectory: true))!)
            var home = BookHome(path: target, folder: try FolderIdentity(staged))
            home.creating = staged
            return home
        }
        let state = try StateFolder(existing: url(id, locations))!
        return (state, try FileLock.writer(state))
    }

    /// State for a book folder that is not looked at now, as its disk may be away: what the app before this one has of it, under the `bookId` that app's sync record names. The book
    /// is claimed as ever when it is opened, and finds this by the folder (`existing`). `path`: where it was last seen, if that is known.
    ///
    /// False, and nothing is made, when this Mac has state under the id or of the folder already: whose that is, is for the claim to find out, with the book in hand.
    package static func begin(_ id: String, for identity: FolderIdentity, lastSeen path: String?, from former: any FormerBook, _ locations: BookLocations) throws -> Bool {
        let turn = try turn(locations)
        defer { withExtendedLifetime(turn) {} }
        let claim = BookClaim(path ?? "", locations)
        guard try claim.state(id) == nil, try claim.setAside(id).isEmpty, try !states(locations).contains(where: { try BookHome.read($0)?.folder == identity }) else { return false }
        try claim.build(id) { staged in
            var home = BookHome(path: path ?? "", folder: identity)
            home.formerKey = former.key
            var files = try former.syncFiles()
            (files[approvals], files[sources], files[ledger]) = (try former.approvals(), try former.sources(), try former.ledger(of: nil))
            for (name, bytes) in files { try put(bytes, staged, name) }
            return home
        }
        return true
    }

    /// Removes what never became state, and copies whose making was cut short.
    private func tidy() throws {
        for name in try BookFiles.names(in: books) {
            if name.hasPrefix(Self.building) { try FileManager.default.removeItem(atPath: books + "/" + name) }
            guard UUID(uuidString: name) != nil, let state = try? state(name), var home = try? BookHome.read(state), let staged = home.creating,
                  let lock = try? FileLock.writer(state) else { continue }
            defer { withExtendedLifetime(lock) {} }
            let there: FolderIdentity?
            // Not known now; the next opening looks again.
            do { there = try BookFiles.answer { try FolderIdentity(staged) } } catch { continue }
            if there == home.folder {
                guard (staged as NSString).lastPathComponent.hasPrefix(BookCopy.prefix) else { continue }
                try? FileManager.default.removeItem(atPath: staged)
                if try BookFiles.infoIfPresent(staged) == nil { try FileManager.default.removeItem(atPath: state.path) }
                continue
            }
            switch try home.folder.place(lastSeen: home.path) {
            case .at:
                home.creating = nil
                try home.write(state.path)
            case .gone: try FileManager.default.removeItem(atPath: state.path)
            case .unknown: continue
            }
        }
    }

    // MARK: - The user's answer

    /// Carries out what the user says to `home.question`. Returns the state the open book goes on with; `lock` is a new one
    /// when it is another folder of state. What it replaces is kept under another name.
    mutating func answer(_ answer: BookAnswer, _ current: StateFolder, _ home: BookHome) throws -> (state: StateFolder, lock: FileLock?, home: BookHome, notices: [BookNotice]) {
        guard let question = home.question else { throw BookError.nothingToAnswer }
        let turn = try Self.turn(locations)
        defer { withExtendedLifetime(turn) {} }
        var home = home
        home.question = nil
        switch (answer, question.kind) {
        case (.same, .unseen), (.separate, .moved), (.separate, .displaced), (.separate, .otherID):
            try home.write(current.path)
            return (current, nil, home, [])
        case (.separate, .unseen), (.separate, .restored):
            let (state, home) = try rename(current, home)
            return (state, nil, home, [])
        case (.same, .moved), (.same, .restored), (.same, .displaced), (.same, .otherID): return try adopt(question, current, home)
        }
    }

    /// Gives an open book another id, as one that is no longer the book it was.
    func renamed(_ current: StateFolder, _ home: BookHome) throws -> (state: StateFolder, home: BookHome) {
        let turn = try Self.turn(locations)
        defer { withExtendedLifetime(turn) {} }
        return try rename(current, home)
    }
    private func rename(_ current: StateFolder, _ home: BookHome) throws -> (state: StateFolder, home: BookHome) {
        let id = BookFiles.newName()
        var home = home
        home.aliases.insert(current.name)
        home.assigned = false
        // The home first: under its old name it is still this folder's.
        try home.write(current.path)
        try Self.move(current.path, books + "/" + id, RENAME_EXCL, "Renaming")
        try BookFiles.syncDirectory(books)
        return (try state(id)!, home)
    }

    private mutating func adopt(_ question: BookQuestion, _ current: StateFolder, _ mine: BookHome) throws -> (state: StateFolder, lock: FileLock?, home: BookHome, notices: [BookNotice]) {
        if try question.state == nil && state(question.id) == nil, let key = question.formerKey, let app = locations.former { try importState(question.id, app.book(key: key, locations)) }
        guard let old = try question.state.flatMap(state) ?? state(question.id) else { throw BookError.nothingToAnswer }
        let lock = try FileLock.writer(old)
        if try old.sync()?.unfinished == true { throw BookError.unfinishedSync }
        var home = try BookHome.read(old) ?? mine
        // Its disk may have been connected since the question was asked.
        if case .moved = question.kind, case .at(let path) = try home.folder.place(lastSeen: home.path), home.folder != mine.folder, Self.isBook(path, question.id, home) {
            throw BookError.stillThere(URL(fileURLWithPath: path, isDirectory: true))
        }
        // The other folder that has the place now, unless it is this one.
        let place = books + "/" + question.id
        let other = old.path == place ? nil : try state(question.id)
        let theirs = try other.flatMap { $0.path == current.path ? nil : try FileLock.writer($0) }
        defer { withExtendedLifetime(theirs) {} }

        // The save it did not finish is of another version than the one the user sees.
        if let pending = try PendingSave.find(state: old) {
            notices.append(.saveSetAside(paths: pending.files.map(\.path).sorted(), record: try pending.setAside(for: place)))
        }
        home.aliases.formUnion(mine.aliases.union([current.name]))
        if let found = BookFormat.id(of: try BookDisk.manifest(BookPath.project, in: folder)) { home.aliases.insert(found) }
        home.aliases.remove(question.id)
        (home.path, home.folder, home.content, home.changed, home.question) = (mine.path, mine.folder, mine.content, mine.changed, nil)
        try home.write(old.path)
        if other != nil {
            // At one stroke, so that a crash leaves one of the two in place.
            try Self.move(old.path, place, RENAME_SWAP, "Replacing")
        }
        if let replaced = other?.path == current.path ? try state(old.name) : current { _ = try putAside(replaced, Self.replaced) }
        try BookFiles.syncDirectory(books)
        return (try state(question.id)!, lock, home, notices)
    }

    /// The state of a book whose disk is not connected, and that was never open in this app.
    private func importState(_ id: String, _ former: any FormerBook) throws {
        guard try !former.isTaken, let identity = former.identity else { throw BookError.nothingToAnswer }
        // That app finishes a pull only in the folder it was begun in.
        if try former.sync()?.unfinished == true { throw BookError.unfinishedSync }
        if case .at(let path) = try identity.place(lastSeen: nil) { throw BookError.stillThere(URL(fileURLWithPath: path, isDirectory: true)) }
        try build(id) { staged in
            var home = BookHome(path: folder, folder: try FolderIdentity(folder))
            try fill(staged, id, &home, from: former, own: nil)
            return home
        }
        try former.noteTaken()
    }
}
