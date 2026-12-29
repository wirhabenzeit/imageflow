import Foundation
import ImageFlowBookCore

// The records of a remote are the document core's (`CommitHeader`, `RemoteIdentity`, `BookTombstone`). Here they are read from the bytes of a store: nil for
// one that is damaged or not whole, and `SyncRemoteError.newerFormat` for one that a newer version wrote. Skipping that would hide commits and make this app
// push a fork.

private func asRemoteError<Record>(_ read: () throws -> Record?) throws -> Record? {
    do { return try read() } catch SyncFormatError.newer { throw SyncRemoteError.newerFormat }
}
private func json(_ bytes: Data) throws -> JSON? {
    // Only a field this version does not know can hold values nested so deeply.
    do { return try JSONParser.parse(bytes) } catch let error as JSONError { if error.reason == .tooDeep { throw SyncFormatError.newer }; return nil }
}

extension CommitHeader {
    static func read(stored bytes: Data) throws -> CommitHeader? { try asRemoteError { try read(Array(bytes)) } }
    func stored() throws -> Data { Data(try encoded()) }
}
extension RemoteIdentity {
    static func read(stored bytes: Data) throws -> RemoteIdentity? { try asRemoteError { try json(bytes).flatMap { try read($0) } } }
    func stored() throws -> Data { Data(try encoded()) }
}
extension BookTombstone {
    static func read(stored bytes: Data) throws -> BookTombstone? { try asRemoteError { try json(bytes).flatMap { try read($0) } } }
    func stored() throws -> Data { Data(try encoded()) }
}

public enum SyncTime {
    /// `toISOString`.
    public static func text(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
    public static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = .withInternetDateTime
        return formatter.date(from: text)
    }
}

// MARK: - Compiled templates

/// The compiled templates that this device has, for the engine that syncs a book: `PrecompiledTemplateBundles` of `ImageFlowTemplateCompiler` has just these methods. All are by the hash of a template.
public protocol SyncTemplateBundles: Sendable {
    /// `files`: those of a template, by their path in it. nil when it has no hash.
    func templateHash(of files: [String: Data]) -> String?
    func hasBundle(of templateHash: String) -> Bool
    /// The file of the bundle. nil when there is none, or it is damaged.
    func encodedBundle(of templateHash: String) -> Data?
    /// Keeps a file that came from the remote. False when it is no whole bundle of this template, and nothing was kept.
    func keep(encoded: Data, templateHash: String) throws -> Bool
}

/// The pictures of a book together with its compiled templates. An engine that is given these syncs both; with any other `SyncPictures` it leaves compiled templates alone.
///
/// What it has learned of the book and the remote it keeps, so one is made for each open book, and not for each sync.
public struct PicturesWithTemplates: SyncPictures {
    private let pictures: any SyncPictures
    let templates: TemplateTransfer
    public init(_ pictures: any SyncPictures, templates: any SyncTemplateBundles) { (self.pictures, self.templates) = (pictures, TemplateTransfer(templates)) }

    public func here() async -> SyncPicturesHere { await pictures.here() }
    public func preview(of digest: String) async -> SyncPreview? { await pictures.preview(of: digest) }
    public func keep(_ preview: SyncPreview, of digest: String) async { await pictures.keep(preview, of: digest) }
    public func withoutPreview(_ digests: Set<String>) async -> Set<String> { await pictures.withoutPreview(digests) }
    public func unreadable(_ linked: [String: String]) async -> Set<String> { await pictures.unreadable(linked) }
}

/// Sends the compiled template of a book to the remote, or gets it from there. The remote has one for each hash; who comes first stores it.
actor TemplateTransfer {
    private let bundles: any SyncTemplateBundles
    /// The hashes of templates, by the digests of their files: a template is not read for every sync.
    private var hashes: [[String: String]: String?] = [:]
    /// Where this device has stored a bundle, or found one: for a store that has no key index.
    private var stored: Set<String> = []
    /// What came from the remote and was not the bundle it should be. It is not asked for again.
    private var refused: Set<String> = []

    init(_ bundles: any SyncTemplateBundles) { self.bundles = bundles }

    /// `template`: the digests of its files, by their path in it. `read` gives the bytes of one. nil also when a file has changed by now.
    func hash(of template: [String: String], _ read: @Sendable (_ path: String, _ digest: String) -> Data?) -> String? {
        if let known = hashes[template] { return known }
        var files: [String: Data] = [:]
        for (path, digest) in template {
            guard let bytes = read(path, digest), SyncDigest.of(bytes) == digest else { return nil }
            files[path] = bytes
        }
        let hash = bundles.templateHash(of: files)
        // Someone who works on a template makes many.
        if hashes.count >= 8 { hashes = [:] }
        hashes[template] = .some(hash)
        return hash
    }

    /// Stores the bundle if it is here and the remote lacks it.
    func send(_ hash: String, of bookID: String, to remote: SyncRemote) async throws {
        let key = try BlobKey.templateBundle(bookID, templateHash: hash), place = await place(key, remote)
        guard await !remote.lists(key), Self.isIndexed(remote) || !stored.contains(place), let bytes = bundles.encodedBundle(of: hash) else { return }
        try await remote.put(key, .bytes(bytes), sha256: SyncDigest.of(bytes))
        stored.insert(place)
    }
    /// Gets the bundle if it is not here. A remote without one is as good: it is of a book that no Mac has compiled since it can send that.
    func fetch(_ hash: String, of bookID: String, from remote: SyncRemote) async throws {
        let key = try BlobKey.templateBundle(bookID, templateHash: hash), place = await place(key, remote)
        // To ask iCloud for what is not there has a price (`SyncRemote.lists`).
        guard !bundles.hasBundle(of: hash), !refused.contains(place), await remote.lists(key) || !Self.isIndexed(remote) else { return }
        guard let bytes = try await remote.store.get(key.key) else { return }
        if try bundles.keep(encoded: bytes, templateHash: hash) { stored.insert(place) } else { refused.insert(place) }
    }
    private func place(_ key: BlobKey, _ remote: SyncRemote) async -> String { (await remote.knownIdentity ?? "") + " " + key.key }
    private static func isIndexed(_ remote: SyncRemote) -> Bool { remote.store.features.contains(.changes) }
}
