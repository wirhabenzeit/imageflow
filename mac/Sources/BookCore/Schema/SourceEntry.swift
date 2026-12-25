/// One of a book's sources as its pages are told of it (`sourceEntries` of src/source-locations.ts).
public struct SourceEntry {
    public enum Kind: String, Sendable { case photo, markdown, file }
    public let kind: Kind, id: String
    /// `package`, `linked`, `lightroom` or `photos`; nil for one this version does not know.
    public let provider: String?
    /// Of a file: where it is.
    public let path: String?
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
        case .linked(let place): (provider, path, own) = ("linked", place, [("path", .string(place))])
        case .lightroom(let catalog, let uuid, let name):
            (provider, named, own) = ("lightroom", name, [("catalog", .string(catalog)), ("uuid", .string(uuid))] + (name.map { [("name", .string($0))] } ?? []))
        case .photos(let cloud, let local, let name):
            (provider, named) = ("photos", name)
            own = [("cloud", .string(cloud))] + (local.map { [("local", .string($0))] } ?? []) + (name.map { [("name", .string($0))] } ?? [])
        case nil: break
        }
        (kind, self.id, self.provider, self.path) = (.photo, id, provider, path)
        fields = [("key", .string("photo:" + id)), ("kind", .string("photo")), ("id", .string(id)), ("locator", .record([("provider", .string(provider ?? "unknown"))] + own)),
                  ("name", .string(path.map(BookSources.readable) ?? named ?? id))]
    }
    private init(_ kind: Kind, _ id: String, _ entry: JSON) {
        let path = entry.string ?? entry.object?.string("path") ?? "", isLinked = entry.object?["linked"]?.bool == true
        (self.kind, self.id, self.provider, self.path) = (kind, id, isLinked ? "linked" : "package", path)
        fields = [("key", .string(kind.rawValue + ":" + id)), ("kind", .string(kind.rawValue)), ("id", .string(id)), ("path", .string(path)), ("linked", .bool(isLinked)),
                  ("name", .string(BookSources.readable(path)))]
    }
}
