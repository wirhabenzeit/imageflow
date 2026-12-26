/// Where a photo comes from, as its entry in photos.json records it (src/source-locator.ts): a file in the book, a linked
/// file, a picture of a Lightroom catalog or of Apple Photos.
enum SourceLocator {
    case package(path: String)
    case linked(path: String)
    case lightroom(catalog: String, uuid: String, name: String?)
    case photos(cloud: String, local: String?, name: String?)

    /// `readLocator`: nil for an entry that names no source this version knows.
    init?(_ entry: JObject) {
        if let path = entry.string("path") {
            self = entry["linked"]?.bool == true ? .linked(path: path) : .package(path: path)
        } else if let value = entry.object("lightroom"), let catalog = Self.lightroomID(value["catalog"]), let uuid = Self.lightroomID(value["uuid"]) {
            self = .lightroom(catalog: catalog, uuid: uuid, name: Self.name(value["name"]))
        } else if let value = entry.object("photos"), let cloud = Self.photosID(value["cloud"]) {
            self = .photos(cloud: cloud, local: Self.photosID(value["local"]), name: Self.name(value["name"]))
        } else { return nil }
    }

    /// Whether both name one picture of a library. Its name there, and what this Mac calls it, may differ.
    func isSamePicture(as other: SourceLocator) -> Bool {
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
    var written: [(String, JSON)] {
        func values(_ pairs: [(String, String?)]) -> JSON { .record(pairs.compactMap { key, value in value.map { (key, .string($0)) } }) }
        switch self {
        case .package(let path): return [("path", .string(path))]
        case .linked(let path): return [("path", .string(path)), ("linked", .bool(true))]
        case .lightroom(let catalog, let uuid, let name): return [("lightroom", values([("catalog", catalog), ("uuid", uuid), ("name", name)]))]
        case .photos(let cloud, let local, let name): return [("photos", values([("cloud", cloud), ("local", local), ("name", name)]))]
        }
    }
    /// `relocatedEntry`: `entry` with its own source replaced by this one.
    func relocating(_ entry: JObject) -> JObject {
        let own = SourceLocator(entry)?.fields ?? []
        return JObject(entry.entries.filter { !own.contains(ExactString($0.key)) } + written)
    }

    /// `/^[A-Za-z0-9][A-Za-z0-9-]{7,63}$/`
    private static func lightroomID(_ value: JSON?) -> String? { id(value, 8...64, "-") }
    /// `/^[A-Za-z0-9][A-Za-z0-9:/+=_.-]{7,199}$/`
    private static func photosID(_ value: JSON?) -> String? { id(value, 8...200, ":/+=_.-") }
    private static func id(_ value: JSON?, _ length: ClosedRange<Int>, _ others: String) -> String? {
        guard let id = value?.string, length.contains(id.utf8.count), let first = id.utf8.first, isLetterOrDigit(first),
              id.utf8.allSatisfy({ isLetterOrDigit($0) || others.utf8.contains($0) }) else { return nil }
        return id
    }
    /// One line without separators, of at most 255 UTF-16 units; empty is none.
    private static func name(_ value: JSON?) -> String? {
        guard let name = value?.string, (1...255).contains(name.utf16.count), !name.utf8.contains(where: { $0 < 0x20 || $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: "\\") }) else { return nil }
        return name
    }
}
