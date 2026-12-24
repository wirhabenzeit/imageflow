/// `add_sources`: puts photos of Lightroom Classic or Apple Photos on the book's list, in no box. The TypeScript rules have no such operation: there it is what
/// an import does (`addProvided` of desktop/project.ts). One that the book has, by what names it in its library, is not added again.
struct AddSources: BookCommand {
    static let name = "add_sources"
    /// Each source is what its entry in photos.json says of where it is: `{ "lightroom": { … } }` or `{ "photos": { … } }`.
    static let shape = OperationShape([OperationShape.required("kind", .oneOf("photo")), OperationShape.required("sources", Check { value in
        guard let items = value?.array?.items else { return Check.expected("array", value) }
        if items.contains(where: { SourceLocator(libraryPhoto: $0) == nil }) { return "Invalid photo locator." }
        return items.isEmpty ? "Too small: expected array to have >=1 items" : nil
    })])

    private let sources: [SourceLocator]
    init(_ fields: OperationFields) throws { sources = (try fields.value("sources").array?.items ?? []).compactMap { SourceLocator(libraryPhoto: $0) } }

    func run(in run: inout CommandRun) throws {
        var held = Set(run.book.photos.record.entries.compactMap { $0.value.record.flatMap { SourceLocator($0.object)?.libraryKey } })
        var added: [(ExactString, JObject)] = [], existing = 0
        for source in sources {
            guard let key = source.libraryKey, held.insert(key).inserted else { existing += 1; continue }
            // Without a title of its own, so that it has the one its library gives it.
            added.append((run.newPhotoID(except: added.map(\.0)), source.relocating(JObject())))
        }
        // The words of an import (src/import-feedback.ts).
        let known = existing == 1 ? "1 file is already in this book" : "\(existing) files are already in this book"
        if added.isEmpty { return run.leftUnchanged(known + "; nothing new to import.") }
        run.save(photos: try run.book.photos.adding(added))
        run.changed("Imported \(added.count) photo" + (added.count == 1 ? "" : "s") + (existing > 0 ? "; " + known : "") + ".", [])
    }
}

extension CommandRun {
    /// `newSourceId`
    fileprivate func newPhotoID(except taken: [ExactString]) -> ExactString {
        while true {
            let id = ExactString("ph-" + random.uuid().prefix(12))
            if book.photos[id] == nil && !taken.contains(id) { return id }
        }
    }
}

extension SourceLocator {
    /// A photo that is no file.
    fileprivate init?(libraryPhoto value: JSON) {
        guard let entry = value.object, entry.keys.count == 1, let locator = SourceLocator(entry), locator.libraryKey != nil else { return nil }
        self = locator
    }
    /// What tells a photo from the others of all libraries (`key` in src/source-locator.ts); nil for a file.
    fileprivate var libraryKey: String? {
        switch self {
        case .package, .linked: return nil
        case .lightroom(let catalog, let uuid, _): return "lightroom " + catalog.lowercased() + ":" + uuid.lowercased()
        case .photos(let cloud, _, _): return "photos " + cloud
        }
    }
}
