/// `add_sources`: puts photos, texts and files on the book's lists, in no box, as an import does (`importIntoProject` and `addProvided` of
/// desktop/project.ts). The TypeScript rules have no such operation.
///
/// `sources` are photos of Lightroom Classic or Apple Photos. One that the book has, by what names it in its library, is not added again. `files` are files that
/// whoever imports has checked, copied into the book or approved, and compared with those the book has; only it can look at them. So it also says what became of
/// the others (`passedOver`), for the words of the import. The library's photos come first.
struct AddSources: BookCommand {
    static let name = "add_sources"
    static let shape = OperationShape([
        .init(name: "kind", check: .oneOf("photo"), isOptional: true),
        // What its entry in photos.json says of where it is: `{ "lightroom": { … } }` or `{ "photos": { … } }`. A `local` in the latter does not come into the book.
        .init(name: "sources", check: Check { value in
            guard let items = value?.array?.items else { return Check.expected("array", value) }
            if items.contains(where: { SourceLocator(libraryPhoto: $0) == nil }) { return "Invalid photo locator." }
            return items.isEmpty ? "Too small: expected array to have >=1 items" : nil
        }, isOptional: true),
        // What the photos are to be called, for one that goes on to place them.
        .init(name: "ids", check: Check { value in value?.array?.strings == nil ? Check.expected("array", value) : nil }, isOptional: true),
        .init(name: "files", check: Check { value in
            guard let items = value?.array?.items else { return Check.expected("array", value) }
            return items.lazy.compactMap { file.check.problem($0) }.first
        }, isOptional: true),
        .init(name: "passedOver", check: OperationShape(PassedOver.names.map { OperationShape.optional($0, .number(0...1e6)) }).check, isOptional: true),
    ], rule: { $0.has("sources") || $0.has("files") ? nil : "Choose sources or files." })
    /// `path` is one in the book, or with `linked` the absolute one of a file elsewhere, of which the book gets the name. Its id is chosen by whoever copies it, since the name of the copy has it.
    private static let file = OperationShape([
        OperationShape.required("kind", .oneOf("photo", "text", "file")), OperationShape.required("id", .id), OperationShape.required("path", text),
        OperationShape.optional("linked", .onlyTrue), OperationShape.optional("title", text), OperationShape.optional("dialect", text)])
    private static let text = Check { value in value?.string == nil ? Check.expected("string", value) : nil }

    private let sources: [SourceLocator], ids: [String], files: [JObject], passedOver: PassedOver
    init(_ fields: OperationFields) throws {
        sources = fields.has("sources") ? (try fields.value("sources").array?.items ?? []).compactMap { SourceLocator(libraryPhoto: $0) } : []
        ids = fields.has("ids") ? try fields.value("ids").array?.strings ?? [] : []
        files = fields.has("files") ? (try fields.value("files").array?.items ?? []).compactMap(\.object) : []
        passedOver = PassedOver(fields.has("passedOver") ? try fields.value("passedOver").object : nil)
    }

    func run(in run: inout CommandRun) throws {
        var passedOver = passedOver, held = Set(run.book.photos.record.entries.compactMap { $0.value.record.flatMap { SourceLocator($0)?.libraryKey } })
        var photos: [(ExactString, JObject)] = []
        for (at, source) in sources.enumerated() {
            guard let key = source.libraryKey, held.insert(key).inserted else { passedOver.existing += 1; continue }
            // Without a title of its own, so that it has the one its library gives it.
            let chosen = ids.indices.contains(at) ? ExactString(ids[at]) : nil
            if let chosen, run.book.lists(chosen) { throw CommandError("DUPLICATE_SOURCE", "The book already has a source " + chosen.text + ".") }
            photos.append((chosen ?? run.newPhotoID(except: photos.map(\.0)), source.relocating(JObject())))
        }
        let texts = (run.book.texts.value.record?.object ?? JObject()).shallowCopy(), others = (run.book.files.value.record?.object ?? JObject()).shallowCopy()
        var added = (texts: 0, files: 0), taken = Set(photos.map(\.0))
        for file in files {
            guard let kind = file.string("kind"), let id = file.string("id"), let path = file.string("path") else { continue }
            guard !run.book.lists(ExactString(id)), taken.insert(ExactString(id)).inserted else { throw CommandError("DUPLICATE_SOURCE", "The book already has a source " + id + ".") }
            let isLinked = file.has("linked"), place = Record([isLinked ? SourceLocator.linked(at: path).written : ("path", .string(path))]).object
            if kind == "photo" {
                if let title = file["title"] { place["title"] = title }
                photos.append((ExactString(id), place))
                continue
            }
            if kind == "text", let dialect = file["dialect"] { place["dialect"] = dialect }
            // Only a path, where there is nothing else to say.
            let entry: JSON = place.keys.count == 1 && !isLinked ? .string(path) : .object(place)
            if kind == "text" { texts[id] = entry; added.texts += 1 } else { others[id] = entry; added.files += 1 }
        }
        let words = passedOver.words(photos: photos.count, texts: added.texts, files: added.files)
        if photos.isEmpty && added == (0, 0) { return run.leftUnchanged(words) }
        if !photos.isEmpty { run.save(photos: try run.book.photos.adding(photos.map { ($0.0, Record($0.1)) })) }
        if added.texts > 0 { try run.save(texts: texts) }
        if added.files > 0 { try run.save(files: others) }
        run.changed(words, [])
    }
}

/// What an import did not add (`ImportCounts` of src/desktop.ts): what the book had, what is of no type it takes, and what is
/// unreadable or damaged. Every Mac this app runs on reads HEIC, which Electron counts by itself.
private struct PassedOver {
    static let names = ["existing", "skipped", "failed"]
    var existing: Int
    let skipped: Int, failed: Int
    init(_ counts: JObject?) {
        func count(_ name: String) -> Int { Int(counts?.number(name) ?? 0) }
        (existing, skipped, failed) = (count("existing"), count("skipped"), count("failed"))
    }

    /// `importFeedback` of src/import-feedback.ts
    func words(photos: Int, texts: Int, files: Int) -> String {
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
    /// What tells a photo from the others of all libraries (`key` in src/source-locator.ts); nil for a file.
    fileprivate var libraryKey: String? {
        switch self {
        case .package, .linked: return nil
        case .lightroom(let catalog, let uuid, _): return "lightroom " + catalog.lowercased() + ":" + uuid.lowercased()
        case .photos(let cloud, _): return "photos " + cloud
        }
    }
}
