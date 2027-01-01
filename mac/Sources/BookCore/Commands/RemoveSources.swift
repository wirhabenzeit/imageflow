/// `remove_sources`: takes photos, texts or files out of the book, with every use of them. The files on disk stay.
struct RemoveSources: OperationCommand {
    static let shape = OperationShape([OperationShape.required("kind", .oneOf("photo", "text", "file")), OperationShape.required("sources", list)])
    private static let list = Check { value in
        guard let items = value?.array?.items else { return Check.expected("array", value) }
        // zod looks at the size before the items.
        if items.count > 1000 { return "Too big: expected array to have <=1000 items" }
        if let problem = items.lazy.compactMap({ Check.id.problem($0) }).first { return problem }
        return items.isEmpty ? "Too small: expected array to have >=1 items" : nil
    }

    private let kind: String, sources: [ExactString]
    init(_ kind: SourceListKind, _ sources: [ExactString]) throws {
        try Self.list.take(.list(sources.map { .string($0.text) }))
        (self.kind, self.sources) = (kind.rawValue, unique(sources))
    }

    func run(in run: inout CommandRun) throws {
        let content: Content? = kind == "photo" ? .photo : kind == "text" ? .text : nil
        func isListed(_ id: ExactString) -> Bool {
            switch content {
            case .photo?: return run.book.photos[id] != nil
            case .text?: return run.book.texts.value.record?[id] != nil
            case nil: return run.book.files.value.record?[id] != nil
            }
        }
        if let unknown = sources.first(where: { !isListed($0) }) { throw CommandError("SOURCE_NOT_FOUND", "Unknown " + kind + " source " + unknown.text + ".") }
        let what = "Removed " + (sources.count == 1 ? kind + " " + sources[0].text : "\(sources.count) " + kind + "s") + " from the book; "

        if let content {
            let places = run.places(of: content, Set(sources))
            try run.remove(content, Set(sources), from: places)
            run.changed(what + "cleared " + (places.isEmpty ? "no boxes" : SourcePlace.counted(places)), places.map(\.id), reflow: content == .text && !places.isEmpty)
        } else {
            let uses = try run.remove(files: sources)
            let names = unique(uses.map { use -> ExactString in use.sheet == coverID ? "the cover" : use.sheet ?? "book settings" })
            // A setting of the book may show anywhere, also on the cover.
            let sheets = uses.contains { $0.sheet == nil } ? run.storedSheets.map(\.id) : unique(uses.compactMap(\.sheet))
            run.changed(what + (uses.isEmpty ? "unused" : "cleared from " + names.map(\.text).joined(separator: ", ")), sheets, reflow: !uses.isEmpty)
        }
    }
}
