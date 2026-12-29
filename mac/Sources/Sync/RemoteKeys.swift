import Foundation
import ImageFlowBookCore

// The keys of a remote are `RemoteKey` of the document core. This is what a book keeps under its own prefix.

/// The parts of a book's prefix.
public enum BookFolder: String, CaseIterable, Sendable { case snapshots, content, originals, proxies, covers, bundles }

/// The key of an immutable blob of a book. There is no value of this type for any other key, so what takes one can neither
/// touch a commit nor leave the book.
public struct BlobKey: Hashable, Sendable, CustomStringConvertible {
    public let bookID: String, folder: BookFolder
    /// The key without the book: `<digest>.jpg`.
    public let name: String
    /// The SHA-256 the bytes must have; nil for a proxy, which is named by the digest of its original, and for a compiled template, which is named by the hash of its template.
    public let digest: String?
    public var key: String { "\(RemoteKey.books)\(bookID)/\(folder.rawValue)/\(name)" }
    public var description: String { key }

    /// nil for a key that is no blob's.
    public init?(_ key: String) {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, let folder = BookFolder(rawValue: parts[2]), folder == .bundles ? Self.isBundle(parts) : RemoteKey.isBlob(key) else { return nil }
        (bookID, self.folder, name, digest) = (parts[1], folder, parts[3], [.proxies, .bundles].contains(folder) ? nil : String(parts[3].prefix(64)))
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
    /// The compiled template of a book, by the hash of the template (`TemplateFiles.templateHash`). The version is that of the file: one that earlier apps cannot run gets another, and they
    /// go on without it. An app that does not know this folder leaves it alone, also when it cleans up.
    public static func templateBundle(_ bookID: String, templateHash: String) throws -> BlobKey { try BlobKey(checking: "books/\(bookID)/bundles/\(templateHash)\(bundleSuffix)") }
    private static let bundleSuffix = "-v1.templatebundle"
    private static func isBundle(_ parts: [String]) -> Bool {
        (try? RemoteKey.book(parts[1])) == "\(parts[0])/\(parts[1])/" && SyncDigest.isValid(String(parts[3].prefix(64))) && parts[3].dropFirst(64) == bundleSuffix
    }

    /// The same blob in another book.
    public func inBook(_ other: String) throws -> BlobKey { try BlobKey(checking: "books/\(other)/\(folder.rawValue)/\(name)") }
    /// What Clean Up may delete: originals, previews and covers, never a snapshot or other content. Nor a compiled template, which no snapshot names: an iPad cannot make
    /// it again, and the Mac that could may be away.
    public var isSweepable: Bool { folder != .content && folder != .bundles }
}
