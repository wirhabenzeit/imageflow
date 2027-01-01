/// `add_sources`: puts photos, texts and files on the book's lists, in no box, as an import does. The TypeScript rules have no such operation.
///
/// `sources` are photos of Lightroom Classic or Apple Photos. One that the book has, by what names it in its library, is not added again. `files` are files that
/// whoever imports has checked, copied into the book or approved, and compared with those the book has; only it can look at them. So it also says what became of
/// the others (`passedOver`), for the words of the import. The library's photos come first.
struct AddSources: OperationCommand {
    static let shape = OperationShape([
        .init(name: "kind", check: .oneOf("photo"), isOptional: true),
        // What its entry in photos.json says of where it is: `{ "lightroom": { … } }` or `{ "photos": { … } }`. A `local` in the latter does not come into the book.
        .init(name: "sources", check: Check { value in
            guard let items = value?.array?.items else { return Check.expected("array", value) }
            if items.contains(where: { SourceLocator(libraryPhoto: $0) == nil }) { return invalidPhoto }
            return items.isEmpty ? "Too small: expected array to have >=1 items" : nil
        }, isOptional: true),
        // What the photos are to be called, for one that goes on to place them.
        .init(name: "ids", check: Check { value in value?.array?.strings == nil ? Check.expected("array", value) : nil }, isOptional: true),
        .init(name: "files", check: Check { value in
            guard let items = value?.array?.items else { return Check.expected("array", value) }
            return items.lazy.compactMap { file.check.problem($0) }.first
        }, isOptional: true),
        .init(name: "passedOver", check: OperationShape(PassedOver.names.map { OperationShape.optional($0, PassedOver.count) }).check, isOptional: true),
    ], rule: { $0.has("sources") || $0.has("files") ? nil : "Choose sources or files." })
    /// `path` is one in the book, or with `linked` the absolute one of a file elsewhere, of which the book gets the name. Its id is chosen by whoever copies it, since the name of the copy has it.
    private static let file = OperationShape([
        OperationShape.required("kind", .oneOf("photo", "text", "file")), OperationShape.required("id", .id), OperationShape.required("path", text),
        OperationShape.optional("linked", .onlyTrue), OperationShape.optional("title", text), OperationShape.optional("dialect", text)])
    private static let invalidPhoto = "Invalid photo locator."
    private static let text = Check { value in value?.string == nil ? Check.expected("string", value) : nil }

    private let sources: [SourceLocator], ids: [ExactString], files: [ImportedFile], passedOver: PassedOver
    init(_ photos: [LibraryPhoto], ids: [ExactString], files: [ImportedFile], passedOver: PassedOver) throws {
        sources = try photos.map { photo in
            guard let source = SourceLocator(photo) else { throw CommandError(invalid: Self.invalidPhoto) }
            return source
        }
        for file in files { _ = try Check.id.take(ExactString(file.id)) }
        for count in [passedOver.existing, passedOver.skipped, passedOver.failed] { try PassedOver.count.take(.number(Double(count))) }
        (self.ids, self.files, self.passedOver) = (ids, files, passedOver)
    }

    func run(in run: inout CommandRun) throws {
        var known = passedOver.existing, held = Set(run.book.photos.record.entries.compactMap { $0.value.record.flatMap { SourceLocator($0)?.libraryKey } })
        var photos: [(ExactString, JObject)] = []
        for (at, source) in sources.enumerated() {
            guard let key = source.libraryKey, held.insert(key).inserted else { known += 1; continue }
            // Without a title of its own, so that it has the one its library gives it.
            let chosen = ids.indices.contains(at) ? ids[at] : nil
            if let chosen, run.book.lists(chosen) { throw CommandError("DUPLICATE_SOURCE", "The book already has a source " + chosen.text + ".") }
            photos.append((chosen ?? run.newPhotoID(except: photos.map(\.0)), source.relocating(JObject())))
        }
        let texts = (run.book.texts.value.record?.object ?? JObject()).shallowCopy(), others = (run.book.files.value.record?.object ?? JObject()).shallowCopy()
        var added = (texts: 0, files: 0), taken = Set(photos.map(\.0))
        for file in files {
            let id = file.id
            guard !run.book.lists(ExactString(id)), taken.insert(ExactString(id)).inserted else { throw CommandError("DUPLICATE_SOURCE", "The book already has a source " + id + ".") }
            let place = Record([file.isLinked ? SourceLocator.linked(at: file.path).written : ("path", .string(file.path))]).object
            if file.kind == .photo {
                if let title = file.title { place["title"] = .string(title) }
                photos.append((ExactString(id), place))
                continue
            }
            if file.kind == .text, let dialect = file.dialect { place["dialect"] = .string(dialect) }
            // Only a path, where there is nothing else to say.
            let entry: JSON = place.keys.count == 1 && !file.isLinked ? .string(file.path) : .object(place)
            if file.kind == .text { texts[id] = entry; added.texts += 1 } else { others[id] = entry; added.files += 1 }
        }
        let words = PassedOver(existing: known, skipped: passedOver.skipped, failed: passedOver.failed).words(photos: photos.count, texts: added.texts, files: added.files)
        if photos.isEmpty && added == (0, 0) { return run.leftUnchanged(words) }
        if !photos.isEmpty { run.save(photos: try run.book.photos.adding(photos.map { ($0.0, Record($0.1)) })) }
        if added.texts > 0 { try run.save(texts: texts) }
        if added.files > 0 { try run.save(files: others) }
        run.changed(words, [])
    }
}

extension PassedOver {
    fileprivate static let names = ["existing", "skipped", "failed"]
    fileprivate static let count = Check.number(0...1e6)

    /// What the user is told of an import that left something out.
    fileprivate func words(photos: Int, texts: Int, files: Int) -> String {
        func amount(_ count: Int, _ singular: String) -> String { "\(count) " + singular + (count == 1 ? "" : "s") }
        let left = (skipped > 0 ? [amount(skipped, "unsupported file") + " skipped."] : []) + (failed > 0 ? [amount(failed, "unreadable or invalid file") + " skipped."] : [])
        let known = existing == 0 ? "" : existing == 1 ? "1 file is already in this book" : "\(existing) files are already in this book"
        let kinds = [(photos, "photo"), (texts, "text"), (files, "file")].filter { $0.0 > 0 }.map(amount)
        let first: String
        if let last = kinds.last {
            first = "Imported " + (kinds.count > 1 ? kinds.dropLast().joined(separator: ", ") + " and " : "") + last + (known.isEmpty ? "" : "; " + known) + "."
        } else if !known.isEmpty { first = known + "; nothing new to import." }
        else if failed > 0 { first = "No files imported." }
        else if skipped > 0 { first = "No supported files were selected." }
        else { first = "No files found to import. Empty folders and hidden files are ignored." }
        return ([first] + left).joined(separator: " ")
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
    /// nil if its library has no photo of this name.
    fileprivate init?(_ photo: LibraryPhoto) {
        switch photo {
        case .photos(let cloud, _, let name):
            guard let cloud = Self.photosID(.string(cloud)) else { return nil }
            self = .photos(cloud: cloud, name: Self.name(name.map(Value.string)))
        case .lightroom(let catalog, let uuid, let name):
            guard let catalog = Self.lightroomID(.string(catalog)), let uuid = Self.lightroomID(.string(uuid)) else { return nil }
            self = .lightroom(catalog: catalog, uuid: uuid, name: Self.name(name.map(Value.string)))
        }
    }
    /// What tells a photo from the others of all libraries (`key` in src/source-locator.ts); nil for a file.
    fileprivate var libraryKey: String? {
        switch self {
        case .package, .linked: return nil
        case .lightroom(let catalog, let uuid, _): return "lightroom " + catalog.lowercased() + ":" + uuid.lowercased()
        case .photos(let cloud, _): return "photos " + cloud
        }
    }
}
