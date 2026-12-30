/// A commit of a book: a few hundred bytes that name what it follows and the snapshot it holds, so that a history is read without its books. One of version 3 holds a book of the newest format
/// (docs/decisions/0020-sync-format-3.md, section 2), one of version 2 a book of formats 1 to 7, as ImageFlow 1.1 has it.
public struct CommitHeader: Equatable, Sendable {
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
    /// The `schemaVersion` of the book; nil in version 2.
    public let bookFormat: Int?
    var version: SyncVersion { bookFormat == nil ? .two : .three }

    /// A commit to store, of version 3 if it has a `bookFormat` (`StateBlob.bookFormat`). Throws when a field is not what the format allows.
    public init(commitID: String, bookID: String, parents: [String], bookStateRevision: String, createdAt: String, title: String, stateDigest: String, coverDigest: String? = nil,
                bookFormat: Int? = nil) throws {
        self.commitID = commitID; self.bookID = bookID; self.parents = parents; self.bookStateRevision = bookStateRevision
        self.createdAt = createdAt; self.stateDigest = stateDigest; self.coverDigest = coverDigest; self.bookFormat = bookFormat
        self.title = ExactString(bookFormat == nil ? Self.shortened(title) : String(String.UnicodeScalarView(title.unicodeScalars.prefix(400))))
        _ = try SyncSchema.object(.refused, SyncSchema.commitHeader(version))(json)
    }
    /// A commit whose ID says all that is in it: whoever makes the same one gets the same ID, and it is one commit on the remote.
    public init(joining parents: [CommitHeader], bookStateRevision: String, title: String, stateDigest: String, bookFormat: Int? = nil) throws {
        // The time and the cover of the latest: nothing here may depend on the Mac.
        func header(_ id: String) throws -> CommitHeader {
            guard let last = parents.last else { throw SyncFormatError.incomplete }
            return try CommitHeader(commitID: id, bookID: last.bookID, parents: parents.map(\.commitID), bookStateRevision: bookStateRevision,
                                    createdAt: bookFormat == nil ? last.createdAt : Self.toMilliseconds(last.createdAt), title: title,
                                    stateDigest: stateDigest, coverDigest: parents.compactMap(\.coverDigest).last, bookFormat: bookFormat)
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
        stateDigest = header.string("stateDigest") ?? ""; coverDigest = header.string("coverDigest"); bookFormat = header.number("bookFormat").map { Int($0) }
    }
    /// An ISO instant as version 3 has them. One of version 2 may have any fraction of a second.
    private static func toMilliseconds(_ instant: String) -> String {
        let fraction = instant.utf8.dropFirst(20).prefix { $0 != UInt8(ascii: "Z") }.prefix(3)
        return String(instant.prefix(19)) + "." + String(decoding: Array(fraction) + Array(repeating: UInt8(ascii: "0"), count: 3 - fraction.count), as: UTF8.self) + "Z"
    }
    /// Of version 2: `title.slice(0, 400)`, which counts UTF-16 units. Where that would keep half of a character, this keeps none of it.
    private static func shortened(_ title: String) -> String {
        var units = 0
        return String(String.UnicodeScalarView(title.unicodeScalars.prefix { units += $0.utf16.count; return units <= 400 }))
    }

    /// A header as a remote stored it, or nil for one that is incomplete or no header. Throws for one a newer version wrote.
    static func read(_ value: JSON) throws -> CommitHeader? {
        let version = value.object?.number("version").map { $0 < 3 } ?? true ? SyncVersion.two : .three
        guard let header = try SyncSchema.read(value, SyncSchema.commitHeader(version), version: version.rawValue) else { return nil }
        if BookSchema.isFormat(header["bookFormat"], newerThan: BookSchema.newestFormat) { throw SyncFormatError.newer }
        return CommitHeader(header)
    }
    public static func read(_ bytes: [UInt8]) throws -> CommitHeader? {
        do {
            // In version 2 the Electron app cuts a title at 400 units, through an emoji if need be. A commit that is not seen would make
            // this Mac push a fork, so here half a character is replaced; the header itself is never written again.
            let value = try JSONParser.parse(bytes, replacingHalfCharacters: true)
            // A value of version 3 is stored in one way only.
            if value.object?.number("version") == 3, (try? CanonicalJSON.bytes(value) + [0x0A]) != bytes { return nil }
            return try read(value)
        } catch let error as JSONError {
            // Only a field this version does not know can hold values nested so deeply.
            if error.reason == .tooDeep { throw SyncFormatError.newer }
            return nil
        }
    }

    /// The bytes to store: canonical JSON and a line end.
    public func encoded() throws -> [UInt8] { try CanonicalJSON.bytes(json) + [0x0A] }
    private var json: JSON {
        let header = JObject([("version", .number(Double(version.rawValue))), ("commitId", .string(commitID)), ("bookId", .string(bookID)), ("parents", .list(parents.map { .string($0) })),
                              ("bookStateRevision", .string(bookStateRevision)), ("createdAt", .string(createdAt)), ("title", .string(title.text)), ("stateDigest", .string(stateDigest))])
        header["coverDigest"] = coverDigest.map { .string($0) }
        header["bookFormat"] = bookFormat.map { .number(Double($0)) }
        return .object(header)
    }

    /// The commit as `CommitHistory` takes it.
    public var commit: Commit { Commit(id: ExactString(commitID), parents: parents.map(ExactString.init), createdAt: createdAt) }

    /// The commits no other names as a parent, oldest first. This is also the order of the parents of a joined commit.
    public static func tips(of headers: [CommitHeader]) -> [CommitHeader] {
        let parents = Set(headers.flatMap(\.parents))
        var latest = OrderedMap<CommitHeader>()
        for header in headers { latest[header.commitID] = header }
        return latest.entries.map(\.value).filter { !parents.contains($0.commitID) }.sorted { a, b in
            sameBytes(a.createdAt, b.createdAt) ? CommitHistory.isAfter(b.commitID, a.commitID) : CommitHistory.isAfter(b.createdAt, a.createdAt)
        }
    }
}
