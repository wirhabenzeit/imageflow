import Foundation
import ImageFlowBookCore

// TO BE JOINED with the snapshot format of mac/Sources/BookCore/Sync: this file is the only one of the target that reads or writes the JSON of
// a record (`commitHeaderSchema`, `remoteIdentitySchema` and `bookTombstoneSchema` of src/sync-snapshot.ts). `SyncRemote` needs of it:
// - `CommitRecord`: `commitID`, `bookID`, `parents`, `stateDigest`, `createdAt`, `title`, `==`, `encoded()` and `read`;
// - `RemoteIdentity` and `BookTombstone`: their fields, `encoded()` and `read`.
// Each `read` answers nil for a record that is damaged or incomplete and throws `SyncRemoteError.newerFormat` for one a newer version wrote.
// The body of a snapshot is never read here: it is bytes with a digest.

/// A commit header: `books/<bookId>/snapshots/<commitId>.json`.
public struct CommitRecord: Equatable, Sendable {
    /// Version 2 came with a prefix for each book.
    public static let version = 2
    public var commitID: String, bookID: String
    /// Empty for the first commit, one for an ordinary push, every superseded tip when a fork is closed.
    public var parents: [String]
    public var bookStateRevision: String
    /// ISO 8601 in UTC.
    public var createdAt: String
    public var title: String
    /// The snapshot: `BlobKey.content(bookID, digest:)`.
    public var stateDigest: String
    public var coverDigest: String?

    public init(commitID: String, bookID: String, parents: [String], bookStateRevision: String, createdAt: String, title: String, stateDigest: String, coverDigest: String? = nil) {
        (self.commitID, self.bookID, self.parents, self.bookStateRevision) = (commitID, bookID, parents, bookStateRevision)
        (self.createdAt, self.title, self.stateDigest, self.coverDigest) = (createdAt, title, stateDigest, coverDigest)
    }

    public static func read(_ bytes: Data) throws -> CommitRecord? {
        try RecordText.read(bytes, version: version, fields: ["commitId", "bookId", "parents", "bookStateRevision", "createdAt", "title", "stateDigest", "coverDigest"]) { record in
            guard let commitID = record.string("commitId"), RecordText.isUUID(commitID), let bookID = record.string("bookId"), RecordText.isUUID(bookID),
                  let parents = record.array("parents"), parents.items.count <= 16, parents.strings.count == parents.items.count, parents.strings.allSatisfy(RecordText.isUUID),
                  let revision = record.string("bookStateRevision"), SyncDigest.isValid(revision), let createdAt = record.string("createdAt"), RecordText.isTime(createdAt),
                  let title = record.string("title"), title.utf16.count <= 400, let state = record.string("stateDigest"), SyncDigest.isValid(state) else { return nil }
            let cover = record.string("coverDigest")
            if record.has("coverDigest"), !(cover.map(SyncDigest.isValid) ?? false) { return nil }
            return CommitRecord(commitID: commitID, bookID: bookID, parents: parents.strings, bookStateRevision: revision, createdAt: createdAt, title: title, stateDigest: state, coverDigest: cover)
        }
    }
    /// The bytes as TypeScript stores them. Throws for a commit that `read` would not take back.
    public func encoded() throws -> Data {
        // In the order of the keys, as canonical JSON has them.
        let bytes = RecordText.write([("bookId", .string(bookID)), ("bookStateRevision", .string(bookStateRevision)), ("commitId", .string(commitID))]
            + (coverDigest.map { [("coverDigest", .string($0))] } ?? [])
            + [("createdAt", .string(createdAt)), ("parents", .list(parents.map { .string($0) })), ("stateDigest", .string(stateDigest)), ("title", .string(title)), ("version", .number(Double(Self.version)))])
        guard try Self.read(bytes) == self else { throw SyncRemoteError.invalidCommit }
        return bytes
    }

    /// The commits that no other names as a parent, oldest first, then by ID.
    public static func tips(of commits: [CommitRecord]) -> [CommitRecord] {
        let parents = Set(commits.flatMap(\.parents))
        return Dictionary(commits.map { ($0.commitID, $0) }, uniquingKeysWith: { _, last in last }).values.filter { !parents.contains($0.commitID) }
            .sorted { RecordText.precedes(($0.createdAt, $0.commitID), ($1.createdAt, $1.commitID)) }
    }
}

/// `remote.json`: a UUID written at first use, so a book that meets another remote is asked about instead of forking.
struct RemoteIdentity: Equatable {
    let remoteID: String
    static func read(_ bytes: Data) throws -> RemoteIdentity? {
        try RecordText.read(bytes, version: 1, fields: ["remoteId"]) { record in
            record.string("remoteId").flatMap { RecordText.isUUID($0) ? RemoteIdentity(remoteID: $0) : nil }
        }
    }
    func encoded() -> Data { RecordText.write([("remoteId", .string(remoteID)), ("version", .number(1))]) }
}

/// What is left of a book deleted from sync: `books/<bookId>/deleted.json`, and the same record as its marker `deleted/<bookId>.json`.
public struct BookTombstone: Equatable, Sendable {
    public let bookID: String
    /// ISO 8601 in UTC.
    public let deletedAt: String

    static func read(_ bytes: Data) throws -> BookTombstone? {
        try RecordText.read(bytes, version: 1, fields: ["bookId", "deletedAt"]) { record in
            guard let bookID = record.string("bookId"), RecordText.isUUID(bookID), let deletedAt = record.string("deletedAt"), RecordText.isTime(deletedAt) else { return nil }
            return BookTombstone(bookID: bookID, deletedAt: deletedAt)
        }
    }
    func encoded() -> Data { RecordText.write([("bookId", .string(bookID)), ("deletedAt", .string(deletedAt)), ("version", .number(1))]) }
}

enum RecordText {
    /// `readCommitHeader` and `reader` of src/sync-snapshot.ts. A record of a higher version, or whole and with fields this version does not
    /// know, is a newer version's: skipping it would hide commits and make this app push a fork.
    static func read<Record>(_ bytes: Data, version: Int, fields: Set<String>, _ parse: (JObject) -> Record?) throws -> Record? {
        guard let object = json(bytes)?.object, let found = object.number("version") else { return nil }
        if found > Double(version) { throw SyncRemoteError.newerFormat }
        guard found == Double(version), let record = parse(object) else { return nil }
        if object.keys.contains(where: { $0 != "version" && !fields.contains($0) }) { throw SyncRemoteError.newerFormat }
        return record
    }
    /// nil for what is not whole JSON.
    private static func json(_ bytes: Data) -> JSON? {
        do { return try JSONParser.parse(bytes) } catch let error as JSONError where error.reason == .halfCharacter {
            // TypeScript cuts a title after 400 code units, perhaps in the middle of an emoji, and then writes half of it ("\ud83d"). Taken for damage,
            // that commit would be hidden.
            return try? JSONParser.parse(replacingHalfCharacters(in: Array(bytes)))
        } catch { return nil }
    }
    /// With U+FFFD for each `\uD800`…`\uDFFF` that is not one of a pair.
    private static func replacingHalfCharacters(in bytes: [UInt8]) -> [UInt8] {
        func unit(at: Int) -> UInt32? {
            guard at + 6 <= bytes.count, bytes[at] == UInt8(ascii: "\\"), bytes[at + 1] == UInt8(ascii: "u") else { return nil }
            return UInt32(String(decoding: bytes[(at + 2)..<(at + 6)], as: UTF8.self), radix: 16)
        }
        var out: [UInt8] = [], at = 0
        while at < bytes.count {
            guard bytes[at] == UInt8(ascii: "\\") else { out.append(bytes[at]); at += 1; continue }
            var length = 2
            if let first = unit(at: at) {
                length = 6
                if (0xD800...0xDBFF).contains(first), let second = unit(at: at + 6), (0xDC00...0xDFFF).contains(second) { length = 12 }
                else if (0xD800...0xDFFF).contains(first) { out += Array("\\ufffd".utf8); at += 6; continue }
            }
            out += bytes[at..<min(at + length, bytes.count)]
            at += length
        }
        return out
    }
    /// Canonical JSON and a line end. The fields come in the order of their keys.
    static func write(_ fields: [(String, JSON)]) -> Data { Data(JSONText.compact(Value(.record(fields))) + [0x0A]) }

    /// `z.uuid()`: with a version and variant, or all zeros or `f`.
    static func isUUID(_ text: String) -> Bool {
        guard RemoteKey.isID(text) else { return false }
        if text == "00000000-0000-0000-0000-000000000000" || text == "ffffffff-ffff-ffff-ffff-ffffffffffff" { return true }
        let bytes = Array(text.utf8)
        return (UInt8(ascii: "1")...UInt8(ascii: "8")).contains(bytes[14]) && "89abAB".utf8.contains(bytes[19])
    }
    /// `z.iso.datetime()`: a day there is, seconds, perhaps a fraction, and `Z`.
    static func isTime(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count >= 20, bytes.last == UInt8(ascii: "Z") else { return false }
        func number(_ range: Range<Int>) -> Int? {
            bytes[range].reduce(0) { value, byte in value.flatMap { (0x30...0x39).contains(byte) ? $0 * 10 + Int(byte - 0x30) : nil } }
        }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10), let hour = number(11..<13), let minute = number(14..<16), let second = number(17..<19),
              zip([4, 7, 10, 13, 16], "--T::".utf8).allSatisfy({ bytes[$0] == $1 }), (1...12).contains(month), hour < 24, minute < 60, second < 60 else { return false }
        let isLeap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        guard (1...[31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]).contains(day) else { return false }
        let fraction = bytes[19..<(bytes.count - 1)]
        return fraction.isEmpty || (fraction.count > 1 && fraction.first == UInt8(ascii: ".") && fraction.dropFirst().allSatisfy { (0x30...0x39).contains($0) })
    }
    /// `toISOString`.
    static func time(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
    /// By time, then by ID, as `localeCompare` has these: without regard to case, and then lower case first.
    static func precedes(_ a: (time: String, id: String), _ b: (time: String, id: String)) -> Bool {
        if a.time != b.time { return a.time < b.time }
        let (x, y) = (a.id.lowercased(), b.id.lowercased())
        return x == y ? a.id > b.id : x < y
    }
}
