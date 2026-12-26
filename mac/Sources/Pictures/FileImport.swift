import Foundation

/// Files that were chosen for a book, looked at before anything is changed (`importIntoProject` of desktop/project.ts): which it can take, which it has, and what
/// each becomes in it.
public struct FileImport: Equatable, Sendable {
    public struct File: Equatable, Sendable {
        public let kind: FileSource.Kind
        /// New: the name of a copy has it.
        public let id: String
        /// Where the file is, without links on the way.
        public let original: String
        /// As the book says where it is: in its folder, or `original`.
        public let path: String
        public let isLinked: Bool
        public let title: String
        /// The syntax of a text beyond Markdown, of the app whose folder it is in.
        public let dialect: String?
        /// As approvals name it.
        public var key: String { kind.rawValue + ":" + id }
    }
    /// What the book can take, in the order it was chosen.
    public private(set) var files: [File] = []
    /// What it has, what is of no type that it takes, and what cannot be read.
    public private(set) var existing = 0, skipped = 0, failed = 0
    /// The source that each file is or becomes in the book, by the path it was given or found under; none for one that cannot be taken.
    public private(set) var ids: [String: String] = [:]
    /// The same in the order the files were found, each once.
    public private(set) var taken: [Taken] = []
    public struct Taken: Equatable, Sendable { public let kind: FileSource.Kind, id: String }

    /// The extensions of the photos this app reads.
    public static let photoTypes: Set<String> = [".jpg", ".jpeg", ".png", ".webp", ".avif", ".heic", ".heif"]

    /// The extension of a file as the types here have it.
    public static func type(of path: String) -> String { FileName.type(path) }

    /// `paths` are files, and folders with whatever is in them. `links`: they stay where they are, unless they are in the book. `isExplicit`: the user said so for these
    /// alone, so that a photo the book has linked may be copied as well, and the other way round. `accept` are the types of the template's file parameters.
    /// `kind`: what all of them are to be, whatever else their types might be.
    static func looking(at paths: [String], as wanted: FileSource.Kind? = nil, links: Bool, isExplicit: Bool, accept: [String], sources: [FileSource], in folder: String, _ store: PicturePreviewStore) async -> FileImport {
        let work = PictureWorkQueue(atOnce: 4)
        let all = (try? await work.run { walk(paths) }) ?? []
        // The preview of a photo is made of the bytes that are looked at anyway.
        let looked = await withTaskGroup(of: (Int, Looked).self) { group in
            for (at, path) in all.enumerated() { group.addTask { (at, (try? await work.run { look(at: path, wanted, accept, store) }) ?? .failed) } }
            return await group.reduce(into: [Looked](repeating: .failed, count: all.count)) { $0[$1.0] = $1.1 }
        }
        return (try? await work.run {
            var own = FileImport(), held = Held(sources, folder)
            for (path, one) in zip(all, looked) {
                guard case .usable(let kind, let size, let digest) = one, let original = URL(fileURLWithPath: path).realPath?.path else {
                    if case .skipped = one { own.skipped += 1 } else { own.failed += 1 }
                    continue
                }
                let isOutside = !original.hasPrefix(folder + "/"), isLinked = links && isOutside
                if let known = held.id(kind, path, original, size: size, digest: digest, linked: isExplicit && !path.hasPrefix(folder + "/") ? links : nil) {
                    own.existing += 1
                    own.ids[path] = known
                    if !own.taken.contains(where: { $0.id == known }) { own.taken.append(Taken(kind: kind, id: known)) }
                    continue
                }
                let id = kind.prefix + UUID().uuidString.lowercased().prefix(12), name = FileName.last(path)
                let file = File(kind: kind, id: id, original: original, path: isLinked ? original : kind.folder + "/" + id + "-" + FileName.stored(name), isLinked: isLinked,
                                title: FileName.stem(name), dialect: kind == .markdown && isOutside ? dialect(of: original) : nil)
                own.files.append(file)
                own.ids[path] = id
                own.taken.append(Taken(kind: kind, id: id))
                held.add(file, copiedFrom: original)
            }
            return own
        }) ?? FileImport()
    }

    /// The files, each once. Of a folder all in it, by name, but for hidden ones and for a Photos library: the pictures in one are small copies that Photos keeps for
    /// itself.
    static func walk(_ paths: [String]) -> [String] {
        var files: [String] = [], seen: Set<String> = []
        func add(_ path: String) { if seen.insert(path).inserted { files.append(path) } }
        func open(_ folder: String) {
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) where !name.hasPrefix(".") {
                let path = folder + "/" + name
                var info = stat()
                guard lstat(path, &info) == 0 else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFDIR: if !name.lowercased().hasSuffix(".photoslibrary") { open(path) }
                case S_IFREG: add(path)
                default: break
                }
            }
        }
        for path in paths {
            var info = stat()
            if stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR { open(path) } else { add(path) }
        }
        return files
    }

    private enum Looked: Sendable {
        case skipped, failed
        /// `digest` of a photo, which had to be read.
        case usable(FileSource.Kind, size: Int64, digest: String?)
    }
    private static func look(at path: String, _ wanted: FileSource.Kind?, _ accept: [String], _ store: PicturePreviewStore) -> Looked {
        let file = URL(fileURLWithPath: path), type = FileName.type(path)
        guard let info = FileStamp(file) else { return .failed }
        var kind: FileSource.Kind? = photoTypes.contains(type) ? .photo : type == ".md" ? .markdown : accept.contains(type) ? .file : nil
        if let wanted, kind != wanted { kind = wanted == .file && accept.contains(type) ? .file : nil }
        guard info.isFile, let kind else { return .skipped }
        guard info.size <= Int64(kind.maximumMegabytes) << 20, access(path, R_OK) == 0 else { return .failed }
        guard kind == .photo else { return .usable(kind, size: info.size, digest: nil) }
        guard let contents = try? PhotoFile.read(file, into: store), contents.isWhole else { return .failed }
        return .usable(kind, size: info.size, digest: contents.digest)
    }

    /// What the book has. The same photo is one with the same bytes; a text or another file is one that the user writes, so it is the same only as the book's own copy
    /// of a file of that name.
    private struct Held {
        private struct One { let id: String, kind: FileSource.Kind, path: String, isLinked: Bool }
        private var all: [One]
        private var digests: [String: String?] = [:]
        init(_ sources: [FileSource], _ folder: String) { all = sources.map { One(id: $0.id, kind: $0.kind, path: $0.isLinked ? $0.path : folder + "/" + $0.path, isLinked: $0.isLinked) } }
        /// One that comes twice in an import is there the second time; until the copies are made, its bytes are at the original.
        mutating func add(_ file: File, copiedFrom original: String) {
            all.append(One(id: file.id, kind: file.kind, path: original, isLinked: file.isLinked))
            if !file.isLinked { names[original] = FileName.last(file.path) }
        }
        private var names: [String: String] = [:]

        /// `linked`: only such a one counts; nil for any.
        mutating func id(_ kind: FileSource.Kind, _ path: String, _ original: String, size: Int64, digest known: String?, linked: Bool?) -> String? {
            let same = all.filter { $0.kind == kind && (linked == nil || $0.isLinked == linked) }
            if let one = same.first(where: { $0.path == path || $0.path == original }) { return one.id }
            var own = known
            for one in same {
                if kind != .photo, one.isLinked || FileName.readable(names[one.path] ?? one.path) != FileName.stored(FileName.last(path)) { continue }
                guard FileStamp(URL(fileURLWithPath: one.path)).map({ $0.isFile && $0.size == size }) == true else { continue }
                if own == nil { own = digest(original) }
                if let own, digest(one.path) == own { return one.id }
            }
            return nil
        }
        private mutating func digest(_ path: String) -> String? {
            if let known = digests[path] { return known }
            let digest = (try? Data(contentsOf: URL(fileURLWithPath: path))).map(PictureHash.sha256)
            digests[path] = .some(digest)
            return digest
        }
    }

    /// That of Obsidian for a file in one of its vaults (desktop/providers/file-apps). Nothing in the folders above is listed.
    private static func dialect(of file: String) -> String? {
        var folder = (file as NSString).deletingLastPathComponent
        while true {
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: folder + "/.obsidian", isDirectory: &isFolder), isFolder.boolValue { return "obsidian" }
            let parent = (folder as NSString).deletingLastPathComponent
            if parent == folder || folder.isEmpty { return nil }
            folder = parent
        }
    }
}

/// Names of files as desktop and src have them.
enum FileName {
    static func last(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }
    /// Where its extension begins: none for a name with no other full stop than the first character.
    private static func dot(_ name: String) -> String.Index? { name.lastIndex(of: ".").flatMap { $0 == name.startIndex ? nil : $0 } }
    static func stem(_ name: String) -> String { dot(name).map { String(name[..<$0]) } ?? name }
    /// Its extension as it is written, with the full stop.
    static func dotted(_ name: String) -> String { dot(name).map { String(name[$0...]) } ?? "" }
    /// Its extension in lower case, with the full stop.
    static func type(_ path: String) -> String { let name = last(path); return dot(name).map { name[$0...].lowercased() } ?? "" }
    /// `storedFileName`: what a copy is called.
    static func stored(_ name: String) -> String {
        String(String.UnicodeScalarView(name.precomposedStringWithCanonicalMapping.unicodeScalars.map { scalar in
            if " ._-".unicodeScalars.contains(scalar) { return scalar }
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .letterNumber, .otherNumber: return scalar
            default: return "-"
            }
        }))
    }
    /// `readableFileName`: without the id that a copy has in front.
    static func readable(_ path: String) -> String { last(path).replacingOccurrences(of: "^(ph|tx|fl)-[a-f0-9-]{12}-", with: "", options: .regularExpression) }
}

extension FileSource.Kind {
    fileprivate var prefix: String { switch self { case .photo: return "ph-"; case .markdown: return "tx-"; case .file: return "fl-" } }
    /// The largest that is read from outside the book.
    var maximumMegabytes: Int { switch self { case .photo: return 50; case .markdown: return 5; case .file: return 20 } }
}
