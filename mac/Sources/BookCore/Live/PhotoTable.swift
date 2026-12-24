/// photos.json of an open book. The states of the book between which no photo changed share one table.
public final class PhotoTable: Sendable {
    public let record: Record
    private let index: [ExactString: Int]
    /// A photo that is no file: book format 4.
    let namesOtherSources: Bool
    /// Whether every entry records its source the way the app writes it (see `restored`).
    private let isInAppForm: Bool

    /// The photos as `BookSchema` has parsed them.
    init(_ photos: JObject) {
        let record = Record(photos)
        self.record = record
        index = Self.index(of: record)
        namesOtherSources = Self.namesOtherSources(record)
        isInAppForm = photos.allValues.compactMap(\.object).allSatisfy(Self.isInAppForm)
    }
    /// Made of entries that are checked already. `isInAppForm` may be false for photos that are; the way back is slower then.
    private init(_ record: Record, index: [ExactString: Int]?, isInAppForm: Bool) {
        self.record = record
        self.index = index ?? Self.index(of: record)
        namesOtherSources = Self.namesOtherSources(record)
        self.isInAppForm = isInAppForm
    }
    private static func index(of record: Record) -> [ExactString: Int] {
        Dictionary(record.entries.enumerated().map { ($0.element.key, $0.offset) }, uniquingKeysWith: { _, last in last })
    }
    private static func namesOtherSources(_ record: Record) -> Bool { record.entries.contains { $0.value.record?["path"]?.text == nil } }
    private static func isInAppForm(_ photo: JObject) -> Bool {
        if photo.has("path") { return photo["linked"]?.bool != false }
        return SourceLocator(photo).map { Record($0.relocating(photo)) == Record(photo) } ?? true
    }
    /// One entry, checked the way the whole file is.
    private static func parsed(_ photo: JObject, _ id: ExactString) throws -> JObject {
        try BookSchema.parsePhotos(.record([(id.text, .object(photo))])).object(id.text) ?? photo
    }

    /// With another entry for a photo it has. Only that entry is checked.
    func setting(_ id: ExactString, to photo: JObject) throws -> PhotoTable {
        guard let at = index[id] else { return self }
        let photo = try Self.parsed(photo, id)
        var entries = record.entries
        entries[at] = entries[at].with(.record(Record(photo)))
        return PhotoTable(Record(ordered: entries), index: index, isInAppForm: isInAppForm && Self.isInAppForm(photo))
    }
    /// With more photos behind those there are. Only the new entries are checked.
    func adding(_ photos: [(id: ExactString, photo: JObject)]) throws -> PhotoTable {
        let new = Record(JObject(try photos.map { ($0.id.text, .object(try Self.parsed($0.photo, $0.id))) }))
        return PhotoTable(Record(ordered: record.entries + new.entries), index: nil, isInAppForm: isInAppForm && photos.allSatisfy { Self.isInAppForm($0.photo) })
    }
    func removing(_ ids: Set<ExactString>) -> PhotoTable {
        PhotoTable(Record(ordered: record.entries.filter { !ids.contains($0.key) }), index: nil, isInAppForm: isInAppForm)
    }
    public subscript(id: ExactString) -> Record? { index[id].flatMap { record.entries[$0].value.record } }

    /// The photos of an earlier state in a book that has `now` today, as `ProjectSession.undo` puts them together: photos
    /// added since stay, and every photo is where it is now. Of `membership`, only those of the earlier state stay.
    ///
    /// Where a photo is gets written anew, so this can differ from the earlier state even if no photo changed since: the
    /// app drops `linked: false`, and orders the keys of a Lightroom or Photos entry its way.
    func restored(over now: PhotoTable, membership: [ExactString] = []) throws -> PhotoTable {
        guard isInAppForm && now.isInAppForm else { return try restoredWhole(over: now, membership: membership) }
        return self === now ? self : try restoredByEntry(over: now, membership: membership)
    }
    /// The same for two tables in the app's form: an entry that is the same in both stays as it is, so only the others are
    /// put together and checked.
    private func restoredByEntry(over now: PhotoTable, membership: [ExactString]) throws -> PhotoTable {
        let left = Set(membership.filter { index[$0] == nil })
        var entries: [Record.Entry] = [], found = 0, isInAppForm = true
        entries.reserveCapacity(now.record.count)
        for (n, today) in now.record.entries.enumerated() where left.isEmpty || !left.contains(today.key) {
            // Most often it is at the same place in both.
            let isSamePlace = n < record.count && record.entries[n].key == today.key
            guard let at = isSamePlace ? n : index[today.key] else { entries.append(today); continue }
            let then = record.entries[at]
            found += 1
            if then.value == today.value { entries.append(then); continue }
            guard let photo = today.value.record?.object, let old = then.value.record?.object, let locator = SourceLocator(photo) else { return try restoredWhole(over: now, membership: membership) }
            let entry = try Self.parsed(locator.relocating(old), then.key)
            isInAppForm = isInAppForm && Self.isInAppForm(entry)
            entries.append(then.with(.record(Record(entry))))
        }
        let hasSameKeys = found == record.count && entries.count == now.record.count
        if found < record.count {
            let back = record.entries.filter { now.index[$0.key] == nil }
            entries += back
            // Keys like numbers come first in a JavaScript object, by their value.
            if back.contains(where: { integerKey($0.key.text) != nil }) {
                let numbered = entries.compactMap { entry in integerKey(entry.key.text).map { ($0, entry) } }.sorted { $0.0 < $1.0 }
                entries = numbered.map(\.1) + entries.filter { integerKey($0.key.text) == nil }
            }
        }
        let photos = Record(ordered: entries)
        return photos == record ? self : photos == now.record ? now : PhotoTable(photos, index: hasSameKeys ? now.index : nil, isInAppForm: isInAppForm)
    }
    /// The same for any two tables. Internal for the test that compares the two ways.
    func restoredWhole(over now: PhotoTable, membership: [ExactString] = []) throws -> PhotoTable {
        let merged = now.record.object
        for (id, photo) in record.object.entries { merged[id] = photo }
        for (id, photo) in now.record.object.entries {
            guard let photo = photo.object, let then = merged.object(id) else { continue }
            guard let locator = SourceLocator(photo) else { throw DocumentError("This photo names no source this version of ImageFlow can read.", at: ["photos.json", id]) }
            merged[id] = .object(locator.relocating(then))
        }
        for id in membership where self[id] == nil { merged[id.text] = nil }
        let photos = Record(try BookSchema.parsePhotos(.object(merged)))
        return photos == record ? self : photos == now.record ? now : PhotoTable(photos.object)
    }
    var file: [UInt8] { JSONText.file(record) }
}
