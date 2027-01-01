/// How the manifests of a book of formats 1 to 7 go into a snapshot of version 2 of the sync format and come out of it (`portableManifests` and `projectManifests` of src/sync-snapshot.ts): one
/// Mac's folders never reach another. A book of the newest format goes as it is, and has no need of any of this.
public enum PortableManifests {
    /// What a snapshot carries: a linked path becomes its file name, nothing else changes.
    public static func portable(project: Record, photos: Record) -> (project: Record, photos: Record) {
        (relinked(project) { _, _, path in fileName(of: path) }, mapped(photos) { _, photo in LegacyLocator.shared(photo) })
    }

    /// What this Mac writes when it takes a snapshot: what is linked here too keeps its own path, and what is not gets one
    /// that leads nowhere until the user locates it. The caller reads the result with `LegacySchema`.
    public static func adopted(project: Record, photos: Record, here: LegacyBook?) -> (project: Record, photos: Record) {
        (relinked(project) { section, id, path in linkedPath(here?.project[section]?.record?[id]) ?? unlocatedPath(path) },
         mapped(photos) { id, photo in LegacyLocator.adopted(photo, here: here?.photos[id]?.record) })
    }

    /// The path of a linked reference; nil for any other.
    private static func linkedPath(_ reference: Value?) -> String? { reference?.record.flatMap { $0["linked"]?.bool == true ? $0.string("path") : nil } }
    private static func relinked(_ project: Record, _ path: (_ section: String, _ id: String, String) -> String) -> Record {
        var copy = project
        for section in ["texts", "files"] {
            copy[section] = .record((project[section]?.record?.fields ?? []).map { id, reference in
                guard let linked = reference.record, let own = linkedPath(reference) else { return (id, reference) }
                var moved = linked
                moved["path"] = .string(path(section, id, own))
                return (id, .record(moved))
            })
        }
        return copy
    }
    private static func mapped(_ photos: Record, _ change: (String, Record) -> Record) -> Record {
        Record(photos.fields.map { id, photo in (id, photo.record.map { .record(change(id, $0)) } ?? photo) })
    }

    // MARK: Paths

    /// `fileNameOf`: the last part of a path, with either separator.
    static func fileName(of path: String) -> String {
        path.utf8.split { $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: "\\") }.last.map { String(Substring($0)) } ?? ""
    }
    /// Where a linked source points that came from another Mac, until it is located here.
    public static let unlocatedRoot = "/imageflow-unlocated/"
    static func unlocatedPath(_ path: String) -> String {
        let name = String(decoding: fileName(of: path).utf8.map { $0 < 0x20 ? UInt8(ascii: "-") : $0 }, as: UTF8.self)
        return unlocatedRoot + (name.isEmpty ? "original" : name)
    }
}

extension LegacyLocator {
    /// `rewritten`: an entry with other fields in place of those that record its source; whatever else it holds stays.
    private static func rewritten(_ entry: Record, _ fields: (LegacyLocator) -> [(String, Value)]) -> Record {
        guard let locator = LegacyLocator(entry) else { return entry }
        let own = Set(locator.written.map { ExactString($0.0) })
        return Record(entry.fields.filter { !own.contains(ExactString($0.key)) } + fields(locator))
    }
    /// `portableEntry`: a photo as the revision counts it, equal on every Mac.
    static func portable(_ entry: Record) -> Record {
        rewritten(entry) { locator in
            switch locator {
            case .package: return locator.written
            case .linked: return [("linked", .bool(true))]
            case .lightroom(let catalog, let uuid, _): return LegacyLocator.lightroom(catalog: catalog, uuid: uuid, name: nil).written
            case .photos(let cloud, _, _): return LegacyLocator.photos(cloud: cloud, local: nil, name: nil).written
            }
        }
    }
    /// `sharedEntry`: a photo as a snapshot carries it.
    static func shared(_ entry: Record) -> Record {
        rewritten(entry) { locator in
            switch locator {
            case .package, .lightroom: return locator.written
            case .linked(let path): return LegacyLocator.linked(path: PortableManifests.fileName(of: path)).written
            case .photos(let cloud, _, let name): return LegacyLocator.photos(cloud: cloud, local: nil, name: name).written
            }
        }
    }
    /// `adoptedEntry`: a photo of a snapshot as this Mac writes it, which had it as `here`.
    static func adopted(_ entry: Record, here: Record?) -> Record {
        let own = here.flatMap(LegacyLocator.init)
        return rewritten(entry) { locator in
            switch (locator, own) {
            case (.linked, .linked?): return own?.written ?? []
            case (.linked(let path), _): return LegacyLocator.linked(path: PortableManifests.unlocatedPath(path)).written
            case (.photos(let cloud, _, let name), .photos(let same, let local?, _)?) where sameBytes(cloud, same): return LegacyLocator.photos(cloud: cloud, local: local, name: name).written
            default: return locator.written
            }
        }
    }
}
