import Foundation

/// A file in a book's folder that the book does not use any more (`leftoverFiles` of desktop/leftover-files.ts). An import that is undone, and an asset that is removed, leave
/// their copies for Undo and Redo, and nothing takes them away once those are gone. They are only listed: what becomes of one is for the user to say.
public struct UnusedFile: Identifiable, Equatable, Sendable {
    /// In the book's folder, as `photos/ph-….jpg`.
    public let path: String
    public let size: Int, modified: Date
    public var id: String { path }
    /// The name without what a copy was stored under.
    public var name: String {
        let name = (path as NSString).lastPathComponent
        return name.replacingOccurrences(of: "^(ph|tx|fl)-[0-9a-f-]{12}-", with: "", options: .regularExpression)
    }
    fileprivate let stamp: FileStamp

    /// Those in `photos/`, `texts/` and `files/` that no string of these manifests names, whatever that is for: a field that this version does not know keeps its file. The largest
    /// first. Throws if a manifest cannot be read, as nothing then tells what is unused. `used`: others that are to stay. What the manifests on disk name stays too: another program may have
    /// written them a moment ago.
    static func find(in folder: String, manifests: [Data], used: Set<String>) throws -> [UnusedFile] {
        let onDisk = try BookPath.manifests.compactMap { try BookDisk.manifest($0, in: folder) }
        let names = try self.names(in: manifests + onDisk).union(used.map(BookPath.folded)), root = BookPath.folded(folder) + "/"
        var found: [UnusedFile] = []
        func look(_ place: String, _ takes: (String) -> Bool) throws {
            // What is behind a link is not the book's.
            guard let info = try BookFiles.infoIfPresent(folder + "/" + place), BookFiles.isDirectory(info) else { return }
            for name in try BookFiles.entries(of: folder + "/" + place) where !name.hasPrefix(".") && !BookPath.ignores(name) {
                let path = place + "/" + name, folded = BookPath.folded(path)
                guard let info = try BookFiles.infoIfPresent(folder + "/" + path) else { continue }
                if BookFiles.isDirectory(info), takes(path) { try look(path) { _ in false } }
                guard BookFiles.isRegular(info), !names.contains(folded), !names.contains(root + folded) else { continue }
                found.append(UnusedFile(path: path, size: Int(info.st_size), modified: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)), stamp: FileStamp(info)))
            }
        }
        // Of the folders in these, only those that ImageFlow made for a copy.
        for place in ["photos", BookPath.texts, "files"] { try look(place, isOfCopy) }
        return found.sorted { ($1.size, $0.path) < ($0.size, $1.path) }
    }
    private static func isOfCopy(_ folder: String) -> Bool { folder.range(of: #"^(photos|texts|files)/[A-Za-z0-9_-]{1,256}-[0-9a-f]{8}$"#, options: .regularExpression) != nil }

    private static func names(in manifests: [Data]) throws -> Set<String> {
        var names: Set<String> = [], known: [Data] = []
        func collect(_ value: Any) {
            switch value {
            case let text as String: if text.utf8.count < 4096 { names.insert(BookPath.folded(text)) }
            case let list as [Any]: list.forEach(collect)
            case let object as [String: Any]: object.values.forEach(collect)
            default: break
            }
        }
        // Every step of Undo ends where the next begins.
        for manifest in manifests where !known.contains(manifest) {
            known.append(manifest)
            collect(try JSONSerialization.jsonObject(with: manifest, options: .fragmentsAllowed))
        }
        return names
    }

    /// Hands those of `files` to `trash` that are still as they were listed, and still unused. What stays is told with the reason.
    static func remove(_ files: [UnusedFile], in folder: String, manifests: [Data], used: Set<String>, trash: (URL) throws -> Void) throws -> Removed {
        let unused = Dictionary(uniqueKeysWithValues: try find(in: folder, manifests: manifests, used: used).map { ($0.path, $0) })
        var removed = Removed()
        for file in files {
            guard let now = unused[file.path] else {
                removed.kept.append((file, "The book uses it again, or it is gone."))
                continue
            }
            guard now.stamp == file.stamp else {
                removed.kept.append((file, "It has changed since it was listed."))
                continue
            }
            do {
                try trash(URL(fileURLWithPath: folder + "/" + file.path))
                removed.files.append(file)
                let parent = (file.path as NSString).deletingLastPathComponent
                // Only when nothing else is in it.
                if isOfCopy(parent) { _ = rmdir(folder + "/" + parent) }
            } catch { removed.kept.append((file, error.localizedDescription)) }
        }
        return removed
    }
    public struct Removed: Sendable {
        public internal(set) var files: [UnusedFile] = []
        public internal(set) var kept: [(file: UnusedFile, reason: String)] = []
    }
}
