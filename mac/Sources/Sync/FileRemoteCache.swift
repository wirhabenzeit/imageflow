import Foundation

/// What a remote taught this Mac, in files, so that a start asks only for what changed since the last one: for stores with a change feed.
///
/// `<folder>/<remote>/<book>.index.json` has the key index and the token of the feed it goes with, in one file that is replaced whole, so the two always belong together.
/// `<book>.commits.json` has the commits as they were read, which never change. Each file begins with the SHA-256 of the rest, and names its format, remote, account and book. One that is
/// damaged, of another format or of anything else counts as missing, and the book is then listed in full. Nothing else is lost with it, so nothing waits for the disk.
///
/// What it holds is as old as the last launch. `SyncRemote` uses an index only once the store has said what changed since its token, and Clean Up not at all.
public actor FileRemoteCache: RemoteCache {
    static let version = 1
    private let folder: URL, account: String
    /// The remote whose files are the only ones left.
    private var current: String?

    /// `account`: whose remote it is. What was learned with another account does not count.
    public init(_ folder: URL, account: String) { (self.folder, self.account) = (folder, account) }

    private struct Kept<Content: Codable>: Codable { let version: Int, remote: String, account: String, book: String, content: Content }
    private struct Version: Decodable { let version: Int }
    private struct Index: Codable {
        struct Entry: Codable { let size: Int, at: Double }
        let token: Data, entries: [String: Entry]
    }
    private struct Commit: Codable { let size: Int, at: Double, bytes: Data }

    public func keyIndex(remote: String, book: String) -> KeyIndex? {
        guard let index: Index = read("index", remote, book) else { return nil }
        return KeyIndex(token: index.token, entries: index.entries.mapValues { StoreObject(size: $0.size, lastModified: Date(timeIntervalSinceReferenceDate: $0.at)) })
    }
    public func keep(_ index: KeyIndex?, remote: String, book: String) {
        write(index.map { Index(token: $0.token, entries: $0.entries.mapValues { .init(size: $0.size, at: $0.lastModified.timeIntervalSinceReferenceDate) }) }, "index", remote, book)
    }
    public func commits(remote: String, book: String) -> [String: CachedCommit] {
        guard let commits: [String: Commit] = read("commits", remote, book) else { return [:] }
        return commits.mapValues { CachedCommit(object: StoreObject(size: $0.size, lastModified: Date(timeIntervalSinceReferenceDate: $0.at)), bytes: $0.bytes) }
    }
    public func keep(_ commits: [String: CachedCommit], remote: String, book: String) {
        let kept = commits.mapValues { Commit(size: $0.object.size, at: $0.object.lastModified.timeIntervalSinceReferenceDate, bytes: $0.bytes) }
        write(kept.isEmpty ? nil : kept, "commits", remote, book)
    }

    // MARK: - Files

    /// nil for a name that no file should have. Whether two names are one on this volume does not matter: a file says which book it is of.
    private func file(_ kind: String, _ remote: String, _ book: String) -> URL? {
        guard Self.isPlain(remote), Self.isPlain(book) else { return nil }
        return folder.appendingPathComponent(remote, isDirectory: true).appendingPathComponent("\(book).\(kind).json")
    }
    private static func isPlain(_ name: String) -> Bool { name.range(of: "^[A-Za-z0-9-]{1,100}$", options: .regularExpression) != nil }

    private func read<Content: Codable>(_ kind: String, _ remote: String, _ book: String) -> Content? {
        guard let file = file(kind, remote, book), let bytes = try? Data(contentsOf: file), bytes.count > 65, bytes[64] == UInt8(ascii: "\n") else { return nil }
        let content = Data(bytes.dropFirst(65)), decoder = JSONDecoder()
        guard bytes.prefix(64).elementsEqual(SyncDigest.of(content).utf8), (try? decoder.decode(Version.self, from: content))?.version == Self.version,
              let kept = try? decoder.decode(Kept<Content>.self, from: content), kept.remote == remote, kept.account == account, kept.book == book else { return nil }
        return kept.content
    }
    private func write<Content: Codable>(_ content: Content?, _ kind: String, _ remote: String, _ book: String) {
        guard let file = file(kind, remote, book) else { return }
        forgetOthers(remote)
        guard let content else { try? FileManager.default.removeItem(at: file); return }
        guard let bytes = try? JSONEncoder().encode(Kept(version: Self.version, remote: remote, account: account, book: book, content: content)) else { return }
        // If it cannot be written, the one before stays, which is as good with its own token.
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? (Data(SyncDigest.of(bytes).utf8) + Data("\n".utf8) + bytes).write(to: file, options: .atomic)
    }
    /// Another account, or a remote that was emptied and begun anew: what the one before said is of no more use.
    private func forgetOthers(_ remote: String) {
        guard current != remote else { return }
        current = remote
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name != remote && Self.isPlain(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
