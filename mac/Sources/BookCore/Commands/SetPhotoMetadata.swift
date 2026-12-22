/// `set_photo_metadata`: the title, caption, credit and alternative text the book saves for a photo. null takes one away, so
/// that what the photo has by itself shows again.
struct SetPhotoMetadata: BookCommand {
    static let name = "set_photo_metadata"
    static let shape = OperationShape([OperationShape.required("photo", .id), OperationShape.required("values", OperationShape(
        ["title", "caption", "credit", "altText"].map { OperationShape.optional($0, .nullable(text)) }).check)])
    private static let text = Check { value in value?.string == nil ? Check.expected("string", value) : nil }

    private let photo: String, values: JObject
    init(_ fields: OperationFields) throws { photo = try fields.text("photo"); values = try fields.value("values").object ?? JObject() }

    func run(in run: inout CommandRun) throws {
        let id = ExactString(photo)
        guard let old = run.book.photos[id] else { throw CommandError("SOURCE_NOT_FOUND", "Unknown photo source " + photo + ".") }
        let entry = old.object
        var isChanged = false
        for (field, value) in values.entries where !JSON.equal(entry[field], value.isNull ? nil : value) {
            entry[field] = value.isNull ? nil : value
            isChanged = true
        }
        if !isChanged { return }
        try run.save(photo: entry, as: id)
        run.changed("Updated photo metadata for " + photo, run.users(of: id))
    }
}

extension CommandRun {
    /// Puts back the entry of one photo the book lists.
    mutating func save(photo: JObject, as id: ExactString) throws {
        let photos = book.photos.record.object
        photos[id.text] = .object(photo)
        try save(photos: photos)
    }
}
