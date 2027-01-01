/// What a book of formats 1 to 7 says of the Mac that wrote it, which the newest format has no place for. It is handed to `SourceLocations`, and to nothing else.
public struct LegacyLocations: Equatable, Sendable {
    /// The absolute path of each linked source, by its key: `photo:<id>`, `markdown:<id>` or `file:<id>`.
    public var paths: [String: String]
    /// What this Mac's Photos calls a photo, by the ID of the photo.
    public var locals: [String: String]
    public init(paths: [String: String] = [:], locals: [String: String] = [:]) { (self.paths, self.locals) = (paths, locals) }
}

/// The way of a book from formats 1 to 7 to the newest (docs/decisions/0019-book-format-8-source-locations.md, section 4): a linked source keeps its name and loses its path, and a photo of Apple
/// Photos loses what one Mac calls it. It goes by the book alone, so two Macs make the same of the same book.
public enum LegacyConversion {
    /// The two files of a legacy book in the newest format, with every member in the place it had; nil if the book has it already.
    ///
    /// Read back, they are the book that the old files are, or this throws.
    public static func files(project: [UInt8], photos: [UInt8]) throws -> (project: [UInt8], photos: [UInt8], locations: LegacyLocations)? {
        let written = try BookSchema.readRecord(project, "project.json")
        guard BookSchema.isLegacy(written) else { return nil }
        let before = try BookSchema.load(project: project, photos: photos)
        let index = try BookSchema.readRecord(photos, "photos.json")
        let new = converted(project: written, photos: index)
        let made = (project: JSONText.file(new.project), photos: JSONText.file(new.photos))
        let after = try BookSchema.load(project: made.project, photos: made.photos)
        guard after.project == before.project, after.photos == before.photos, new.locations == before.locations else {
            throw DocumentError("The book cannot be saved in the new format without changing it.")
        }
        return (made.project, made.photos, new.locations)
    }

    static func converted(_ book: LegacyBook) throws -> BookManifests {
        let new = converted(project: book.project, photos: book.photos)
        return BookManifests(project: try BookSchema.parseProject(new.project), photos: try BookSchema.parsePhotos(new.photos), locations: new.locations)
    }
    /// The change alone, of files that nobody has checked.
    static func converted(project: Record, photos: Record) -> BookManifests {
        var locations = LegacyLocations()
        // No version of these formats knew `requires`, so whoever wrote it meant something else than the newest format does, by which the book could not be opened. It stays, under a name that says nothing here.
        var other = "legacyRequires"
        while project.has(other) { other += "_" }
        var project = project.has("requires") ? Record(project.fields.map { ($0.key == "requires" ? other : $0.key, $0.value) }) : project
        project["schemaVersion"] = .number(Double(BookSchema.newestFormat))
        for (section, kind) in [("texts", "markdown"), ("files", "file")] {
            guard let entries = project[section]?.record?.fields else { continue }
            project[section] = .record(entries.map { id, entry in (id, reference(entry) { locations.paths[kind + ":" + id] = $0 }) })
        }
        let index = Record(photos.fields.map { id, entry in
            guard let photo = entry.record else { return (id, entry) }
            if let cloud = LegacyLocator(photo), case .photos(_, let local?, _) = cloud { locations.locals[id] = local }
            return (id, .record(self.photo(photo) { locations.paths["photo:" + id] = $0 }))
        })
        return BookManifests(project: project, photos: index, locations: locations)
    }

    /// Whether a path leads out of the book. One without `linked` is of a book made by hand: no version ever read it, and here it is a linked source that nobody has approved.
    private static func isElsewhere(_ path: String, _ entry: Record?) -> Bool { entry?["linked"]?.bool == true || path.begins(with: "/") }
    private static func reference(_ entry: Value, _ found: (String) -> Void) -> Value {
        guard let path = entry.string ?? entry.record?.string("path"), isElsewhere(path, entry.record) else {
            // Whatever else than `true` was there said nothing, and would say that it is linked now.
            guard let object = entry.record, object.has("linked") else { return entry }
            return .record(Record(object.fields.filter { $0.key != "linked" }))
        }
        found(path)
        return .record(linked(entry.record ?? Record([("path", entry)]), at: path))
    }
    private static func photo(_ entry: Record, _ found: (String) -> Void) -> Record {
        var entry = entry
        if let path = entry.string("path"), isElsewhere(path, entry) {
            found(path)
            entry = linked(entry, at: path)
        } else if entry["linked"]?.bool != nil { entry = Record(entry.fields.filter { $0.key != "linked" }) }
        if let photos = entry["photos"]?.record, photos.has("local") {
            entry["photos"] = .record(Record(photos.fields.filter { $0.key != "local" }))
        }
        return entry
    }
    /// `linked` stands where the first of the two members was.
    private static func linked(_ entry: Record, at path: String) -> Record {
        var isWritten = false
        return Record(entry.fields.compactMap { key, value in
            guard key == "path" || key == "linked" else { return (key, value) }
            defer { isWritten = true }
            return isWritten ? nil : ("linked", .record(SourceLocator.linkedMembers(at: path)))
        })
    }
}
