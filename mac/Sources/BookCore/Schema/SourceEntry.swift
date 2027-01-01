/// Where the original of a photo, text or file is.
public enum SourceProvider: String, Codable, CaseIterable, Sendable {
    /// In the book's folder.
    case package
    /// A file outside of it.
    case linked
    case lightroom, photos
}

/// One of a book's sources as its pages are told of it (`sourceEntries` of src/source-locations.ts).
public struct SourceEntry {
    public enum Kind: String, Sendable { case photo, markdown, file }
    public let kind: Kind, id: String
    /// Nil for one this version does not know.
    public let provider: SourceProvider?
    /// Of a file in the book: where it is in the book's folder.
    public let path: String?
    /// What the book calls its file, or else its ID.
    public let name: String
    public var isLinked: Bool { provider == .linked }
    /// `photo:<id>`, `markdown:<id>` or `file:<id>`.
    public var key: String { kind.rawValue + ":" + id }
    /// `key`, `kind`, `id` and `name`, and where it is.
    public let fields: [(String, Value)]

    /// Those of a book that `BookSchema.load` read.
    public static func all(of book: BookManifests) -> [SourceEntry] {
        book.photos.fields.map { SourceEntry(photo: $0.key, $0.value.record ?? Record()) }
            + (book.project["texts"]?.record?.fields ?? []).map { SourceEntry(.markdown, $0.key, $0.value) }
            + (book.project["files"]?.record?.fields ?? []).map { SourceEntry(.file, $0.key, $0.value) }
    }

    private init(photo id: String, _ entry: Record) {
        let locator = SourceLocator(entry)
        var named: String?, provider: SourceProvider?, path: String?, own: [(String, Value)] = []
        switch locator {
        case .package(let place): (provider, path, own) = (.package, place, [("path", .string(place))])
        // The pages ask for a path to name it by. It leads nowhere.
        case .linked(let members):
            named = SourceLocator.name(members["name"])
            (provider, own) = (.linked, [("path", .string(named ?? id))])
        case .lightroom(let catalog, let uuid, let name):
            (provider, named, own) = (.lightroom, name, [("catalog", .string(catalog)), ("uuid", .string(uuid))] + (name.map { [("name", .string($0))] } ?? []))
        case .photos(let cloud, let name):
            (provider, named) = (.photos, name)
            own = [("cloud", .string(cloud))] + (name.map { [("name", .string($0))] } ?? [])
        case nil: break
        }
        (kind, self.id, self.provider, self.path, name) = (.photo, id, provider, path, (path ?? named).map(BookSources.readable) ?? id)
        fields = [("key", .string("photo:" + id)), ("kind", .string("photo")), ("id", .string(id)), ("locator", .record([("provider", .string(provider?.rawValue ?? "unknown"))] + own)),
                  ("name", .string(name))]
    }
    private init(_ kind: Kind, _ id: String, _ entry: Value) {
        let own = entry.string ?? entry.record?.string("path"), path = own ?? SourceLocator.name(entry.record?["linked"]?.record?["name"]) ?? id, isLinked = own == nil
        (self.kind, self.id, self.provider, self.path, name) = (kind, id, isLinked ? .linked : .package, own, path)
        fields = [("key", .string(kind.rawValue + ":" + id)), ("kind", .string(kind.rawValue)), ("id", .string(id)), ("path", .string(path)), ("linked", .bool(isLinked)),
                  ("name", .string(BookSources.readable(path)))]
    }
}

extension BookManifests {
    /// The two files as the pages read them (src/project.ts), which know formats 1 to 7: a linked source has a `path` there, and `linked: true`. The path is the one of its `SourceEntry`: a name that leads
    /// nowhere. `bookOf` of viewer/sync-format.ts does the same for the web viewer.
    public var forPages: (project: Record, photos: Record) {
        func entries(_ all: Record) -> Record {
            Record(all.fields.map { id, entry in
                guard let own = entry.record, let linked = own["linked"]?.record else { return (id, entry) }
                let members = own.fields.flatMap { key, value in
                    key == "linked" ? [("path", Value.string(SourceLocator.name(linked["name"]) ?? id)), ("linked", .bool(true))] : [(key, value)]
                }
                return (id, .record(Record(members)))
            })
        }
        var project = project
        for section in ["texts", "files"] { if let all = project[section]?.record { project[section] = .record(entries(all)) } }
        return (project, entries(photos))
    }
}
