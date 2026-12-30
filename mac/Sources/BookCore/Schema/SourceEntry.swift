/// One of a book's sources as its pages are told of it (`sourceEntries` of src/source-locations.ts).
public struct SourceEntry {
    public enum Kind: String, Sendable { case photo, markdown, file }
    public let kind: Kind, id: String
    /// `package`, `linked`, `lightroom` or `photos`; nil for one this version does not know.
    public let provider: String?
    /// Of a file in the book: where it is in the book's folder.
    public let path: String?
    /// What the book calls its file, or else its ID.
    public let name: String
    public var isLinked: Bool { provider == "linked" }
    /// `photo:<id>`, `markdown:<id>` or `file:<id>`.
    public var key: String { kind.rawValue + ":" + id }
    /// `key`, `kind`, `id` and `name`, and where it is.
    public let fields: [(String, JSON)]

    /// Those of a book that `BookSchema.load` read.
    public static func all(of book: BookManifests) -> [SourceEntry] {
        book.photos.entries.map { SourceEntry(photo: $0.key, $0.value.object ?? JObject()) }
            + (book.project.object("texts")?.entries ?? []).map { SourceEntry(.markdown, $0.key, $0.value) }
            + (book.project.object("files")?.entries ?? []).map { SourceEntry(.file, $0.key, $0.value) }
    }

    private init(photo id: String, _ entry: JObject) {
        let locator = SourceLocator(entry)
        var named: String?, provider: String?, path: String?, own: [(String, JSON)] = []
        switch locator {
        case .package(let place): (provider, path, own) = ("package", place, [("path", .string(place))])
        // The pages ask for a path to name it by. It leads nowhere.
        case .linked(let members):
            named = SourceLocator.name(members["name"])
            (provider, own) = ("linked", [("path", .string(named ?? id))])
        case .lightroom(let catalog, let uuid, let name):
            (provider, named, own) = ("lightroom", name, [("catalog", .string(catalog)), ("uuid", .string(uuid))] + (name.map { [("name", .string($0))] } ?? []))
        case .photos(let cloud, let name):
            (provider, named) = ("photos", name)
            own = [("cloud", .string(cloud))] + (name.map { [("name", .string($0))] } ?? [])
        case nil: break
        }
        (kind, self.id, self.provider, self.path, name) = (.photo, id, provider, path, (path ?? named).map(BookSources.readable) ?? id)
        fields = [("key", .string("photo:" + id)), ("kind", .string("photo")), ("id", .string(id)), ("locator", .record([("provider", .string(provider ?? "unknown"))] + own)),
                  ("name", .string(name))]
    }
    private init(_ kind: Kind, _ id: String, _ entry: JSON) {
        let own = entry.string ?? entry.object?.string("path"), path = own ?? SourceLocator.name(entry.object?.object("linked")?["name"]) ?? id, isLinked = own == nil
        (self.kind, self.id, self.provider, self.path, name) = (kind, id, isLinked ? "linked" : "package", own, path)
        fields = [("key", .string(kind.rawValue + ":" + id)), ("kind", .string(kind.rawValue)), ("id", .string(id)), ("path", .string(path)), ("linked", .bool(isLinked)),
                  ("name", .string(BookSources.readable(path)))]
    }
}
