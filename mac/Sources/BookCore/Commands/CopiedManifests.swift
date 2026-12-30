import Foundation

/// A source of a book that its copy has as a file of its own (`reference` and `copyProvided` of desktop/source-actions.ts).
public struct CollectedSource: Equatable, Sendable {
    public enum Kind: String, Sendable { case photo, text, file }
    public let kind: Kind, id: String
    public var key: String { kind.rawValue + ":" + id }
    /// In the folder of the copy.
    public let path: String
    /// What its library says of a photo, which the copy has to say itself from now on: where the book says something else that stays.
    public let title: String?, caption: String?
    public init(_ kind: Kind, id: String, path: String, title: String? = nil, caption: String? = nil) { (self.kind, self.id, self.path, self.title, self.caption) = (kind, id, path, title, caption) }
}

/// `project.json` and `photos.json` of a copy, in the format that the book has: a copy of a legacy book is one, too.
public enum CopiedManifests {
    /// The sources of a book that are not files in its folder, by `<kind>:<id>`.
    public static func elsewhere(project: Data, photos: Data) throws -> Set<String> {
        guard let project = try JSONParser.parse(project).object, let photos = try JSONParser.parse(photos).object else { throw CommandError("INVALID_BOOK", "The book cannot be read.") }
        let isLegacy = BookSchema.isLegacy(.object(project))
        func isLinked(_ entry: JObject?) -> Bool { isLegacy ? entry?["linked"]?.bool == true : entry?.has("linked") == true }
        func linked(_ list: JObject?, _ kind: CollectedSource.Kind) -> [String] { (list?.entries ?? []).filter { isLinked($0.value.object) }.map { kind.rawValue + ":" + $0.key } }
        let ofPhotos = photos.entries.compactMap { entry -> String? in
            guard let photo = entry.value.object, photo.string("path") != nil, !isLinked(photo) else { return "photo:" + entry.key }
            return nil
        }
        return Set(ofPhotos + linked(project.object("texts"), .text) + linked(project.object("files"), .file))
    }

    /// `title`: the book's own, if nil. With `collected` all sources of the copy are in its folder, and what is imported later is copied, too.
    public static func of(project: Data, photos: Data, title: String?, collected: [CollectedSource]?) throws -> (project: Data, photos: Data) {
        guard let project = try JSONParser.parse(project).object, let photos = try JSONParser.parse(photos).object else { throw CommandError("INVALID_BOOK", "The book cannot be read.") }
        if let title { project["title"] = .string(title) }
        guard let collected else { return (Data(JSONText.file(project)), Data(JSONText.file(photos))) }
        let isLegacy = BookSchema.isLegacy(.object(project))
        for source in collected {
            guard source.kind != .photo else {
                guard let entry = photos.object(source.id) else { continue }
                let own = isLegacy ? LegacyLocator.package(path: source.path).relocating(entry) : SourceLocator.package(path: source.path).relocating(entry)
                for (key, value) in [("title", source.title), ("caption", source.caption)] { if let value, !own.has(key) { own[key] = .string(value) } }
                photos[source.id] = .object(own)
                continue
            }
            guard let list = project.object(source.kind == .text ? "texts" : "files"), let old = list[source.id] else { continue }
            // `relocatedReference`
            let kept = (old.object?.entries ?? []).filter { !["path", "linked"].contains($0.key) }
            list[source.id] = kept.isEmpty ? .string(source.path) : .object(JObject(kept + [("path", .string(source.path))]))
        }
        project["importMode"] = .string("copy")
        return (Data(JSONText.file(isLegacy ? LegacySchema.withFormat(project, photos) : project)), Data(JSONText.file(photos)))
    }
}
