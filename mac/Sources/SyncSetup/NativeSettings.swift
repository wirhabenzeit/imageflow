import Foundation
import Synchronization

/// What the user has chosen in this app: `preferences.json` in ImageFlow's folder.
/// Builds before 1.2.0-beta.1 called the file `native-settings.json`: one of those is taken over under the new name.
///
/// Its content is kept in memory for as long as the file is the same on the disk, so what something else writes there is seen at once. All settings of one file share that, and
/// change it one after the other. It is written whole, so what this version does not know of stays in it. A file that is no JSON object is put aside before another is written, and
/// one that cannot be read is not written over.
public struct NativeSettings: Sendable {
    public let file: URL
    private let onProblem: @Sendable (String) -> Void
    private let shared: SettingsFile
    /// `onProblem`: is told, for the log, when the file was put aside or not written.
    public init(userData: URL, onProblem: @escaping @Sendable (String) -> Void = { fputs($0 + "\n", stderr) }) {
        (file, self.onProblem) = (userData.appendingPathComponent("preferences.json"), onProblem)
        shared = SettingsFile.at(file)
        Self.adopt(userData.appendingPathComponent("native-settings.json"), as: file)
    }

    /// Gives a file of an earlier name its present one, unless there is one of that name already.
    public static func adopt(_ old: URL, as file: URL) {
        let files = FileManager.default
        if (try? files.attributesOfItem(atPath: file.path)) == nil, (try? files.attributesOfItem(atPath: old.path)) != nil { try? files.moveItem(at: old, to: file) }
    }

    public struct Unreadable: LocalizedError { public let errorDescription: String? = "ImageFlow cannot read its settings, so it did not change them." }

    fileprivate static func object(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }
    /// What the file says; nothing if it says nothing that can be read.
    public func read() -> [String: Any] { shared.read() }
    /// The only way in which the file is written. `change` gets what the file says now, and no other change comes between; it must not itself call `update`.
    public func update(_ change: (inout [String: Any]) -> Void) throws {
        var problem: String?
        defer { if let problem { onProblem(problem) } }
        try shared.writing.withLock { _ in try write(change, &problem) }
    }
    private func write(_ change: (inout [String: Any]) -> Void, _ problem: inout String?) throws {
        let files = FileManager.default
        var values: [String: Any] = [:], aside: URL?
        // Also a link that leads nowhere is a file that cannot be read.
        if (try? files.attributesOfItem(atPath: file.path)) != nil {
            guard let data = try? Data(contentsOf: file) else {
                problem = "preferences.json cannot be read, and is not written over"
                throw Unreadable()
            }
            if let object = Self.object(data) { values = object } else {
                // Two damaged files in the same instant must not share a name: the move would fail, and nothing could be set.
                let folder = file.deletingLastPathComponent(), name = Self.asideName()
                var candidate = folder.appendingPathComponent(name), number = 2
                while (try? files.attributesOfItem(atPath: candidate.path)) != nil {
                    candidate = folder.appendingPathComponent(name.replacingOccurrences(of: ".json", with: "-\(number).json"))
                    number += 1
                }
                aside = candidate
            }
        }
        change(&values)
        let data = try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys])
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let aside {
            try files.moveItem(at: file, to: aside)
            problem = "preferences.json is damaged: it is kept as " + aside.lastPathComponent + ", and the settings start anew"
        }
        do { try data.write(to: file, options: .atomic) } catch {
            // Otherwise the app would take this for its first start.
            if let aside { try? files.moveItem(at: aside, to: file) }
            throw error
        }
    }
    private static func asideName(at date: Date = Date()) -> String {
        let time = date.formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: true).timeSeparator(.omitted))
        return "preferences.damaged-" + time + ".json"
    }
    private func write(_ value: Any?, for key: String) throws { try update { $0[key] = value } }

    public var agentAccess: Bool { read()["agentAccess"] as? Bool == true }
    public func set(agentAccess: Bool) throws { try write(agentAccess, for: "agentAccess") }

    /// Where books sync to; nil while sync is off, as it is until the user turns it on.
    public var sync: SyncSetting? { SyncSetting(json: read()["sync"]) }
    public func set(sync: SyncSetting?) throws {
        try update { values in
            if let before = SyncSetting(json: values["sync"]), before != sync {
                values["formerSync"] = ([before] + Self.formerSync(values).filter { $0 != before }).prefix(Self.mostFormer).map(\.json)
            }
            values["sync"] = sync?.json
        }
    }
    /// Those before, the last one first: books may have originals there that this Mac does not have.
    public var formerSync: [SyncSetting] { Self.formerSync(read()) }
    private static func formerSync(_ values: [String: Any]) -> [SyncSetting] { (values["formerSync"] as? [Any] ?? []).compactMap(SyncSetting.init(json:)) }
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
        func noted(_ before: [String]) -> [String] {
            var books = before.filter { $0 != was?.path || was == book }
            if !syncs { books.removeAll { $0 == book.path } } else if !books.contains(book.path) { books.insert(book.path, at: 0) }
            return Array(books.prefix(Self.mostBooks))
        }
        let before = syncedBooks.map(\.path)
        guard noted(before) != before else { return }
        // Another book may have been noted since.
        try update { $0["syncedBooks"] = noted(($0["syncedBooks"] as? [String] ?? []).map { URL(fileURLWithPath: $0, isDirectory: true).path }) }
    }
}

/// One `preferences.json`, for all `NativeSettings` of it.
private final class SettingsFile: Sendable {
    /// Which file it is and when it was last written. The time of its last change of any kind is in it, too: it moves when the content is written with an old date, or the file becomes unreadable.
    private struct Stamp: Equatable {
        let device: dev_t, inode: ino_t, size: off_t, modified: [Int], changed: [Int]
        /// Of the file a link leads to; nil if there is none.
        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            (device, inode, size) = (info.st_dev, info.st_ino, info.st_size)
            (modified, changed) = ([info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec], [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec])
        }
    }
    private static let all = Mutex<[String: SettingsFile]>([:])
    static func at(_ file: URL) -> SettingsFile {
        let file = file.standardizedFileURL
        return all.withLock { all in
            if let known = all[file.path] { return known }
            let new = SettingsFile(file)
            all[file.path] = new
            return new
        }
    }

    private let file: URL
    /// Held from reading the file until it is written. Not the one of the cache, so a change can read settings.
    let writing = Mutex(())
    private let cache = Mutex<Known?>(nil)
    /// `@unchecked`: nobody can change what `JSONSerialization` makes without being asked for mutable objects.
    private struct Known: @unchecked Sendable { let stamp: Stamp, values: [String: Any] }
    private init(_ file: URL) { self.file = file }

    /// The disk is not asked while the cache is held: of two that read a new file at once, both read it.
    func read() -> [String: Any] {
        guard let stamp = Stamp(file.path) else { return [:] }
        if let known = cache.withLock({ $0 }), known.stamp == stamp { return known.values }
        guard let data = try? Data(contentsOf: file) else { return [:] }
        let values = NativeSettings.object(data) ?? [:]
        // Not if it was written meanwhile: this may be a part of it.
        let new = Known(stamp: stamp, values: values)
        if Stamp(file.path) == stamp { cache.withLock { $0 = new } }
        return values
    }
}

/// The one storage that this Mac's books sync through.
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
