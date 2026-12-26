#if os(macOS)
import CoreServices
#endif
import Foundation

/// Where an open book is, and what is allowed to it on this Mac.
public struct PicturesPlace: Equatable, Sendable {
    public var folder: URL
    /// `approvals.json`: the files outside the book that the user chose. Nothing else outside it is read, nor looked at.
    public var approvals: Data?
    /// The book's own state folder on this Mac, for what was read of its files. nil for a book that keeps none.
    public var state: URL?
    public init(folder: URL, approvals: Data?, state: URL?) { (self.folder, self.approvals, self.state) = (folder, approvals, state) }
}

/// The files the user allowed a book to read outside its folder, as desktop/source-access.ts keeps them.
struct SourceApprovals: Equatable, Sendable {
    private struct Grant: Equatable, Sendable { let path: String; let accept: [String]? }
    private var grants: [String: Grant]

    init(_ file: Data?) {
        let entries = file.flatMap { try? PictureJSON(parsing: $0) }?.object ?? [:]
        grants = entries.compactMapValues { entry in entry["path"]?.string.map { Grant(path: $0, accept: entry["accept"]?.array?.compactMap(\.string)) } }
    }
    /// The types that a parameter file was approved with; nil for one that never was.
    func accept(_ key: String) -> [String]? { grants[key]?.accept }
    /// Where the user has looked for originals, the latest last.
    var folders: [String] { grants.filter { $0.key.hasPrefix("folder:") }.map(\.value.path).sorted() }
    /// As if the user had chosen this one, too.
    func adding(_ found: FoundOriginal) -> SourceApprovals {
        var all = self
        all.grants[found.key] = Grant(path: found.path, accept: found.accept)
        return all
    }
    func allows(_ source: FileSource) -> Bool {
        guard source.isLinked else { return true }
        guard let grant = grants[source.key], grant.path.utf8.elementsEqual(source.path.utf8) else { return false }
        return source.kind != .file || grant.accept?.contains(source.fileExtension) == true
    }
}

/// A photo, a text or a parameter file of a book that is a file: in the book's folder, or linked from elsewhere on this Mac (src/source-locations.ts).
public struct FileSource: Hashable, Sendable {
    public enum Kind: String, Sendable {
        case photo, markdown, file
        var folder: String { switch self { case .photo: return "photos"; case .markdown: return "texts"; case .file: return "files" } }
    }
    public let kind: Kind
    public let id: String
    /// Absolute of a linked one, else relative to the book.
    public let path: String
    public let isLinked: Bool
    public var key: String { kind.rawValue + ":" + id }
    /// With its full stop, in lower case.
    var fileExtension: String { FileName.type(path) }

    init(_ kind: Kind, _ id: String, path: String, isLinked: Bool) { (self.kind, self.id, self.path, self.isLinked) = (kind, id, path, isLinked) }
    private init?(_ kind: Kind, _ id: String, _ entry: PictureJSON) {
        guard let path = entry.string ?? entry["path"]?.string else { return nil }
        self.init(kind, id, path: path, isLinked: entry["linked"] == .bool(true))
    }

    /// Those of a book, by key in order.
    public static func all(project: Data?, photos: Data) -> [FileSource] {
        let project = project.flatMap { try? PictureJSON(parsing: $0) }
        let groups: [(Kind, PictureJSON?)] = [(.photo, try? PictureJSON(parsing: photos)), (.markdown, project?["texts"]), (.file, project?["files"])]
        return groups.flatMap { kind, entries in (entries?.object ?? [:]).compactMap { FileSource(kind, $0.key, $0.value) } }.sorted { $0.key < $1.key }
    }

    /// The file, if it is there and allowed to the book in `folder` on this Mac. Throws why not, in words. Blocks.
    public func original(in folder: URL, approvals: Data?) throws -> URL {
        switch find(in: folder.realPath?.path ?? folder.path, SourceApprovals(approvals)) {
        case .success(let found): return found.file
        case .failure(let problem): throw SourceProblem(problem.text)
        }
    }

    struct Found: Equatable, Sendable {
        let file: URL
        let stamp: String
        let modified: Date
        /// In nanoseconds; 0 where the volume does not say.
        let created: Int64
    }

    /// The file and its state, without reading it: `originalPath` and `observeFile` of desktop/providers/files.ts, with their words. A place outside the
    /// book that is not approved is not looked at.
    func find(in folder: String, _ approvals: SourceApprovals) -> Result<Found, PictureProblem> {
        func failure(_ state: PictureUnavailable, _ text: String) -> Result<Found, PictureProblem> { .failure(PictureProblem(state: state, text: text)) }
        func unreadable(_ text: String) -> Result<Found, PictureProblem> { failure(.unreadable, "Original unavailable: " + text) }
        func failed() -> Result<Found, PictureProblem> {
            switch errno {
            case ENOENT, ENOTDIR: return failure(.missing, (isLinked ? "Original missing: " : "Missing book file: ") + path)
            case EACCES, EPERM: return failure(.denied, "Access denied")
            default: return unreadable(String(cString: strerror(errno)))
            }
        }
        let place: String, root = folder + "/" + kind.folder + "/"
        if isLinked {
            guard approvals.allows(self) else { return failure(.unapproved, "Locate this original to approve access on this Mac.") }
            guard path.hasPrefix("/") else { return unreadable("Linked sources must name an absolute file path.") }
            place = path
        } else {
            place = folder + "/" + path
            // As written: `photos/../elsewhere` is nowhere to look.
            var parts: [Substring] = []
            for part in path.split(separator: "/") where part != "." { if part == ".." { _ = parts.popLast() } else { parts.append(part) } }
            guard !path.hasPrefix("/"), parts.count > 1, parts[0] == kind.folder, !path.hasPrefix("..") else {
                return unreadable("Source must be inside " + kind.folder + "/.")
            }
        }
        guard let real = realpath(place, nil) else { return failed() }
        defer { free(real) }
        let actual = String(cString: real)
        if isLinked {
            guard actual.utf8.elementsEqual(path.utf8) else { return failure(.unapproved, "The linked target changed. Locate this original again.") }
            guard !actual.hasPrefix(folder + "/") else { return unreadable("A linked source must be outside the book. Use Copy into Book for internal files.") }
        } else {
            guard actual.hasPrefix(root) else { return unreadable("Source points outside " + kind.folder + "/.") }
        }
        let file = URL(fileURLWithPath: actual, isDirectory: false)
        guard let stamp = FileStamp(file) else { return failed() }
        if kind == .markdown, fileExtension != ".md" { return unreadable("Expected a Markdown (.md) file.") }
        // A photo in the book was checked when it was imported.
        let maximum = kind == .photo && !isLinked ? nil : kind.maximumMegabytes
        guard stamp.isFile, maximum.map({ stamp.size <= Int64($0) << 20 }) ?? true else {
            return unreadable("Expected a regular file" + (maximum.map { " up to \($0) MB" } ?? "") + ".")
        }
        return .success(Found(file: file, stamp: stamp.text, modified: Date(timeIntervalSince1970: Double(stamp.modified) / 1e9), created: stamp.created))
    }
}

extension FileSource {
    /// Whether it is on a disk or server that is not connected now. A folder can be left in `volumes` without one.
    func isOnAbsentVolume(volumes: String = "/Volumes") -> Bool {
        guard isLinked, path.hasPrefix(volumes + "/"), let name = path.dropFirst(volumes.count + 1).split(separator: "/").first else { return false }
        var (own, around) = (stat(), stat())
        guard stat(volumes + "/" + name, &own) == 0, stat(volumes, &around) == 0 else { return true }
        return own.st_dev == around.st_dev
    }

    /// Where a linked file went that is not at its path any more: another name in the same folder, as apps give a note's file when its title changes, or a name that differs only in case, which a volume
    /// may still find at the old path (desktop/renamed-originals.ts). It is known by its inode, which `stamp`, as it was last read, begins with. Some volumes give the number of a file
    /// that is gone to a new one: so it must have been created when that one was, or, where that is not known (`created` is 0), have its size and date. nil if there is none, or several.
    func renamed(_ stamp: String, created: Int64) -> String? {
        let known = stamp.split(separator: ":")
        guard isLinked, known.count == 4, let inode = UInt64(known[0]), inode != 0, let size = Int64(known[1]), let modified = Int64(known[2]) else { return nil }
        func info(_ path: String) -> stat? {
            var info = stat()
            return lstat(path, &info) == 0 ? info : nil
        }
        func isFile(_ info: stat?) -> Bool {
            guard let info, info.st_mode & S_IFMT == S_IFREG, info.st_ino == inode else { return false }
            let own = FileStamp(info)
            return created > 0 ? own.created == created : own.size == size && own.modified == modified
        }
        if let actual = URL(fileURLWithPath: path).realPath?.path {
            func folded(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }
            return !actual.utf8.elementsEqual(path.utf8) && folded(actual) == folded(path) && isFile(info(actual)) ? actual : nil
        }
        let folder = (path as NSString).deletingLastPathComponent
        // Inodes are numbered by volume.
        var place = stat()
        guard stat(folder, &place) == 0 else { return nil }
        let found = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map { (folder == "/" ? "" : folder) + "/" + $0 }.filter { path in
            guard FileName.type(path) == fileExtension, let own = info(path) else { return false }
            return isFile(own) && own.st_dev == place.st_dev
        }
        return found.count == 1 ? URL(fileURLWithPath: found[0]).realPath?.path : nil
    }
}

/// Says that something in one of these folders may have changed. A folder, and not the file, survives that the file is replaced.
final class FolderWatch: @unchecked Sendable {
    let folders: Set<String>
    #if os(macOS)
    private let queue = DispatchQueue(label: "imageflow.pictures.folders")
    private var stream: FSEventStreamRef?
    #endif

    init(_ folders: Set<String>, latency: TimeInterval, changed: @escaping @Sendable () -> Void) {
        self.folders = folders
        #if os(macOS)
        guard !folders.isEmpty else { return }
        final class Callback { let run: () -> Void; init(_ run: @escaping () -> Void) { self.run = run } }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passRetained(Callback(changed)).toOpaque(), retain: nil,
                                           release: { Unmanaged<Callback>.fromOpaque($0!).release() }, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in Unmanaged<Callback>.fromOpaque(info!).takeUnretainedValue().run() }, &context,
                                     folders.sorted() as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        #endif
    }
    deinit {
        #if os(macOS)
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        #endif
    }

    /// Whether the system tells of every change there: not of one that another Mac makes on a server.
    static func hears(of folder: String) -> Bool {
        #if os(macOS)
        var info = statfs()
        return statfs(folder, &info) == 0 && info.f_flags & UInt32(MNT_LOCAL) != 0
        #else
        return false
        #endif
    }
}
