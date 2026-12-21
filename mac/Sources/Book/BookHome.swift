import Foundation

/// A folder itself, whatever it is called: its volume, inode and birth time.
struct FolderIdentity: Codable, Equatable, Sendable {
    /// nil on volumes without a UUID (some network shares).
    let volume: String?
    let inode: UInt64
    let birth: Int64

    init(volume: String?, inode: UInt64, birth: Int64) { (self.volume, self.inode, self.birth) = (volume, inode, birth) }

    init(_ folder: String) throws {
        let info = try BookFiles.info(folder, following: true)
        self.init(volume: Self.volume(folder), inode: info.st_ino, birth: nanoseconds(info.st_birthtimespec))
    }

    static func volume(_ path: String) -> String? {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString)?.lowercased()
    }

    /// The name Electron files a book's state under, as `sourceBookKey` (desktop/source-identity.ts) writes it. Electron
    /// asks `df` and `diskutil` for the volume's UUID.
    static func electronKey(of folder: String) throws -> String {
        let info = try BookFiles.info(folder, following: true)
        let volume = volume(folder).map { "volume-" + $0 } ?? String(UInt64(bitPattern: Int64(info.st_dev)))
        return "\(volume)-\(info.st_ino)-\(nanoseconds(info.st_birthtimespec))"
    }

    init?(electronKey: String) {
        let parts = electronKey.dropFirst("volume-".count).split(separator: "-")
        guard electronKey.hasPrefix("volume-"), parts.count == 7, let inode = UInt64(parts[5]), let birth = Int64(parts[6]) else { return nil }
        self.init(volume: parts[..<5].joined(separator: "-"), inode: inode, birth: birth)
    }

    enum Place: Equatable { case at(String), gone, unknown }

    /// Where the folder is now, last seen at `path`. One in the Trash is gone. `unknown` when its volume is not connected.
    func place(lastSeen path: String?) -> Place {
        if let path, (try? FolderIdentity(path)) == self { return Self.inTrash(path) ? .gone : .at(path) }
        guard let volume else {
            // Without a UUID a volume cannot be told from another. Its place taken by something else says it is gone.
            return path.map { FileManager.default.fileExists(atPath: $0) } == true ? .gone : .unknown
        }
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        defer { free(mounts) }
        var connected = false, searched = false
        for index in 0..<Int(max(count, 0)) {
            var mount = mounts![index]
            // A file server that does not answer would hold up everything; without looking its volume is unknown.
            guard mount.f_flags & UInt32(MNT_LOCAL) != 0 else { continue }
            let point = withUnsafePointer(to: &mount.f_mntonname) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            guard Self.volume(point) == volume else { continue }
            connected = true
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fsgetpath(&buffer, buffer.count, &mount.f_fsid, inode) >= 0 {
                let found = String(cString: buffer)
                if (try? FolderIdentity(found)) == self { return Self.inTrash(found) ? .gone : .at(found) }
                searched = true
            } else if errno == ENOENT { searched = true }
        }
        guard connected else { return .unknown }
        if searched { return .gone }
        // exFAT cannot find a folder by its number: look for one that was renamed where it is.
        guard let path else { return .unknown }
        let parent = (path as NSString).deletingLastPathComponent
        for name in (try? BookFiles.names(in: parent)) ?? [] where (try? FolderIdentity(parent + "/" + name)) == self { return .at(parent + "/" + name) }
        return .gone
    }

    private static func inTrash(_ path: String) -> Bool { path.contains("/.Trash/") || path.contains("/.Trashes/") }
}

/// Whose state a state folder is (`home.json` in it): the one book folder that may use it.
struct BookHome: Codable, Equatable, Sendable {
    var version = 1
    let id: String
    var path: String
    var folder: FolderIdentity
    /// What the book held when the store last had it in hand (`content(of:)`).
    var content: String

    static let name = "home.json"

    static func read(_ state: StateFolder) throws -> BookHome? {
        guard let bytes = try state.bytes(name), let home = try? JSONDecoder().decode(BookHome.self, from: bytes), home.version == 1 else { return nil }
        return home
    }

    func write(_ state: String) throws { try BookFiles.replace(state + "/" + Self.name, with: try JSONEncoder().encode(self)) }

    /// A digest of the manifests, the texts and the template: two folders with the same are the same version of a book.
    static func content(of disk: BookDisk, template: String) -> String {
        let documents = disk.documents.sorted { $0.key < $1.key }.map { $0.key + "\0" + BookFiles.digest($0.value) }
        return BookFiles.digest(Data((documents + [template]).joined(separator: "\0").utf8))
    }

    static func template(of disk: BookDisk, in folder: String) throws -> String {
        let files = disk.resources.keys.filter { $0.hasPrefix("template/") }.sorted()
        return BookFiles.digest(Data(try files.map { path in
            // A link counts as the link it is.
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: folder + "/" + path) { return path + "\0->" + target }
            return path + "\0" + BookFiles.digest(try BookFiles.read(folder + "/" + path, maximum: 256 << 20))
        }.joined(separator: "\0").utf8))
    }
}

/// Something the user or the app should know that the store did or found by itself.
public enum BookNotice: Equatable, Sendable {
    public enum Original: Equatable, Sendable {
        /// The book this one is a copy of.
        case at(URL)
        /// Its disk is not connected, so this may also be that book, moved. Its last known place, if it has one.
        case offline(URL?)
    }
    /// This folder has the `bookId` of another book on this Mac, so it was given a new one. It starts without that book's
    /// sync, history and approvals.
    case newID(previous: String, original: Original)
    /// A book with this `bookId` was here, and is gone; this folder holds something else, such as a backup of it or what
    /// a sync brought. It keeps the `bookId` and starts with new state. The old state is kept at the URL.
    case stateSetAside(URL)
    /// A save that was interrupted could not be finished, because these files were changed since. They stay as they are,
    /// and what the save would have written is kept at the URL.
    case saveSetAside(paths: [String], record: URL)
    /// Another program wrote a file while a save replaced it, and its version could not be put back: it is kept there.
    case kept(path: String, at: URL)
}

/// Finds the state of a book folder that is opened for editing, by the book's `bookId`, or makes it.
///
/// The rule behind every case: a state folder belongs to one book folder, its home. Another folder with the same id gets
/// it only when the home is certainly gone and the book is the same byte for byte. In doubt a folder is a copy: a copy
/// taken for the original would mix two books' sync and history, which nothing could take apart again.
struct BookClaim: Sendable {
    let folder: String
    let locations: BookLocations
    var probe: @Sendable (SaveStep) throws -> Void = { _ in }

    private(set) var notices: [BookNotice] = []

    struct Result: Sendable {
        let state: StateFolder
        let lock: FileLock
        let home: BookHome
        let disk: BookDisk
        let notices: [BookNotice]
    }

    init(_ folder: String, _ locations: BookLocations, probe: @escaping @Sendable (SaveStep) throws -> Void = { _ in }) {
        (self.folder, self.locations, self.probe) = (folder, locations, probe)
    }

    private var books: String { locations.books.path }
    private static let building = "new-"

    static func url(_ id: String, _ locations: BookLocations) -> URL { locations.books.appendingPathComponent(id, isDirectory: true) }

    /// Electron's folder of state for `folder`, if there is one.
    static func electron(_ folder: String, _ locations: BookLocations) throws -> StateFolder? {
        guard let root = locations.electronState else { return nil }
        return try StateFolder(existing: root.appendingPathComponent(try FolderIdentity.electronKey(of: folder), isDirectory: true))
    }

    /// The state whose home is this folder, without changing anything.
    static func existing(_ folder: String, _ locations: BookLocations) throws -> (StateFolder, BookHome)? {
        let identity = try FolderIdentity(folder)
        let id = BookFormat.id(of: try BookDisk.manifest(BookPath.project, in: folder))
        // Its own id first; any other only when the file was changed while the book was closed.
        let names = try BookFiles.names(in: locations.books.path).filter { $0 != id && UUID(uuidString: $0) != nil }
        for name in (id.map { [$0] } ?? []) + names.sorted() {
            guard let state = try StateFolder(existing: url(name, locations)), let home = try BookHome.read(state) else { continue }
            if home.folder == identity && home.id == name { return (state, home) }
        }
        return nil
    }

    /// Everything here can be interrupted and repeated: Electron's state is only read, a new state folder is built beside
    /// its place and renamed into it when complete, and the book is written before that only with the id it will have.
    mutating func settle() throws -> Result {
        try FileManager.default.createDirectory(at: locations.books, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Two folders with one id, opened at once, are settled one after the other.
        let turn = try FileLock(books + "/claims.lock", patience: 30, otherwise: .busy)
        defer { withExtendedLifetime(turn) {} }

        let electron = try Self.electron(folder, locations)
        if try electron?.sync()?.unfinished == true { throw BookError.unfinishedSync }
        try PendingSave.finishElectron(folder: folder, state: electron, probe: probe)

        let identity = try FolderIdentity(folder)
        if let (state, known) = try Self.existing(folder, locations) {
            let lock = try FileLock.writer(state)
            if try state.sync()?.unfinished == true { throw BookError.unfinishedSync }
            notices += try saver(state).recover()
            let manifests = try manifests()
            let id = BookFormat.id(of: manifests[BookPath.project])
            // Without an id it is still this book. With another it was made another book while it was closed.
            if id == nil || id == known.id {
                try write(id: known.id, manifests, state: state)
                return try result(state, lock, identity)
            }
        }
        let manifests = try manifests()
        try BookSaver(folder: folder, state: nil, probe: probe).sweep()

        let known = BookFormat.id(of: manifests[BookPath.project])
        if let result = try resume(known, identity) { return result }
        guard let id = known else {
            return try make(BookFiles.newName(), identity, manifests, from: electron, sync: .unlessSynced)
        }
        let place = Self.url(id, locations)
        if let state = try StateFolder(existing: place) {
            let home = try BookHome.read(state)
            switch home?.folder.place(lastSeen: home?.path) {
            case .at(let path)? where try Self.isBook(path, id): return try makeCopy(of: id, .at(URL(fileURLWithPath: path, isDirectory: true)), identity, manifests, electron)
            case .unknown?: return try makeCopy(of: id, .offline(home.map { URL(fileURLWithPath: $0.path, isDirectory: true) }), identity, manifests, electron)
            case .at?, .gone?, nil:
                // Held when the book is open and its folder was taken away under it.
                let lock = try FileLock.writer(state)
                let disk = try BookDisk.read(URL(fileURLWithPath: folder, isDirectory: true))
                if let home, home.content == BookHome.content(of: disk, template: try BookHome.template(of: disk, in: folder)),
                   try PendingSave.find(state: state) == nil { return try result(state, lock, identity) }
                let aside = locations.books.appendingPathComponent("\(id)-set-aside-\(BookFiles.newName())", isDirectory: true)
                guard rename(place.path, aside.path) == 0 else { throw BookFiles.failure("Setting aside", place.path) }
                notices.append(.stateSetAside(aside))
            }
        } else if let original = try electronOriginal(id, other: identity, electron) {
            return try makeCopy(of: id, original, identity, manifests, electron)
        }
        return try make(id, identity, manifests, from: electron, sync: .ofThisBook)
    }

    /// Whether the folder still has the id. One that cannot be read counts as if.
    private static func isBook(_ path: String, _ id: String) throws -> Bool {
        guard let project = try? BookDisk.manifest(BookPath.project, in: path), JSONObject(project) != nil else { return true }
        return BookFormat.id(of: project) ?? id == id
    }

    private func saver(_ state: StateFolder?) -> BookSaver { BookSaver(folder: folder, state: state, probe: probe) }

    private func manifests() throws -> [String: Data] {
        var found: [String: Data] = [:]
        for name in BookPath.manifests { found[name] = try BookDisk.manifest(name, in: folder) }
        try BookFormat.check(found)
        return found
    }

    /// Electron's state says nothing of where a book is, but its sync record names the `bookId`. A Finder copy opened
    /// first must not take the id from the book that syncs under it.
    private func electronOriginal(_ id: String, other: FolderIdentity, _ own: StateFolder?) throws -> BookNotice.Original? {
        guard let root = locations.electronState, try own?.sync()?.id != id else { return nil }
        for name in try BookFiles.names(in: root.path).sorted() {
            guard let identity = FolderIdentity(electronKey: name), identity != other,
                  let state = try? StateFolder(existing: root.appendingPathComponent(name)), (try? state.sync())?.id == id else { continue }
            switch identity.place(lastSeen: nil) {
            case .at(let path): return .at(URL(fileURLWithPath: path, isDirectory: true))
            case .unknown: return .offline(nil)
            case .gone: continue
            }
        }
        return nil
    }

    // MARK: - New state

    private enum SyncRecord { case none, unlessSynced, ofThisBook }

    private mutating func makeCopy(of id: String, _ original: BookNotice.Original, _ identity: FolderIdentity,
                                   _ manifests: [String: Data], _ electron: StateFolder?) throws -> Result {
        notices.append(.newID(previous: id, original: original))
        return try make(BookFiles.newName(), identity, manifests, from: electron, sync: .none)
    }

    private func make(_ id: String, _ identity: FolderIdentity, _ manifests: [String: Data], from electron: StateFolder?, sync: SyncRecord) throws -> Result {
        let staged = books + "/" + Self.building + id
        try Self.build(staged) { staged in
            if let electron {
                if let ledger = try electron.bytes("history/ledger.jsonl") { try Self.put(ledger, staged, "history/ledger.jsonl") }
                let record = try electron.sync()
                let carried = switch sync {
                case .none: false
                case .unlessSynced: record?.synced != true
                case .ofThisBook: record?.synced != true || record?.id == nil || record?.id == id
                }
                // Byte for byte: sync-marks.json names the sync.json it belongs to by its digest.
                if carried { for name in ["sync/sync.json", "sync/sync-marks.json", "sync/sync-cover.json"] {
                    if let bytes = try electron.bytes(name) { try Self.put(bytes, staged, name) }
                } }
            }
            if let approvals = try electronApprovals() { try Self.put(approvals, staged, Self.approvals) }
            try probe(.staged("state"))
            // Last: without it the folder is not complete.
            try BookHome(id: id, path: folder, folder: identity, content: "").write(staged)
        }
        try probe(.recorded)
        try write(id: id, manifests, state: nil)
        try probe(.synced)
        return try finish(id, identity)
    }

    static let approvals = "approvals.json"

    static func build(_ staged: String, _ fill: (String) throws -> Void) throws {
        try? FileManager.default.removeItem(atPath: staged)
        guard mkdir(staged, 0o700) == 0 else { throw BookFiles.failure("Creating", staged) }
        try fill(staged)
        try BookFiles.syncDirectory(staged)
    }

    static func put(_ bytes: Data, _ folder: String, _ name: String) throws {
        let parent = ((folder + "/" + name) as NSString).deletingLastPathComponent
        if mkdir(parent, 0o700) != 0 && errno != EEXIST { throw BookFiles.failure("Creating", parent) }
        try BookFiles.writeDurably(bytes, to: folder + "/" + name)
        try BookFiles.syncDirectory(parent)
    }

    private func finish(_ id: String, _ identity: FolderIdentity) throws -> Result {
        let place = Self.url(id, locations)
        guard renamex_np(books + "/" + Self.building + id, place.path, UInt32(RENAME_EXCL)) == 0 else { throw BookFiles.failure("Creating", place.path) }
        try BookFiles.syncDirectory(books)
        let state = try StateFolder(existing: place)!
        return try result(state, try FileLock.writer(state), identity)
    }

    /// State that was complete but for its last step, for this folder under this id. Other remains of this folder, and
    /// incomplete ones, go; one that waits for another folder stays.
    private func resume(_ id: String?, _ identity: FolderIdentity) throws -> Result? {
        var found = false
        for name in try BookFiles.names(in: books) where name.hasPrefix(Self.building) {
            let path = books + "/" + name
            let home = try StateFolder(existing: URL(fileURLWithPath: path)).flatMap(BookHome.read)
            if let id, home?.folder == identity, home?.id == id, name == Self.building + id, access(books + "/" + id, F_OK) != 0 { found = true; continue }
            if home == nil || home?.folder == identity { try FileManager.default.removeItem(atPath: path) }
        }
        return found ? try finish(id!, identity) : nil
    }

    private func write(id: String, _ manifests: [String: Data], state: StateFolder?) throws {
        let before = manifests[BookPath.project]!, after = BookFormat.with(id: id, before)
        if after != before { try BookSaver(folder: folder, state: state, probe: probe).save([FileChange(path: BookPath.project, before: before, after: after)]) }
    }

    /// Reads the book as it is now and notes where it is.
    private func result(_ state: StateFolder, _ lock: FileLock, _ identity: FolderIdentity) throws -> Result {
        let disk = try BookDisk.read(URL(fileURLWithPath: folder, isDirectory: true))
        try BookFormat.check(disk.documents)
        let content = BookHome.content(of: disk, template: try BookHome.template(of: disk, in: folder))
        let home = BookHome(id: state.url.lastPathComponent, path: folder, folder: identity, content: content)
        if try BookHome.read(state) != home { try home.write(state.path) }
        return Result(state: state, lock: lock, home: home, disk: disk, notices: notices)
    }

    // MARK: - Approvals

    /// What the user allowed this very folder in Electron. As `readSourceRegistry` (desktop/source-identity.ts): a record
    /// that exists is final, also when it is damaged. Before it, older releases used the device number, which changes; of
    /// those, entries that contradict each other count for nothing.
    private func electronApprovals() throws -> Data? {
        guard let root = locations.electronApprovals else { return nil }
        let key = try FolderIdentity.electronKey(of: folder), identity = try FolderIdentity(folder)
        func entries(_ name: String) throws -> [String: Any]? {
            guard let bytes = try StateFolder(existing: root)?.bytes(name) else { return nil }
            return try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] ?? [:]
        }
        if let bytes = try StateFolder(existing: root)?.bytes(key + ".json") { return JSONObject(bytes) == nil ? nil : bytes }
        guard identity.volume != nil, identity.inode != 0, identity.birth > 0 else { return nil }
        var merged: [String: Any] = [:], contradicted: Set<String> = []
        for name in try BookFiles.names(in: root.path).sorted()
        where name.range(of: "^[0-9]+-\(identity.inode)-\(identity.birth)\\.json$", options: .regularExpression) != nil {
            for (entry, value) in try entries(name) ?? [:] {
                if let other = merged[entry], !(other as AnyObject).isEqual(value) { contradicted.insert(entry) } else { merged[entry] = value }
            }
        }
        for entry in contradicted { merged[entry] = nil }
        return merged.isEmpty ? nil : try JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
