/// Where a photo comes from as book formats 1 to 7 record it (src/source-locator.ts), which is also how version 2 of the sync format does. Only what reads such a book, merges it or syncs it
/// knows this one; everything else has `SourceLocator`.
enum LegacyLocator {
    case package(path: String)
    case linked(path: String)
    case lightroom(catalog: String, uuid: String, name: String?)
    case photos(cloud: String, local: String?, name: String?)

    /// `readLocator`: nil for an entry that names no source this version knows.
    init?(_ entry: Record) {
        if let path = entry.string("path") {
            self = entry["linked"]?.bool == true ? .linked(path: path) : .package(path: path)
        } else if let value = entry["lightroom"]?.record, let catalog = SourceLocator.lightroomID(value["catalog"]), let uuid = SourceLocator.lightroomID(value["uuid"]) {
            self = .lightroom(catalog: catalog, uuid: uuid, name: SourceLocator.name(value["name"]))
        } else if let value = entry["photos"]?.record, let cloud = SourceLocator.photosID(value["cloud"]) {
            self = .photos(cloud: cloud, local: SourceLocator.photosID(value["local"]), name: SourceLocator.name(value["name"]))
        } else { return nil }
    }

    /// What `init` needs of an entry, as in `SourceLocator.says`.
    static let says = Says.either([SourceLocator.says("path", []), SourceLocator.saysLightroom,
                                   SourceLocator.says("photos", [("cloud", SourceLocator.photosForm.says, "refused"), ("local", SourceLocator.photosForm.says, "left out"), SourceLocator.saysName])])

    /// Whether both name one picture of a library. Its name there, and what this Mac calls it, may differ.
    func isSamePicture(as other: LegacyLocator) -> Bool {
        switch (self, other) {
        case (.lightroom(let catalog, let uuid, _), .lightroom(let otherCatalog, let otherUUID, _)): return sameBytes(catalog, otherCatalog) && sameBytes(uuid, otherUUID)
        case (.photos(let cloud, _, _), .photos(let otherCloud, _, _)): return sameBytes(cloud, otherCloud)
        default: return false
        }
    }

    /// The keys of an entry that record a source of this kind.
    var fields: Set<ExactString> {
        switch self {
        case .package, .linked: return ["path", "linked"]
        case .lightroom: return ["lightroom"]
        case .photos: return ["photos"]
        }
    }
    /// The entry's fields that record this source, in the order the app writes them.
    var written: [(String, Value)] {
        func values(_ pairs: [(String, String?)]) -> Value { .record(pairs.compactMap { key, value in value.map { (key, .string($0)) } }) }
        switch self {
        case .package(let path): return [("path", .string(path))]
        case .linked(let path): return [("path", .string(path)), ("linked", .bool(true))]
        case .lightroom(let catalog, let uuid, let name): return [("lightroom", values([("catalog", catalog), ("uuid", uuid), ("name", name)]))]
        case .photos(let cloud, let local, let name): return [("photos", values([("cloud", cloud), ("local", local), ("name", name)]))]
        }
    }
    /// `relocatedEntry`: `entry` with its own source replaced by this one.
    func relocating(_ entry: Record) -> Record {
        let own = LegacyLocator(entry)?.fields ?? []
        return Record(entry.fields.filter { !own.contains(ExactString($0.key)) } + written)
    }
}
