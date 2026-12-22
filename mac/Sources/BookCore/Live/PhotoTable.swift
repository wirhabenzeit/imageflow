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
        record = Record(photos)
        index = Dictionary(record.entries.enumerated().map { ($0.element.key, $0.offset) }, uniquingKeysWith: { _, last in last })
        namesOtherSources = photos.allValues.contains { $0.object?.string("path") == nil }
        isInAppForm = photos.allValues.compactMap(\.object).allSatisfy { photo in
            if photo.has("path") { return photo["linked"]?.bool != false }
            return SourceLocator(photo).map { Record($0.relocating(photo)) == Record(photo) } ?? true
        }
    }
    public subscript(id: ExactString) -> Record? { index[id].flatMap { record.entries[$0].value.record } }

    /// The photos of an earlier state in a book that has `now` today, as `ProjectSession.undo` puts them together: photos
    /// added since stay, and every photo is where it is now. Of `membership`, only those of the earlier state stay.
    ///
    /// Where a photo is gets written anew, so this can differ from the earlier state even if no photo changed since: the
    /// app drops `linked: false`, and orders the keys of a Lightroom or Photos entry its way.
    func restored(over now: PhotoTable, membership: [ExactString] = []) throws -> PhotoTable {
        if self === now && isInAppForm { return self }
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
