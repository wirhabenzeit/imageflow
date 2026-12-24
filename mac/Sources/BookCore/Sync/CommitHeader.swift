/// A commit of a book (`commitHeaderSchema` of src/sync-snapshot.ts): a few hundred bytes that name what it follows and the
/// snapshot it holds, so that a history is read without its books.
public struct CommitHeader: Equatable, Sendable {
    /// Version 2 came with a prefix of its own for each book (docs/decisions/0012).
    public static let version = 2
    public let commitID: String, bookID: String
    /// None for the first commit, one for an ordinary push, every commit it replaces where it closes a fork.
    public let parents: [String]
    public let bookStateRevision: String
    /// An ISO instant.
    public let createdAt: String
    public let title: ExactString
    public let stateDigest: String
    /// Of the picture of the cover, for a library that does not have the book.
    public let coverDigest: String?

    /// A commit to store. Throws when a field is not what the format allows.
    public init(commitID: String, bookID: String, parents: [String], bookStateRevision: String, createdAt: String, title: String, stateDigest: String, coverDigest: String? = nil) throws {
        self.commitID = commitID; self.bookID = bookID; self.parents = parents; self.bookStateRevision = bookStateRevision
        self.createdAt = createdAt; self.title = ExactString(Self.shortened(title)); self.stateDigest = stateDigest; self.coverDigest = coverDigest
        _ = try SyncSchema.object(.refused, SyncSchema.commitHeader)(json)
    }
    /// A commit whose ID says all that is in it: whoever makes the same one gets the same ID, and it is one commit on the remote.
    public init(joining parents: [CommitHeader], bookStateRevision: String, title: String, stateDigest: String) throws {
        // The time and the cover of the latest: nothing here may depend on the Mac.
        func header(_ id: String) throws -> CommitHeader {
            guard let last = parents.last else { throw SyncFormatError.incomplete }
            return try CommitHeader(commitID: id, bookID: last.bookID, parents: parents.map(\.commitID), bookStateRevision: bookStateRevision, createdAt: last.createdAt, title: title,
                                    stateDigest: stateDigest, coverDigest: parents.compactMap(\.coverDigest).last)
        }
        var hex = Array(ContentDigest.of(try header(Self.unnamed).encoded()).utf8.prefix(32))
        // As a UUID of version 8, which is for hashes.
        (hex[12], hex[16]) = (UInt8(ascii: "8"), UInt8(ascii: "a"))
        let parts = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(decoding: hex[$0], as: UTF8.self) }
        self = try header(parts.joined(separator: "-"))
    }
    private static let unnamed = "00000000-0000-0000-0000-000000000000"
    private init(_ header: JObject) {
        commitID = header.string("commitId") ?? ""; bookID = header.string("bookId") ?? ""; parents = header.array("parents")?.strings ?? []
        bookStateRevision = header.string("bookStateRevision") ?? ""; createdAt = header.string("createdAt") ?? ""; title = ExactString(header.string("title") ?? "")
        stateDigest = header.string("stateDigest") ?? ""; coverDigest = header.string("coverDigest")
    }
    /// `title.slice(0, 400)`, which counts UTF-16 units. Where that would keep half of a character, this keeps none of it.
    private static func shortened(_ title: String) -> String {
        var units = 0
        return String(String.UnicodeScalarView(title.unicodeScalars.prefix { units += $0.utf16.count; return units <= 400 }))
    }

    /// `readCommitHeader`: a header as a remote stored it, or nil for one that is incomplete or no header. Throws for one a
    /// newer version wrote.
    public static func read(_ value: JSON) throws -> CommitHeader? { try SyncSchema.read(value, SyncSchema.commitHeader, version: version).map(CommitHeader.init) }
    public static func read(_ bytes: [UInt8]) throws -> CommitHeader? {
        do {
            // The Electron app cuts a title at 400 units, through an emoji if need be. A commit that is not seen would make
            // this Mac push a fork, so here half a character is replaced; the header itself is never written again.
            return try read(JSONParser.parse(bytes, replacingHalfCharacters: true))
        } catch let error as JSONError {
            // Only a field this version does not know can hold values nested so deeply.
            if error.reason == .tooDeep { throw SyncFormatError.newer }
            return nil
        }
    }

    /// The bytes to store: canonical JSON and a line end.
    public func encoded() throws -> [UInt8] { try CanonicalJSON.bytes(json) + [0x0A] }
    private var json: JSON {
        let header = JObject([("version", .number(Double(Self.version))), ("commitId", .string(commitID)), ("bookId", .string(bookID)), ("parents", .list(parents.map { .string($0) })),
                              ("bookStateRevision", .string(bookStateRevision)), ("createdAt", .string(createdAt)), ("title", .string(title.text)), ("stateDigest", .string(stateDigest))])
        header["coverDigest"] = coverDigest.map { .string($0) }
        return .object(header)
    }

    /// The commit as `CommitHistory` takes it.
    public var commit: Commit { Commit(id: ExactString(commitID), parents: parents.map(ExactString.init), createdAt: createdAt) }

    /// `deriveTips`: the commits no other names as a parent, oldest first.
    public static func tips(of headers: [CommitHeader]) -> [CommitHeader] {
        let parents = Set(headers.flatMap(\.parents))
        var latest = OrderedMap<CommitHeader>()
        for header in headers { latest[header.commitID] = header }
        return latest.entries.map(\.value).filter { !parents.contains($0.commitID) }.sorted { a, b in
            sameBytes(a.createdAt, b.createdAt) ? CommitHistory.isAfter(b.commitID, a.commitID) : CommitHistory.isAfter(b.createdAt, a.createdAt)
        }
    }
}
