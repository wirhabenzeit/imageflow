/// photos.json of an open book. The states of the book between which no photo changed share one table.
public final class PhotoTable: Sendable {
    public let record: Record
    /// Whether every entry records its source the way the app writes it (see `restored`).
    private let isInAppForm: Bool

    /// The photos as `BookSchema` has parsed them.
    init(_ photos: Record) {
        record = photos
        isInAppForm = photos.values.compactMap(\.record).allSatisfy(Self.isInAppForm)
    }
    /// Made of entries that are checked already. `isInAppForm` may be false for photos that are; the way back is slower then.
    private init(_ record: Record, isInAppForm: Bool) { (self.record, self.isInAppForm) = (record, isInAppForm) }
    private static func isInAppForm(_ photo: Record) -> Bool {
        SourceLocator(photo).map { $0.relocating(photo) == photo } ?? true
    }
    /// One entry, checked the way the whole file is.
    private static func parsed(_ photo: Record, _ id: ExactString) throws -> Record {
        try BookSchema.parsePhotos(Record([(id, .record(photo))]))[id]?.record ?? photo
    }

    /// With another entry for a photo it has. Only that entry is checked.
    func setting(_ id: ExactString, to photo: Record) throws -> PhotoTable {
        guard record.has(id) else { return self }
        let photo = try Self.parsed(photo, id)
        var record = record
        record.set(id, .record(photo))
        return PhotoTable(record, isInAppForm: isInAppForm && Self.isInAppForm(photo))
    }
    /// With more photos behind those there are. Only the new entries are checked.
    func adding(_ photos: [(id: ExactString, photo: Record)]) throws -> PhotoTable {
        let new = Record(try photos.map { ($0.id, .record(try Self.parsed($0.photo, $0.id))) })
        return PhotoTable(Record(ordered: record.entries + new.entries), isInAppForm: isInAppForm && photos.allSatisfy { Self.isInAppForm($0.photo) })
    }
    func removing(_ ids: Set<ExactString>) -> PhotoTable {
        PhotoTable(Record(ordered: record.entries.filter { !ids.contains($0.key) }), isInAppForm: isInAppForm)
    }
    public subscript(id: ExactString) -> Record? { record[id]?.record }

    /// The photos of an earlier state in a book that has `now` today, as `ProjectSession.undo` puts them together: photos
    /// added since stay, and every photo is where it is now. Of `membership`, only those of the earlier state stay.
    ///
    /// Where a photo is gets written anew, so this can differ from the earlier state even if no photo changed since: the
    /// app orders the keys of a Lightroom or Photos entry its way.
    func restored(over now: PhotoTable, membership: [ExactString] = []) throws -> PhotoTable {
        guard isInAppForm && now.isInAppForm else { return try restoredWhole(over: now, membership: membership) }
        return self === now ? self : try restoredByEntry(over: now, membership: membership)
    }
    /// The same for two tables in the app's form: an entry that is the same in both stays as it is, so only the others are
    /// put together and checked.
    private func restoredByEntry(over now: PhotoTable, membership: [ExactString]) throws -> PhotoTable {
        let left = Set(membership.filter { !record.has($0) })
        var entries: [Record.Entry] = [], found = 0, isInAppForm = true
        entries.reserveCapacity(now.record.count)
        for (n, today) in now.record.entries.enumerated() where left.isEmpty || !left.contains(today.key) {
            // Most often it is at the same place in both.
            let isSamePlace = n < record.count && record.entries[n].key == today.key
            guard let at = isSamePlace ? n : record.place(of: today.key) else { entries.append(today); continue }
            let then = record.entries[at]
            found += 1
            if then.value == today.value { entries.append(then); continue }
            guard let photo = today.value.record, let old = then.value.record, let locator = SourceLocator(photo) else { return try restoredWhole(over: now, membership: membership) }
            let entry = try Self.parsed(locator.relocating(old), then.key)
            isInAppForm = isInAppForm && Self.isInAppForm(entry)
            entries.append(then.with(.record(entry)))
        }
        let hasSameKeys = found == record.count && entries.count == now.record.count
        if found < record.count {
            let back = record.entries.filter { !now.record.has($0.key) }
            entries += back
            // Keys like numbers come first in a JavaScript object, by their value.
            if back.contains(where: { integerKey($0.key.text) != nil }) {
                let numbered = entries.compactMap { entry in integerKey(entry.key.text).map { ($0, entry) } }.sorted { $0.0 < $1.0 }
                entries = numbered.map(\.1) + entries.filter { integerKey($0.key.text) == nil }
            }
        }
        let photos = hasSameKeys ? Record(ordered: entries, placedAs: now.record) : Record(ordered: entries)
        return photos == record ? self : photos == now.record ? now : PhotoTable(photos, isInAppForm: isInAppForm)
    }
    /// The same for any two tables. Internal for the test that compares the two ways.
    func restoredWhole(over now: PhotoTable, membership: [ExactString] = []) throws -> PhotoTable {
        var merged = now.record
        for entry in record.entries { merged.set(entry.key, entry.value) }
        for entry in now.record.entries {
            guard let photo = entry.value.record, let then = merged[entry.key]?.record else { continue }
            guard let locator = SourceLocator(photo) else { throw DocumentError("This photo names no source this version of ImageFlow can read.", at: ["photos.json", entry.key.text]) }
            merged.set(entry.key, .record(locator.relocating(then)))
        }
        for id in membership where self[id] == nil { merged[id] = nil }
        let photos = try BookSchema.parsePhotos(merged)
        return photos == record ? self : photos == now.record ? now : PhotoTable(photos)
    }
    var file: [UInt8] { JSONText.file(record) }
}
