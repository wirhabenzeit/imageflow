/// Where a photo comes from, as its entry in photos.json records it: a file in the book, a linked file, a picture of a Lightroom catalog or of Apple Photos. Where a linked file is on this Mac,
/// or what this Mac calls a photo of Apple Photos, the book does not say (docs/decisions/0019-book-format-8-source-locations.md).
enum SourceLocator {
    case package(path: String)
    /// What the entry has under `linked`: a `name`, and what a newer version may have put there.
    case linked(Record)
    case lightroom(catalog: String, uuid: String, name: String?)
    case photos(cloud: String, name: String?)

    /// A file that is linked at `path`.
    static func linked(at path: String) -> SourceLocator { .linked(linkedMembers(at: path)) }
    /// What the entry of a photo, a text or a file has under `linked`. `old`: what it had, of which the members of a newer version stay.
    static func linkedMembers(at path: String, over old: Record? = nil) -> Record {
        var members = old ?? Record()
        members["name"] = label(of: path).map(Value.string)
        return members
    }

    /// nil for an entry that names no source this version knows.
    init?(_ entry: Record) {
        if let linked = entry["linked"]?.record { self = .linked(linked) }
        else if let path = entry.string("path") { self = .package(path: path) }
        else if let value = entry["lightroom"]?.record, let catalog = Self.lightroomID(value["catalog"]), let uuid = Self.lightroomID(value["uuid"]) {
            self = .lightroom(catalog: catalog, uuid: uuid, name: Self.name(value["name"]))
        } else if let value = entry["photos"]?.record, let cloud = Self.photosID(value["cloud"]) {
            self = .photos(cloud: cloud, name: Self.name(value["name"]))
        } else { return nil }
    }

    /// The keys of an entry that record a source of this kind.
    var fields: Set<ExactString> {
        switch self {
        case .package: return ["path"]
        case .linked: return ["linked"]
        case .lightroom: return ["lightroom"]
        case .photos: return ["photos"]
        }
    }
    /// The entry's field that records this source.
    var written: (String, Value) {
        func values(_ pairs: [(String, String?)]) -> Value { .record(pairs.compactMap { key, value in value.map { (key, .string($0)) } }) }
        switch self {
        case .package(let path): return ("path", .string(path))
        case .linked(let members): return ("linked", .record(members))
        case .lightroom(let catalog, let uuid, let name): return ("lightroom", values([("catalog", catalog), ("uuid", uuid), ("name", name)]))
        case .photos(let cloud, let name): return ("photos", values([("cloud", cloud), ("name", name)]))
        }
    }
    /// `relocatedEntry`: `entry` with its own source replaced by this one.
    func relocating(_ entry: Record) -> Record {
        let own = SourceLocator(entry)?.fields ?? []
        return Record(entry.fields.filter { !own.contains(ExactString($0.key)) } + [written])
    }

    /// What a book calls the original at `path`: its file name, by either separator, as one line of at most 255 UTF-16 units; nil if nothing is left of it. A function of the path alone, so
    /// that every Mac converts a book alike.
    static func label(of path: String) -> String? {
        let last = path.utf8.split { $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: "\\") }.last.map { String(Substring($0)) } ?? ""
        var name = "", units = 0
        for character in last {
            let shown = String(String.UnicodeScalarView(character.unicodeScalars.map { $0.properties.generalCategory == .control ? "-" : $0 }))
            units += shown.utf16.count
            if units > 255 { break }
            name += shown
        }
        return name.isEmpty ? nil : name
    }

    /// An ID of a library: letters, digits and `others`, beginning with a letter or digit.
    struct LibraryID: Sendable {
        let length: ClosedRange<Int>, others: String
        func read(_ value: Value?) -> String? {
            guard let id = value?.string, length.contains(id.utf8.count), let first = id.utf8.first, isLetterOrDigit(first),
                  id.utf8.allSatisfy({ isLetterOrDigit($0) || others.utf8.contains($0) }) else { return nil }
            return id
        }
        var says: Value { Says.only("string", [("minLength", .number(Double(length.lowerBound))), ("maxLength", .number(Double(length.upperBound))), ("is", .string("letters, digits and " + others))]) }
    }
    static let lightroomForm = LibraryID(length: 8...64, others: "-"), photosForm = LibraryID(length: 8...200, others: ":/+=_.-")
    static func lightroomID(_ value: Value?) -> String? { lightroomForm.read(value) }
    static func photosID(_ value: Value?) -> String? { photosForm.read(value) }

    /// What `init` needs of an entry, for `DescribedShape`: one of these. A name that is not one is as none.
    static let says = Says.either([says("linked", []), says("path", []), saysLightroom, says("photos", [("cloud", photosForm.says, "refused"), saysName])])
    static let saysLightroom = says("lightroom", [("catalog", lightroomForm.says, "refused"), ("uuid", lightroomForm.says, "refused"), saysName])
    static let saysName = (key: "name", says: Says.text("name of a source"), missing: "left out")
    static func says(_ key: String, _ fields: [(key: String, says: Value, missing: String)]) -> Value {
        .record([(key, fields.isEmpty ? .string("as above") : Says.object(fields, unknown: "kept"))])
    }
    /// One line without separators, of at most 255 UTF-16 units; empty is none.
    static func name(_ value: Value?) -> String? {
        guard let name = value?.string, (1...255).contains(name.utf16.count), !name.utf8.contains(where: { $0 < 0x20 || $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: "\\") }) else { return nil }
        return name
    }
}
