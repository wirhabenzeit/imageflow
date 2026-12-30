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
    /// Where a source was by the book of formats 1 to 7 that was converted, of those that nobody had approved: never read, and nothing but a hint for Locate Folder…, which approves what is in the folder at
    /// its own place. Kept apart from `entries`, as an entry is an approval.
    public private(set) var unapproved: [String: String] = [:]
    /// Of the entries that `take` has made before a conversion: the path that the book had then. If that conversion did not happen, the book may name another file by now, as ImageFlow 1.1 knows nothing of
    /// this file: the entry counts only as long as the book has that path. After the conversion it is one like any other (`settle`). So with `photos`, each under `photos:<id>`.
    private var prepared: [String: String] = [:]
    /// Whether something in the file could not be read, and is lost when it is written anew.
    public private(set) var isIncomplete = false
    /// What `approvals.json` allows, from a book in one of the formats 1 to 7. Only read, and only asked where there is no entry here.
    private var granted: [String: Entry] = [:]

    public static let fileName = "locations.json"
    private static let version = 1, keptFolders = 8, folderPrefix = "folder:", photosPrefix = "photos:"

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
    private struct File: Codable { var version: Int, sources: [String: Place]?, folders: [Place]?, photos: [String: Photo]?, unapproved: [String: String]?, prepared: [String: String]? }

    /// `file`: `locations.json`, nil where there is none. What cannot be read in it is passed over, each entry by itself. `approvals`: `approvals.json`, by which a source is allowed at just the path that a
    /// book of formats 1 to 7 has. For any other book see `takeGrants`.
    public init(_ file: Data?, approvals: Data? = nil) throws {
        if let file {
            guard let read = try? JSONSerialization.jsonObject(with: file) as? [String: Any], let version = read["version"] as? Int else { throw Problem.damaged }
            guard version <= Self.version else { throw Problem.newer }
            var isIncomplete = false
            func whole<T>(_ value: T?) -> T? {
                if value == nil { isIncomplete = true }
                return value
            }
            func members(_ name: String) -> [String: Any] { read[name].flatMap { whole($0 as? [String: Any]) } ?? [:] }
            // Without its bookmark an entry would allow whatever is at the path by now: it has to be read whole.
            func place(_ value: Any) -> Entry? {
                guard let place = value as? [String: Any], let path = place["path"] as? String else { return nil }
                let bookmark = (place["bookmark"] as? String).flatMap { Data(base64Encoded: $0) }, accept = place["accept"] as? [String]
                guard (place["bookmark"] == nil) == (bookmark == nil), (place["accept"] == nil) == (accept == nil) else { return nil }
                return Entry(place: FileBookmark(data: bookmark, path: path), accept: accept)
            }
            entries = members("sources").compactMapValues { whole(place($0)) }
            chosen = (read["folders"].flatMap { whole($0 as? [Any]) } ?? []).compactMap { whole(place($0))?.place }
            photos = members("photos").compactMapValues { whole(($0 as? [String: Any])?["local"] as? String) }
            unapproved = members("unapproved").compactMapValues { whole($0 as? String) }
            prepared = members("prepared").compactMapValues { whole($0 as? String) }
            self.isIncomplete = isIncomplete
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
        return try! encoder.encode(File(version: Self.version, sources: entries.mapValues(place), folders: chosen.map { place(Entry(place: $0, accept: nil)) }, photos: photos.mapValues(Photo.init),
                                        unapproved: unapproved.isEmpty ? nil : unapproved, prepared: prepared.isEmpty ? nil : prepared))
    }

    // MARK: What the user did

    /// The user chose this file for the source.
    public mutating func grant(_ url: URL, to key: String, accept: [String]? = nil) { (entries[key], unapproved[key], prepared[key]) = (Entry(place: FileBookmark(url), accept: accept), nil, nil) }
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
    public mutating func note(photos: [String: String]) {
        self.photos.merge(photos) { _, new in new }
        for id in photos.keys { prepared[Self.photosPrefix + id] = nil }
    }

    /// Takes over what a book of formats 1 to 7 has, as it is converted: the sources that `approvals.json` allows at just the path the book has, the folders, and the names of Photos. What
    /// is known here already counts for more, but not what was taken for a conversion that did not happen (`prepared`). A source without a grant gets no entry: it was not approved, and is not now. Only
    /// where it was is kept.
    public mutating func take(paths: [String: String], photos locals: [String: String]) {
        for (key, was) in prepared {
            let photo = key.hasPrefix(Self.photosPrefix) ? String(key.dropFirst(Self.photosPrefix.count)) : nil, now = photo.map { locals[$0] } ?? paths[key]
            if now.map({ $0.utf8.elementsEqual(was.utf8) }) ?? false { continue }
            if let photo { photos[photo] = nil } else { entries[key] = nil }
            prepared[key] = nil
        }
        for (key, path) in paths where entries[key] == nil {
            if let grant = grant(key, at: path) {
                self.grant(URL(fileURLWithPath: path), to: key, accept: grant.accept)
                prepared[key] = path
            } else if path.hasPrefix("/") { unapproved[key] = path }
        }
        for folder in folders where !chosen.contains(where: { $0.path == folder.path }) { chosen.append(FileBookmark(URL(fileURLWithPath: folder.path, isDirectory: true))) }
        chosen = Array(chosen.suffix(Self.keptFolders))
        for (id, local) in locals where photos[id] == nil { (photos[id], prepared[Self.photosPrefix + id]) = (local, local) }
        granted = [:]
    }

    /// The book is converted: from now on what was taken for that is known like anything else, also where older manifests come back. Returns whether that is new.
    @discardableResult public mutating func settle() -> Bool {
        defer { prepared = [:] }
        return !prepared.isEmpty
    }

    /// Takes over what `approvals.json` allows a book of format 8 and is not here: the book was converted by another Mac or program while it was closed here, or before the user said that it is the book
    /// whose state this is. `names`: what the book calls the files of its linked sources, by their keys.
    ///
    /// The path that the grant had to agree with is in the book no more. A grant is still one that the user gave this book for this source, so no file is read that they did not choose for it. But
    /// the source may be linked to another file since, on another Mac: so the file has to have the name that the book gives, which every conversion took from the path. Where the path that the
    /// book had is known and was not approved (`unapproved`), that decides, as it did before. `follows`: whether to make bookmarks, which blocks; without one the path counts, as it did in the older formats.
    public mutating func takeGrants(for names: [String: String], follows: Bool) {
        for (key, name) in names where entries[key] == nil {
            guard let own = granted[key], unapproved[key].map({ $0.utf8.elementsEqual(own.place.path.utf8) }) ?? Self.isName(name, of: own.place.path) else { continue }
            entries[key] = follows ? Entry(place: FileBookmark(URL(fileURLWithPath: own.place.path)), accept: own.accept) : own
        }
    }
    /// Whether a book calls the file at `path` so: `SourceLocator.label` of the book's core, which puts a hyphen for a control character and cuts what is longer than 255 units.
    public static func isName(_ name: String, of path: String) -> Bool {
        let last = path.utf8.split { $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: "\\") }.last.map { String(Substring($0)) } ?? ""
        let shown = String(String.UnicodeScalarView(last.unicodeScalars.map { $0.properties.generalCategory == .control ? "-" : $0 }))
        return !name.isEmpty && (shown == name || shown.utf16.count > 255 && shown.hasPrefix(name))
    }

    /// What another book may know from the start that has the sources in `names`, each called so there: where they are, and nothing else. `own`: what the book calls its sources whose state this is; an entry
    /// for one that it has no more counts if its file has the name.
    public func shared(with names: [String: String], own: [String: String]) -> SourceLocations {
        var shared = SourceLocations()
        shared.entries = entries.filter { key, entry in
            guard let name = names[key] else { return false }
            return own[key].map { $0.utf8.elementsEqual(name.utf8) } ?? Self.isName(name, of: entry.place.path)
        }
        return shared
    }

    // MARK: What is known

    /// The folders in which the user had originals looked for, the latest last.
    public var folders: [FileBookmark] { granted.filter { $0.key.hasPrefix(Self.folderPrefix) }.map(\.value.place).sorted { $0.path < $1.path }.filter { one in !chosen.contains { $0.path == one.path } } + chosen }
    /// The types that a parameter file was approved with; nil for one that never was.
    public func accept(_ key: String) -> [String]? { (entries[key] ?? granted[key])?.accept }
    /// The approval of a source. `path`: where the book itself says it is, which only one of formats 1 to 7 does.
    public func allowed(_ key: String, at path: String?) -> Entry? {
        guard let path else { return entries[key] }
        if let entry = entries[key], prepared[key].map({ $0.utf8.elementsEqual(path.utf8) }) ?? true { return entry }
        return grant(key, at: path)
    }
    private func grant(_ key: String, at path: String) -> Entry? { granted[key].flatMap { $0.place.path.utf8.elementsEqual(path.utf8) ? $0 : nil } }
    /// The last known path of a source, for display.
    public func path(of key: String) -> String? { entries[key]?.place.path }
}
