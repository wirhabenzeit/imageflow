import Foundation

/// `remote.json`: which remote this is, so that a book that meets another one is asked about.
public struct RemoteIdentity: Equatable, Sendable {
    public let remoteID: String
    public init(remoteID: String) { self.remoteID = remoteID }
    /// Nil for one that is missing or incomplete. Throws for a newer one.
    public static func read(_ value: Value) throws -> RemoteIdentity? { try SyncSchema.read(value, SyncSchema.remoteIdentity, version: 1)?.string("remoteId").map(RemoteIdentity.init) }
    public func encoded() throws -> [UInt8] {
        try CanonicalJSON.bytes(SyncSchema.object(.refused, SyncSchema.remoteIdentity)(.record([("version", .number(1)), ("remoteId", .string(remoteID))]))) + [0x0A]
    }
}
/// `deleted.json`: what is left of a book that was deleted from sync, so that a Mac that has it asks before it sends it again.
public struct BookTombstone: Equatable, Sendable {
    public let bookID: String, deletedAt: String
    public init(bookID: String, deletedAt: String) { self.bookID = bookID; self.deletedAt = deletedAt }
    /// Nil for one that is missing or incomplete. Throws for a newer one.
    public static func read(_ value: Value) throws -> BookTombstone? {
        try SyncSchema.read(value, SyncSchema.tombstone, version: 1).map { BookTombstone(bookID: $0.string("bookId") ?? "", deletedAt: $0.string("deletedAt") ?? "") }
    }
    public func encoded() throws -> [UInt8] {
        try CanonicalJSON.bytes(SyncSchema.object(.refused, SyncSchema.tombstone)(.record([("version", .number(1)), ("bookId", .string(bookID)), ("deletedAt", .string(deletedAt))]))) + [0x0A]
    }
}

/// Where a remote keeps what (docs/decisions/0012, section 4): everything of a book under a prefix of its own.
public enum RemoteKey {
    public struct Invalid: Error, Equatable, LocalizedError {
        public let part: String
        public var errorDescription: String? { "Not a part of a sync key: \(part)" }
    }
    public static let identity = "remote.json", books = "books/", deleted = "deleted/"

    public static func book(_ bookID: String) throws -> String { books + (try id(bookID)) + "/" }
    public static func snapshots(_ bookID: String) throws -> String { try book(bookID) + "snapshots/" }
    public static func commit(_ bookID: String, _ commitID: String) throws -> String { try snapshots(bookID) + id(commitID) + ".json" }
    public static func tombstone(_ bookID: String) throws -> String { try book(bookID) + "deleted.json" }
    /// Beside each tombstone, so that one listing finds the deleted books.
    public static func deletedMarker(_ bookID: String) throws -> String { deleted + (try id(bookID)) + ".json" }
    public static func content(_ bookID: String, _ digest: String) throws -> String { try book(bookID) + "content/" + hash(digest) }
    public static func original(_ bookID: String, _ original: OriginalBlob) throws -> String {
        guard SyncSchema.isExtension(original.ext) else { throw Invalid(part: original.ext) }
        return try book(bookID) + "originals/" + hash(original.digest) + original.ext
    }
    public static func preview(_ bookID: String, original digest: String, _ type: PreviewType) throws -> String { try book(bookID) + "proxies/" + hash(digest) + "-preview-v1" + type.rawValue }
    public static func cover(_ bookID: String, _ digest: String) throws -> String { try book(bookID) + "covers/" + hash(digest) + ".jpg" }

    /// The book of a marker found under `deleted`, or nil for anything else there.
    public static func bookID(ofDeletedMarker key: String) -> String? { middle(of: key, deleted, ".json").flatMap { isID($0) ? $0 : nil } }
    /// The book of a prefix found under `books`, or nil for anything else there.
    public static func bookID(ofPrefix prefix: String) -> String? { middle(of: prefix, books, "/").flatMap { isID($0) ? $0 : nil } }
    /// `blobKeyPattern`: whether this is the key of a blob: content, an original, a preview or a cover.
    public static func isBlob(_ key: String) -> Bool {
        let parts = key.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map { String(Substring($0)) }
        guard parts.count == 4, sameBytes(parts[0], "books"), isID(parts[1]) else { return false }
        let digest = String(decoding: parts[3].utf8.prefix(64), as: UTF8.self), rest = String(decoding: parts[3].utf8.dropFirst(64), as: UTF8.self)
        guard isHash(digest) else { return false }
        switch ExactString(parts[2]) {
        case "content": return rest.isEmpty
        case "originals": return SyncSchema.isExtension(rest)
        case "proxies": return ["-preview-v1.jpg", "-preview-v1.png"].contains(ExactString(rest))
        case "covers": return sameBytes(rest, ".jpg")
        default: return false
        }
    }

    private static func middle(of key: String, _ start: String, _ end: String) -> String? {
        guard key.begins(with: start), key.ends(with: end), key.utf8.count >= start.utf8.count + end.utf8.count else { return nil }
        return String(Substring(key.utf8.dropFirst(start.utf8.count).dropLast(end.utf8.count)))
    }
    /// The form of a UUID, of whatever version: looser than the records are.
    private static func isID(_ s: String) -> Bool {
        s.utf8.count == 36 && s.utf8.enumerated().allSatisfy { n, byte in [8, 13, 18, 23].contains(n) ? byte == UInt8(ascii: "-") : hexDigit(byte) != nil }
    }
    private static func id(_ id: String) throws -> String {
        guard isID(id) else { throw Invalid(part: id) }
        return id
    }
    private static func hash(_ digest: String) throws -> String {
        guard isHash(digest) else { throw Invalid(part: digest) }
        return digest
    }
}
