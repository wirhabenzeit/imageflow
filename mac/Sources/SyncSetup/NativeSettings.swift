import Foundation

/// What the user has chosen in this app: `native-settings.json` in ImageFlow's folder. The Electron app has settings of its own beside it (`settings.json`), and both may be in use for now.
///
/// Read anew each time and written whole, so what this version does not know of stays in it.
public struct NativeSettings: Sendable {
    public let file: URL
    public init(userData: URL) { file = userData.appendingPathComponent("native-settings.json") }

    private func read() -> [String: Any] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
    private func write(_ value: Any?, for key: String) throws {
        var values = read()
        values[key] = value
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]).write(to: file, options: .atomic)
    }

    public var agentAccess: Bool { read()["agentAccess"] as? Bool == true }
    public func set(agentAccess: Bool) throws { try write(agentAccess, for: "agentAccess") }

    /// Where books sync to; nil while sync is off, as it is until the user turns it on.
    public var sync: SyncSetting? { SyncSetting(json: read()["sync"]) }
    public func set(sync: SyncSetting?) throws {
        if let before = self.sync, before != sync { try write(([before] + formerSync.filter { $0 != before }).prefix(Self.mostFormer).map(\.json), for: "formerSync") }
        try write(sync?.json, for: "sync")
    }
    /// Those before, the last one first: books may have originals there that this Mac does not have.
    public var formerSync: [SyncSetting] { (read()["formerSync"] as? [Any] ?? []).compactMap(SyncSetting.init(json:)) }
    static let mostFormer = 5

    /// Whether books sync by themselves, and whether their originals are downloaded without being asked for. On until the user turns it off.
    public var syncAutomatically: Bool { read()["syncAutomatically"] as? Bool ?? true }
    public func set(syncAutomatically: Bool) throws { try write(syncAutomatically ? nil : false, for: "syncAutomatically") }
    public var keepOriginals: Bool { read()["keepOriginals"] as? Bool ?? true }
    public func set(keepOriginals: Bool) throws { try write(keepOriginals ? nil : false, for: "keepOriginals") }

    /// The folders of the books that sync on this Mac, as far as they were open here: nothing else lists them (`SyncScheduler.syncClosed`).
    public var syncedBooks: [URL] { (read()["syncedBooks"] as? [String] ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) } }
    /// The most that are looked at after a launch. The book that was noted last is the first.
    static let mostBooks = 100
    /// `was`: the folder it had before, if it was moved.
    public func note(_ book: URL, syncs: Bool, was: URL? = nil) throws {
        let before = syncedBooks.map(\.path)
        var books = before.filter { $0 != was?.path || was == book }
        if !syncs { books.removeAll { $0 == book.path } } else if !books.contains(book.path) { books.insert(book.path, at: 0) }
        books = Array(books.prefix(Self.mostBooks))
        if books != before { try write(books, for: "syncedBooks") }
    }
}

/// The one storage that this Mac's books sync through (`SyncBackend` of src/settings.ts).
public enum SyncSetting: Equatable, Sendable {
    case folder(URL)
    case iCloud

    init?(json: Any?) {
        guard let json = json as? [String: Any] else { return nil }
        switch json["kind"] as? String {
        case "folder":
            guard let path = json["path"] as? String, path.hasPrefix("/") else { return nil }
            self = .folder(URL(fileURLWithPath: path, isDirectory: true))
        case "icloud": self = .iCloud
        default: return nil
        }
    }
    var json: [String: String] {
        switch self {
        case .folder(let folder): return ["kind": "folder", "path": folder.path]
        case .iCloud: return ["kind": "icloud"]
        }
    }
    /// What the user calls it.
    public var name: String {
        switch self {
        case .folder(let folder): return folder.lastPathComponent
        case .iCloud: return "iCloud"
        }
    }

    public struct Refusal: Error, Equatable, LocalizedError {
        public let errorDescription: String?
        public init(errorDescription: String?) { self.errorDescription = errorDescription }
    }
    /// The folder that the user chose. Throws when it is no place for books to sync to.
    public static func choosing(_ folder: URL) throws -> SyncSetting {
        let folder = URL(fileURLWithPath: folder.resolvingSymlinksInPath().standardizedFileURL.path, isDirectory: true)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { throw Refusal(errorDescription: "There is no folder at \(folder.path).") }
        // A book would be sent into itself, again and again.
        guard !isInsideBook(folder) else { throw Refusal(errorDescription: "“\(folder.lastPathComponent)” is inside a book. Choose a sync folder outside every book.") }
        return .folder(folder)
    }
    /// Whether the folder is a book, or in one.
    public static func isInsideBook(_ folder: URL) -> Bool {
        var place = URL(fileURLWithPath: folder.resolvingSymlinksInPath().standardizedFileURL.path, isDirectory: true)
        while place.path != "/" {
            let isBook = ["project.json", "photos.json"].allSatisfy { FileManager.default.fileExists(atPath: place.appendingPathComponent($0).path) }
            if isBook || place.pathExtension.lowercased() == "imageflow" { return true }
            place.deleteLastPathComponent()
        }
        return false
    }
}
