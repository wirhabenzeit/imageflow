import Foundation

/// Where the linked sources of one book are on this Mac, and that the user allowed the book to read them: `locations.json` in the book's state folder (docs/decisions/0019-book-format-8-source-locations.md,
/// section 2). An entry is the approval: a source without one is not read, whatever any file says. Nothing of this is ever in the book.
///
/// A source is named by its key: `photo:<id>`, `markdown:<id>` or `file:<id>`.
public struct SourceLocations: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var place: FileBookmark
        /// Of a parameter file: the extensions it was approved with, each with its full stop.
        public var accept: [String]?
    }
    public private(set) var entries: [String: Entry] = [:]
    /// Those that the user had searched for originals, the latest last.
    private var chosen: [FileBookmark] = []
    /// What Photos calls a photo on this Mac, by the ID of the photo. A cache: where it is missing, the photo is looked up by its cloud identifier.
    public private(set) var photos: [String: String] = [:]
    /// Of a book in one of the formats 1 to 7, whose entries have their path in the book: what `approvals.json` allows. Only read, and only asked where there is no entry here.
    private var granted: [String: Entry] = [:]

    public static let fileName = "locations.json"
    private static let version = 1, keptFolders = 8, folderPrefix = "folder:"

    public init() {}

    public enum Problem: Error, Equatable, LocalizedError {
        case newer, damaged
        public var errorDescription: String? {
            switch self {
            case .newer: return "A newer version of ImageFlow keeps where this book’s linked files are. Update ImageFlow to change it."
            case .damaged: return "The file in which ImageFlow keeps where this book’s linked files are is damaged."
            }
        }
    }

    // MARK: The files

    private struct Place: Codable { var bookmark: Data?, path: String, accept: [String]? }
    private struct Photo: Codable { var local: String }
    private struct File: Codable { var version: Int, sources: [String: Place]?, folders: [Place]?, photos: [String: Photo]? }

    /// `file`: `locations.json`, nil where there is none. `approvals`: `approvals.json` of a book that has not been converted; nil for any other.
    public init(_ file: Data?, approvals: Data? = nil) throws {
        if let file {
            guard let version = (try? JSONSerialization.jsonObject(with: file) as? [String: Any])?["version"] as? Int else { throw Problem.damaged }
            guard version <= Self.version else { throw Problem.newer }
            guard let read = try? JSONDecoder().decode(File.self, from: file) else { throw Problem.damaged }
            entries = (read.sources ?? [:]).mapValues { Entry(place: FileBookmark(data: $0.bookmark, path: $0.path), accept: $0.accept) }
            chosen = (read.folders ?? []).map { FileBookmark(data: $0.bookmark, path: $0.path) }
            photos = (read.photos ?? [:]).mapValues(\.local)
        }
        let grants = approvals.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        // The rest of it is about the template.
        granted = grants.filter { !$0.key.hasPrefix("trust:") && !$0.key.hasPrefix("network:") }.compactMapValues { grant in
            guard let grant = grant as? [String: Any], let path = grant["path"] as? String else { return nil }
            return Entry(place: FileBookmark(data: nil, path: path), accept: (grant["accept"] as? [Any])?.compactMap { $0 as? String })
        }
    }
    public func file() -> Data {
        func place(_ entry: Entry) -> Place { Place(bookmark: entry.place.data, path: entry.place.path, accept: entry.accept) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        // Of strings, numbers and data there is always a file.
        return try! encoder.encode(File(version: Self.version, sources: entries.mapValues(place), folders: chosen.map { place(Entry(place: $0, accept: nil)) }, photos: photos.mapValues(Photo.init)))
    }

    // MARK: What the user did

    /// The user chose this file for the source.
    public mutating func grant(_ url: URL, to key: String, accept: [String]? = nil) { entries[key] = Entry(place: FileBookmark(url), accept: accept) }
    /// The user chose this folder to look for originals in. The latest few are kept.
    public mutating func grant(folder: URL) {
        let new = FileBookmark(folder)
        chosen = chosen.filter { $0.path != new.path }.suffix(Self.keptFolders - 1) + [new]
    }
    public mutating func forget(folders: [String]) {
        chosen.removeAll { folders.contains($0.path) }
        for folder in folders { granted[Self.folderPrefix + folder] = nil }
    }
    /// What Photos on this Mac calls these photos.
    public mutating func note(photos: [String: String]) { self.photos.merge(photos) { _, new in new } }

    /// Takes over what a book of formats 1 to 7 has, as it is converted: the sources that `approvals.json` allows at just the path the book has, the folders, and the names of Photos. What
    /// is known here already counts for more, and a source without a grant gets no entry: it was not approved, and is not now.
    public mutating func take(paths: [String: String], photos locals: [String: String]) {
        for (key, path) in paths where entries[key] == nil { if let grant = grant(key, at: path) { self.grant(URL(fileURLWithPath: path), to: key, accept: grant.accept) } }
        for folder in folders where !chosen.contains(where: { $0.path == folder.path }) { chosen.append(FileBookmark(URL(fileURLWithPath: folder.path, isDirectory: true))) }
        chosen = Array(chosen.suffix(Self.keptFolders))
        photos.merge(locals) { own, _ in own }
        granted = [:]
    }

    // MARK: What is known

    /// The folders in which the user had originals looked for, the latest last.
    public var folders: [FileBookmark] { granted.filter { $0.key.hasPrefix(Self.folderPrefix) }.map(\.value.place).sorted { $0.path < $1.path }.filter { one in !chosen.contains { $0.path == one.path } } + chosen }
    /// The types that a parameter file was approved with; nil for one that never was.
    public func accept(_ key: String) -> [String]? { (entries[key] ?? granted[key])?.accept }
    /// The approval of a source. `path`: where the book itself says it is, which only one of formats 1 to 7 does.
    public func allowed(_ key: String, at path: String?) -> Entry? { entries[key] ?? path.flatMap { grant(key, at: $0) } }
    private func grant(_ key: String, at path: String) -> Entry? { granted[key].flatMap { $0.place.path.utf8.elementsEqual(path.utf8) ? $0 : nil } }
    /// The last known path of a source, for display.
    public func path(of key: String) -> String? { entries[key]?.place.path }
}
