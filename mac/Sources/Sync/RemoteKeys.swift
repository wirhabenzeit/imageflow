import Foundation

/// The keys of a remote (docs/decisions/0012-sync-backend-and-library.md, section 4), as src/sync-snapshot.ts makes them. All that a
/// book needs lies under its own prefix, so deleting a book deletes one prefix and its size is one listing.
public enum RemoteKey {
    public static let identity = "remote.json"
    public static let books = "books/"
    /// Beside each tombstone a marker at the root, so the books deleted from sync are found with one listing.
    public static let deleted = "deleted/"

    public static func book(_ bookID: String) throws -> String { books + (try requireID(bookID, "book")) + "/" }
    public static func snapshots(_ bookID: String) throws -> String { try book(bookID) + "snapshots/" }
    public static func commit(_ bookID: String, _ commitID: String) throws -> String { try snapshots(bookID) + requireID(commitID, "commit") + ".json" }
    public static func tombstone(_ bookID: String) throws -> String { try book(bookID) + "deleted.json" }
    public static func deletionMarker(_ bookID: String) throws -> String { deleted + (try requireID(bookID, "book")) + ".json" }

    /// The book of a prefix from a listing of `books`, or nil for anything else found there.
    public static func bookID(ofPrefix prefix: String) -> String? { id(in: prefix, between: books, and: "/") }
    /// The book of a key from a listing of `deleted`, or nil for anything else found there.
    public static func bookID(ofDeletionMarker key: String) -> String? { id(in: key, between: deleted, and: ".json") }

    private static func id(in text: String, between start: String, and end: String) -> String? {
        guard text.hasPrefix(start), text.hasSuffix(end), text.count > start.count + end.count else { return nil }
        let id = String(text.dropFirst(start.count).dropLast(end.count))
        return isID(id) ? id : nil
    }
    /// Has the shape of a UUID. What a record names has to be one (`RecordText.isUUID`).
    static func isID(_ text: String) -> Bool {
        let parts = text.utf8.split(separator: UInt8(ascii: "-"), omittingEmptySubsequences: false)
        return parts.map(\.count) == [8, 4, 4, 4, 12] && parts.allSatisfy { $0.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x46).contains($0) || (0x61...0x66).contains($0) } }
    }
    static func requireID(_ id: String, _ what: String) throws -> String {
        guard isID(id) else { throw SyncRemoteError.invalidKey("Not a sync \(what) ID: \(id)") }
        return id
    }
}

/// The parts of a book's prefix.
public enum BookFolder: String, CaseIterable, Sendable { case snapshots, content, originals, proxies, covers }

/// The key of an immutable blob of a book. There is no value of this type for any other key, so what takes one can neither
/// touch a commit nor leave the book.
public struct BlobKey: Hashable, Sendable, CustomStringConvertible {
    public let bookID: String, folder: BookFolder
    /// The key without the book: `<digest>.jpg`.
    public let name: String
    /// The SHA-256 the bytes must have; nil for a proxy, which is named by the digest of its original.
    public let digest: String?
    public var key: String { "\(RemoteKey.books)\(bookID)/\(folder.rawValue)/\(name)" }
    public var description: String { key }

    /// nil for a key that is no blob's.
    public init?(_ key: String) {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] == "books", RemoteKey.isID(parts[1]), let folder = BookFolder(rawValue: parts[2]) else { return nil }
        let digest = String(parts[3].prefix(64)), rest = String(parts[3].dropFirst(64))
        guard SyncDigest.isValid(digest) else { return nil }
        switch folder {
        case .snapshots: return nil
        case .content: guard rest.isEmpty else { return nil }
        case .originals: guard Self.isExtension(rest) else { return nil }
        case .proxies: guard ["-preview-v1.jpg", "-preview-v1.png"].contains(rest) else { return nil }
        case .covers: guard rest == ".jpg" else { return nil }
        }
        (bookID, self.folder, name, self.digest) = (parts[1], folder, parts[3], folder == .proxies ? nil : digest)
    }
    private init(checking key: String) throws {
        guard let made = BlobKey(key) else { throw SyncRemoteError.invalidKey("Not a sync blob key: \(key)") }
        self = made
    }
    /// A snapshot, text, file or template file.
    public static func content(_ bookID: String, digest: String) throws -> BlobKey { try BlobKey(checking: "books/\(bookID)/content/\(digest)") }
    /// `ext` is lower case and has its dot.
    public static func original(_ bookID: String, digest: String, ext: String) throws -> BlobKey { try BlobKey(checking: "books/\(bookID)/originals/\(digest)\(ext)") }
    public static func proxy(_ bookID: String, originalDigest: String, ext: String) throws -> BlobKey { try BlobKey(checking: "books/\(bookID)/proxies/\(originalDigest)-preview-v1\(ext)") }
    public static func cover(_ bookID: String, digest: String) throws -> BlobKey { try BlobKey(checking: "books/\(bookID)/covers/\(digest).jpg") }

    /// The same blob in another book.
    public func inBook(_ other: String) throws -> BlobKey { try BlobKey(checking: "books/\(other)/\(folder.rawValue)/\(name)") }
    /// What Clean Up may delete: originals, previews and covers, never a snapshot or other content.
    public var isSweepable: Bool { folder != .content }

    private static func isExtension(_ text: String) -> Bool {
        let bytes = text.utf8
        return (2...11).contains(bytes.count) && bytes.first == UInt8(ascii: ".") && bytes.dropFirst().allSatisfy { (0x30...0x39).contains($0) || (0x61...0x7A).contains($0) }
    }
}
