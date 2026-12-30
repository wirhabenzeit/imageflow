import Foundation

/// A folder itself, whatever it is called: its volume, inode and birth time.
package struct FolderIdentity: Codable, Equatable, Sendable {
    /// nil on volumes without a UUID (some network shares).
    let volume: String?
    package let inode: UInt64
    package let birth: Int64

    package init(volume: String?, inode: UInt64, birth: Int64) { (self.volume, self.inode, self.birth) = (volume, inode, birth) }

    package init(_ folder: String) throws {
        let info = try BookFiles.info(folder, following: true)
        self.init(volume: Self.volume(folder), inode: info.st_ino, birth: nanoseconds(info.st_birthtimespec))
    }

    package static func volume(_ path: String) -> String? {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString)?.lowercased()
    }

    package enum Place: Equatable { case at(String), gone, unknown(connected: Bool) }

    /// Where the folder is now, last seen at `path`. One in the Trash is gone. `unknown` when its volume is not connected, or
    /// is and cannot find a folder by its number. Throws when the system could not say, which is not `gone`.
    package func place(lastSeen path: String?) throws -> Place {
        func isHere(_ path: String) throws -> Bool { try BookFiles.answer { try FolderIdentity(path) } == self }
        if let path, try isHere(path) { return Self.inTrash(path) ? .gone : .at(path) }
        guard let volume else {
            // Without a UUID a volume cannot be told from another. Its place taken by something else says it is gone.
            let isTaken = try path.map { path in try BookFiles.answer { try BookFiles.info(path, following: true) } != nil } == true
            return isTaken ? .gone : .unknown(connected: false)
        }
        var mounts: UnsafeMutablePointer<statfs>?
        var count: Int32 = 0
        let isListed = BookFiles.call(.look, "/") { count = getmntinfo_r_np(&mounts, MNT_NOWAIT); return count > 0 }
        if !isListed && BookFiles.isTransient(errno) { throw BookFiles.failure("Reading", "/") }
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
            if BookFiles.call(.look, point, { fsgetpath(&buffer, buffer.count, &mount.f_fsid, inode) >= 0 }) {
                let found = BookFiles.text(buffer)
                if try isHere(found) { return Self.inTrash(found) ? .gone : .at(found) }
                searched = true
            } else if errno == ENOENT { searched = true } else if BookFiles.isTransient(errno) { throw BookFiles.failure("Finding", point) }
        }
        guard connected else { return .unknown(connected: false) }
        if searched { return .gone }
        // exFAT and FAT cannot say. One that was renamed where it is can be found; one that was moved cannot be told from
        // one that was deleted.
        if let path {
            let parent = (path as NSString).deletingLastPathComponent
            for name in try BookFiles.answer({ try BookFiles.names(in: parent) }) ?? [] where try isHere(parent + "/" + name) { return .at(parent + "/" + name) }
        }
        return .unknown(connected: true)
    }

    private static func inTrash(_ path: String) -> Bool { path.contains("/.Trash/") || path.contains("/.Trashes/") }
}

/// Whose state a state folder is (`home.json` in it): the one book folder that may use it. The state folder is named by
/// the book's `bookId`.
package struct BookHome: Codable, Equatable, Sendable {
    var version = 1
    package var path: String
    package var folder: FolderIdentity
    /// What the book held when the store last had it in hand (`content(of:in:template:)`), and when its manifests were
    /// last changed then.
    package var content = ""
    var changed: Int64 = 0
    /// Whether `project.json` has had the id. It gets it with the first save (`BookSession`); until then this state is found
    /// by the folder alone.
    var assigned = false
    /// Other ids `project.json` may have while it is this book: the one a copy came with, say.
    var aliases: Set<String> = []
    /// The hidden folder a copy is made in, until it is complete (`BookCopy`).
    var creating: String?
    /// The state of the app before this one that this began with, by its key there (`FormerBook`).
    package var formerKey: String?
    var question: BookQuestion?
    /// What the user said to the conversion to the newest format (`BookSession+Conversion.swift`); nil until they were asked.
    var conversion: ConversionDecision?
    /// The book was converted by a version of another Mac, and the user has not been told yet. Only set, or gone.
    var convertedBySync: Bool?

    /// The names in the file are those of the first release.
    private enum CodingKeys: String, CodingKey {
        case version, path, folder, content, changed, assigned, aliases, creating, formerKey = "electronKey", question, conversion, convertedBySync
    }

    static let name = "home.json"

    package init(path: String, folder: FolderIdentity) { (self.path, self.folder) = (path, folder) }

    package static func read(_ state: StateFolder) throws -> BookHome? {
        guard let bytes = try state.bytes(name), let home = try? JSONDecoder().decode(BookHome.self, from: bytes), home.version == 1 else { return nil }
        return home
    }

    package func write(_ state: String) throws { try BookFiles.replace(state + "/" + Self.name, with: try JSONEncoder().encode(self)) }

    /// Notes the book as it is on disk now. `id` is the one it has here.
    mutating func note(_ disk: BookDisk, in folder: String, id: String, template: String) throws {
        (path, content) = (folder, Self.content(of: disk, template: template))
        changed = try Self.changed(folder)
        if BookFormat.id(of: disk.documents[BookPath.project]) == id { assigned = true }
        // There is nothing left to ask: also when it was made so, or converted on another Mac.
        if !BookFormat.isLegacy(disk.documents) { conversion = .accepted }
    }

    /// Never goes back in a folder that stays the same one.
    static func changed(_ folder: String) throws -> Int64 {
        try BookPath.manifests.compactMap { try BookFiles.infoIfPresent(folder + "/" + $0, following: true).map { nanoseconds($0.st_ctimespec) } }.max() ?? 0
    }

    /// A digest by which a folder is the same version of the same book as another: the bytes of the manifests, the texts and
    /// the template, and the names and sizes of the pictures and files, which may be gigabytes.
    static func content(of disk: BookDisk, template: String) -> String {
        let documents = disk.documents.sorted { $0.key < $1.key }.map { $0.key + "\0" + BookFiles.digest($0.value) }
        return BookFiles.digest(Data((documents + sizes(disk) + [template]).joined(separator: "\0").utf8))
    }

    static func sizes(_ disk: BookDisk) -> [String] {
        disk.resources.filter { !$0.key.hasPrefix("template/") }.sorted { $0.key < $1.key }.map { "\($0.key)\0\($0.value.size)" }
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
