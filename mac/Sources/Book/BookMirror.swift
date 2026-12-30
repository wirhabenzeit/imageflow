import Foundation

/// What was just read of a linked text or parameter file.
public struct MirrorReading: Sendable {
    /// `markdown:<id>` or `file:<id>`.
    public let key: String
    /// Where the original is, for its extension.
    public let path: String
    public let contents: Data
    public init(key: String, path: String, contents: Data) { (self.key, self.path, self.contents) = (key, path, contents) }
}

/// A copy that another Mac has sent.
public struct MirrorCopy: Sendable {
    public let key: String
    /// Its entry in the index, as that Mac wrote it: what a newer version adds to it stays.
    public let entry: Data
    public let contents: Data
    /// What the copy here holds in whose place it is to come, as SHA-256; nil when there is none.
    public let replacing: String?
    public init(key: String, entry: Data, contents: Data, replacing: String? = nil) { (self.key, self.entry, self.contents, self.replacing) = (key, entry, contents, replacing) }
}

/// The copies a book keeps of its linked texts and parameter files, for a Mac without the originals (docs/decisions/0015): `mirror/texts/<id>.md`,
/// `mirror/files/<id><ext>` and the index `mirror.json`. The rules and the bytes are those of src/mirror.ts and desktop/mirror.ts. Like
/// `assets-meta.json` they are derived: no document of the book, no edit and no step of Undo.
public enum BookMirror {
    static let index = "mirror.json", folder = "mirror", version = 1
    private static let maximumIndexSize = 4 << 20, maximumSize = 20 << 20

    private struct Entry {
        let digest: String, ext: String, observed: String, json: Data
        init(digest: String, ext: String, observed: String, json: Data) { (self.digest, self.ext, self.observed, self.json) = (digest, ext, observed, json) }
        /// nil for one that is not valid.
        init?(_ json: Data) {
            guard let entry = JSONObject(json), let digest = entry.string("digest"), matches(digest, "^[a-f0-9]{64}$"), let ext = entry.string("ext"), isExtension(ext),
                  let observed = entry.string("observed") else { return nil }
            self.init(digest: digest, ext: ext, observed: observed, json: json)
        }
    }
    private struct Index {
        var members: [String: Data] = [:], entries: [String: Entry] = [:]
        /// Another version wrote it. It is never written over.
        var isForeign = false

        /// One that is damaged counts as empty.
        init(_ file: Data?) {
            guard let root = file.flatMap(JSONObject.init), let version = root.number("version") else { return }
            if version != Double(BookMirror.version) { isForeign = true; return }
            guard let sources = root.object("sources") else { return }
            var found: [String: Entry] = [:]
            for (key, json) in sources.values {
                guard let entry = Entry(json) else { return }
                found[key] = entry
            }
            (members, entries) = (root.values, found)
        }
        var file: Data {
            var all = members
            all["sources"] = PictureFactsFile.object(entries.mapValues(\.json))
            all["version"] = Data("\(BookMirror.version)".utf8)
            return JSONObject.indented(PictureFactsFile.object(all)) + Data("\n".utf8)
        }
    }
    private static func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) == text.startIndex..<text.endIndex }
    private static func isExtension(_ text: String) -> Bool { text.isEmpty || matches(text, #"^\.[a-z0-9]{1,10}$"#) }

    /// `mirrorExtension`: that of a text is always Markdown. nil for one that is no plain one.
    private static func fileExtension(_ key: String, _ path: String) -> String? {
        if key.hasPrefix("markdown:") { return ".md" }
        let name = path.split(separator: "/", omittingEmptySubsequences: false).last ?? ""
        guard let dot = name.lastIndex(of: "."), dot > name.startIndex else { return "" }
        let ext = name[dot...].lowercased()
        return isExtension(ext) ? ext : nil
    }
    /// `mirrorPath`: nil for an id that is no plain name of a file.
    private static func path(_ key: String, _ ext: String) -> String? {
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0] == "markdown" || parts[0] == "file", matches(parts[1], "^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$"), !parts[1].hasSuffix("."), isExtension(ext) else { return nil }
        return folder + "/" + (parts[0] == "markdown" ? "texts" : "files") + "/" + parts[1] + ext
    }

    /// Its folders are the book's own: one that is a link leads out of the book.
    private static func hasOwnFolder(_ book: String, _ path: String, making: Bool = false) -> Bool {
        BookPath.folders(of: path).allSatisfy { part in
            let folder = book + "/" + part
            if making, mkdir(folder, 0o755) != 0, errno != EEXIST { return false }
            return (try? BookFiles.infoIfPresent(folder)).flatMap { $0 }.map(BookFiles.isDirectory) ?? false
        }
    }
    private static func readIndex(_ book: String) throws -> Index {
        do { return Index(try BookFiles.read(book + "/" + index, maximum: maximumIndexSize)) } catch where BookFiles.isMissing(error) { return Index(nil) }
        catch where (error as NSError).domain == NSPOSIXErrorDomain && (error as NSError).code == Int(EFBIG) { return Index(nil) }
    }

    /// The copy of a source, if its bytes are the ones the index names, and when they were read from the original.
    public static func copy(of key: String, in book: URL) -> (contents: Data, observed: String)? {
        guard let entry = try? readIndex(book.path).entries[key], let path = path(key, entry.ext), hasOwnFolder(book.path, path),
              let contents = try? BookFiles.read(book.path + "/" + path, maximum: maximumSize), BookFiles.digest(contents) == entry.digest else { return nil }
        return (contents, entry.observed)
    }

    /// What the copies hold, as SHA-256 by key, which is what each original held when it was last read on any Mac.
    public static func digests(in book: URL) -> [String: String] { ((try? readIndex(book.path))?.entries ?? [:]).mapValues(\.digest) }

    /// The keys of the texts and parameter files that a `project.json` links.
    static func linked(in project: Data) -> Set<String> {
        guard let root = JSONObject(project) else { return [] }
        return Set([("texts", "markdown:"), ("files", "file:")].flatMap { section, kind -> [String] in
            guard let all = root.object(section) else { return [] }
            return all.members.compactMap { member in all.object(member.key).map { $0.isTrue("linked") || $0.object("linked") != nil } == true ? kind + member.key : nil }
        })
    }

    enum Moment: CaseIterable, Sendable { case replaced, indexed }
    /// For tests, which cut `take` off there.
    @TaskLocal static var probe: @Sendable (Moment) throws -> Void = { _ in }

    /// Puts copies of another Mac in the place of those here, and answers with the keys of those that are others now. Whether one is to be taken was decided before: here only one stays
    /// that has become another since.
    ///
    /// Each file goes before its entry in the index, as in `write`: cut off in between, the index names other bytes than there are, and `copy` finds none. No reader ever gets one for the
    /// other. The next sync finds that there is none, and takes it again.
    static func take(_ copies: [MirrorCopy], in book: String) throws -> Set<String> {
        guard !(try readIndex(book).isForeign) else { return [] }
        var taken: Set<String> = []
        for copy in copies {
            guard let entry = Entry(copy.entry), let path = path(copy.key, entry.ext), copy.contents.count <= maximumSize, BookFiles.digest(copy.contents) == entry.digest else { continue }
            var index = try readIndex(book)
            let before = index.entries[copy.key], target = book + "/" + path
            guard Self.copy(of: copy.key, in: URL(fileURLWithPath: book)).map({ BookFiles.digest($0.contents) }) == copy.replacing, hasOwnFolder(book, path, making: true) else { continue }
            try BookFiles.replace(target, with: copy.contents, staged: (target as NSString).deletingLastPathComponent + "/" + BookPath.staging(), mode: 0o644)
            try probe(.replaced)
            index.entries[copy.key] = entry
            try BookFiles.replace(book + "/" + Self.index, with: index.file, staged: book + "/" + BookPath.staging(), mode: 0o644)
            try probe(.indexed)
            if let before, before.ext != entry.ext, let old = Self.path(copy.key, before.ext), hasOwnFolder(book, old) { BookFiles.remove(book + "/" + old) }
            taken.insert(copy.key)
        }
        return taken
    }

    /// The same for a folder that is to become a book, and that nothing else has yet.
    public static func put(_ copies: [MirrorCopy], in folder: URL) throws { _ = try take(copies, in: folder.path) }

    /// Brings the copies up to date with what was read, and drops those of sources that are not among `linked`. One that is linked and was not read keeps
    /// its copy, which stands in for it. False when all was as it should be.
    static func write(_ readings: [MirrorReading], linked: Set<String>, in book: String, now: Date = Date()) throws -> Bool {
        var index = try readIndex(book)
        guard !index.isForeign else { return false }
        var isChanged = false
        for (key, entry) in index.entries where !linked.contains(key) {
            if let path = path(key, entry.ext), hasOwnFolder(book, path) { BookFiles.remove(book + "/" + path) }
            index.entries[key] = nil
            isChanged = true
        }
        for reading in readings where linked.contains(reading.key) {
            guard let ext = fileExtension(reading.key, reading.path), let path = path(reading.key, ext), reading.contents.count <= maximumSize else { continue }
            let digest = BookFiles.digest(reading.contents), before = index.entries[reading.key], target = book + "/" + path
            // The file is checked when it is read, not whenever a book is opened.
            if let before, before.digest == digest, before.ext == ext, hasOwnFolder(book, path), try BookFiles.infoIfPresent(target).map(BookFiles.isRegular) == true { continue }
            guard hasOwnFolder(book, path, making: true) else { continue }
            try BookFiles.replace(target, with: reading.contents, staged: (target as NSString).deletingLastPathComponent + "/" + BookPath.staging(), mode: 0o644)
            if let before, before.ext != ext, let old = Self.path(reading.key, before.ext) { BookFiles.remove(book + "/" + old) }
            let observed = PictureFactsFile.instant(now)
            let json = PictureFactsFile.object(["digest": JSONObject.quoted(digest), "ext": JSONObject.quoted(ext), "observed": JSONObject.quoted(observed)])
            index.entries[reading.key] = Entry(digest: digest, ext: ext, observed: observed, json: json)
            isChanged = true
        }
        if isChanged { try BookFiles.replace(book + "/" + Self.index, with: index.file, staged: book + "/" + BookPath.staging(), mode: 0o644) }
        return isChanged
    }
}
