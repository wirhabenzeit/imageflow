/// How the manifests of a book go into a snapshot and come out of it (`portableManifests` and `projectManifests` of
/// src/sync-snapshot.ts): one Mac's folders never reach another.
public enum PortableManifests {
    /// What a snapshot carries: a linked path becomes its file name, nothing else changes.
    public static func portable(project: JObject, photos: JObject) -> (project: JObject, photos: JObject) {
        (relinked(project) { _, _, path in fileName(of: path) }, mapped(photos) { _, photo in SourceLocator.shared(photo) })
    }

    /// What this Mac writes when it takes a snapshot: what is linked here too keeps its own path, and what is not gets one
    /// that leads nowhere until the user locates it. The caller reads the result with `BookSchema`.
    public static func adopted(project: JObject, photos: JObject, here: BookManifests?) -> (project: JObject, photos: JObject) {
        (relinked(project) { section, id, path in linkedPath(here?.project.object(section)?[id]) ?? unlocatedPath(path) },
         mapped(photos) { id, photo in SourceLocator.adopted(photo, here: here?.photos.object(id)) })
    }

    /// `new` with its members in the order that this Mac's file has them in, and what is new behind them. A snapshot has every record sorted by its keys, so without this each version that
    /// is taken in would move lines nobody has touched, and sort the photos and texts by their IDs, which is what "Import Order" goes by (#617).
    public static func ordered(_ new: JObject, like old: JObject) -> JObject { ordered(.object(new), like: .object(old)).object ?? new }
    private static func ordered(_ new: JSON, like old: JSON?) -> JSON {
        guard let old else { return new }
        if let new = new.object, let old = old.object {
            let keys = old.keys.filter(new.has), known = Set(keys.map(ExactString.init))
            return .record((keys + new.keys.filter { !known.contains(ExactString($0)) }).map { ($0, ordered(new[$0]!, like: old[$0])) })
        }
        guard let items = new.array?.items, let before = old.array?.items else { return new }
        // Spreads are known by their IDs, wherever they are now. Other lists have none.
        func id(_ item: JSON) -> ExactString? { item.object?.string("id").map(ExactString.init) }
        let byID = Dictionary(before.compactMap { item in id(item).map { ($0, item) } }) { one, _ in one }
        return .list(items.enumerated().map { index, item in ordered(item, like: id(item).map { byID[$0] } ?? (index < before.count ? before[index] : nil)) })
    }

    /// The path of a linked reference; nil for any other.
    private static func linkedPath(_ reference: JSON?) -> String? { reference?.object.flatMap { $0["linked"]?.bool == true ? $0.string("path") : nil } }
    private static func relinked(_ project: JObject, _ path: (_ section: String, _ id: String, String) -> String) -> JObject {
        let copy = project.shallowCopy()
        for section in ["texts", "files"] {
            copy[section] = .record((project.object(section)?.entries ?? []).map { id, reference in
                guard let linked = reference.object, let own = linkedPath(reference) else { return (id, reference) }
                let moved = linked.shallowCopy()
                moved["path"] = .string(path(section, id, own))
                return (id, .object(moved))
            })
        }
        return copy
    }
    private static func mapped(_ photos: JObject, _ change: (String, JObject) -> JObject) -> JObject {
        JObject(photos.entries.map { id, photo in (id, photo.object.map { .object(change(id, $0)) } ?? photo) })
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

extension SourceLocator {
    /// `rewritten`: an entry with other fields in place of those that record its source; whatever else it holds stays.
    private static func rewritten(_ entry: JObject, _ fields: (SourceLocator) -> [(String, JSON)]) -> JObject {
        guard let locator = SourceLocator(entry) else { return entry }
        let own = Set(locator.written.map { ExactString($0.0) })
        return JObject(entry.entries.filter { !own.contains(ExactString($0.key)) } + fields(locator))
    }
    /// `portableEntry`: a photo as the revision counts it, equal on every Mac.
    static func portable(_ entry: JObject) -> JObject {
        rewritten(entry) { locator in
            switch locator {
            case .package: return locator.written
            case .linked: return [("linked", .bool(true))]
            case .lightroom(let catalog, let uuid, _): return SourceLocator.lightroom(catalog: catalog, uuid: uuid, name: nil).written
            case .photos(let cloud, _, _): return SourceLocator.photos(cloud: cloud, local: nil, name: nil).written
            }
        }
    }
    /// `sharedEntry`: a photo as a snapshot carries it.
    static func shared(_ entry: JObject) -> JObject {
        rewritten(entry) { locator in
            switch locator {
            case .package, .lightroom: return locator.written
            case .linked(let path): return SourceLocator.linked(path: PortableManifests.fileName(of: path)).written
            case .photos(let cloud, _, let name): return SourceLocator.photos(cloud: cloud, local: nil, name: name).written
            }
        }
    }
    /// `adoptedEntry`: a photo of a snapshot as this Mac writes it, which had it as `here`.
    static func adopted(_ entry: JObject, here: JObject?) -> JObject {
        let own = here.flatMap(SourceLocator.init)
        return rewritten(entry) { locator in
            switch (locator, own) {
            case (.linked, .linked?): return own?.written ?? []
            case (.linked(let path), _): return SourceLocator.linked(path: PortableManifests.unlocatedPath(path)).written
            case (.photos(let cloud, _, let name), .photos(let same, let local?, _)?) where sameBytes(cloud, same): return SourceLocator.photos(cloud: cloud, local: local, name: name).written
            default: return locator.written
            }
        }
    }
}
