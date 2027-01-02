import Foundation
import Synchronization

/// One `preferences.json`, for all `NativeSettings` of it.
///
/// Its content is kept in memory for as long as the file is the same on the disk, so what something else writes there is seen at once. It is written whole and one change after the other,
/// so what this version does not know of stays in it. A file that is no JSON object is put aside before another is written, and one that cannot be read is not written over.
final class SettingsFile: Sendable {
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

    let file: URL
    /// Held from reading the file until it is written. Not the one of the cache, so a change can read settings.
    private let writing = Mutex(())
    private let cache = Mutex<Known?>(nil)
    /// `@unchecked`: nobody can change what `JSONSerialization` makes without being asked for mutable objects.
    private struct Known: @unchecked Sendable { let stamp: Stamp, values: [String: Any] }
    private init(_ file: URL) { self.file = file }

    private static func object(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }
    /// What is there: no file, one that says nothing (damaged), or what it says. Throws for one that cannot be read, which may say anything.
    func content() throws -> Content {
        guard (try? FileManager.default.attributesOfItem(atPath: file.path)) != nil else { return .none }
        guard let data = try? Data(contentsOf: file) else { throw NativeSettings.Unreadable() }
        return Self.object(data).map(Content.values) ?? .damaged
    }
    enum Content { case none, damaged, values([String: Any]) }

    /// What the file says; nothing if it says nothing that can be read. The disk is not asked while the cache is held: of two that read a new file at once, both read it.
    func read() -> [String: Any] {
        guard let stamp = Stamp(file.path) else { return [:] }
        if let known = cache.withLock({ $0 }), known.stamp == stamp { return known.values }
        guard let data = try? Data(contentsOf: file) else { return [:] }
        let values = Self.object(data) ?? [:]
        // Not if it was written meanwhile: this may be a part of it.
        let new = Known(stamp: stamp, values: values)
        if Stamp(file.path) == stamp { cache.withLock { $0 = new } }
        return values
    }

    /// The only way in which the file is written. `change` gets what the file says now, and no other change comes between; it must not itself call `update`.
    /// `onProblem`: is told, for the log, when the file was put aside or not written.
    func update(_ onProblem: (String) -> Void, _ change: (inout [String: Any]) -> Void) throws {
        var problem: String?
        defer { if let problem { onProblem(problem) } }
        try writing.withLock { _ in try write(change, &problem) }
    }
    private func write(_ change: (inout [String: Any]) -> Void, _ problem: inout String?) throws {
        let files = FileManager.default
        var values: [String: Any] = [:], aside: URL?
        // Also a link that leads nowhere is a file that cannot be read.
        if (try? files.attributesOfItem(atPath: file.path)) != nil {
            guard let data = try? Data(contentsOf: file) else {
                problem = "preferences.json cannot be read, and is not written over"
                throw NativeSettings.Unreadable()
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
}
