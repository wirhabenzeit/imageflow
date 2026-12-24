/// `relocate_sources`: says of photos, texts and files where their originals are now: each a linked file (`relocateSource` of desktop/source-actions.ts), or, for a text or
/// file that was renamed in the book's folder, a relative path there (`renameSource`). What else the book says of them stays. A photo of a library becomes the file that was chosen for it. The TypeScript rules have no such operation.
///
/// It is no step of Undo, which leaves every source where it is, so a batch may have no other operation beside it.
struct RelocateSources: BookCommand {
    static let name = "relocate_sources"
    static let shape = OperationShape([OperationShape.required("sources", Check { value in
        guard let items = value?.array?.items else { return Check.expected("array", value) }
        return items.lazy.compactMap { source.check.problem($0) }.first ?? (items.isEmpty ? "Too small: expected array to have >=1 items" : nil)
    })])
    private static let source = OperationShape([OperationShape.required("kind", .oneOf("photo", "text", "file")), OperationShape.required("id", .id),
        OperationShape.required("path", Check { value in
            guard let path = value?.string else { return Check.expected("string", value) }
            return ["/", "texts/", "files/"].contains(where: path.begins) ? nil : "Use an absolute path, or one in texts/ or files/."
        })], rule: { fields in
            guard let path = fields.string("path"), !path.begins(with: "/") else { return nil }
            return path.begins(with: fields.string("kind") == "text" ? "texts/" : "files/") && fields.string("kind") != "photo" ? nil : "The path is not in the folder for this kind of source."
        })

    private let sources: [JObject]
    init(_ fields: OperationFields) throws { sources = (try fields.value("sources").array?.items ?? []).compactMap(\.object) }

    func run(in run: inout CommandRun) throws {
        var moved = 0, users: [ExactString] = [], movesText = false
        for source in sources {
            guard let kind = source.string("kind"), let id = source.string("id"), let path = source.string("path") else { continue }
            func unknown() -> CommandError { CommandError("SOURCE_NOT_FOUND", "Unknown " + kind + " source " + id + ".") }
            if kind == "photo" {
                guard let photo = run.book.photos[ExactString(id)] else { throw unknown() }
                try run.save(photo: SourceLocator.linked(path: path).relocating(photo.object), as: ExactString(id))
                // Compared as the book has it: the schema puts the keys in its order.
                if run.book.photos[ExactString(id)] == photo { continue }
                users += run.users(of: ExactString(id))
            } else {
                let list = ((kind == "text" ? run.book.texts : run.book.files).value.record?.object ?? JObject()).shallowCopy()
                guard let old = list[id] else { throw unknown() }
                // `relocatedReference`
                let isLinked = path.begins(with: "/"), kept = (old.object?.entries ?? []).filter { !["path", "linked"].contains($0.key) }
                if (old.string ?? old.object?.string("path")) == path, (old.object?["linked"]?.bool == true) == isLinked { continue }
                // Only a path, where there is nothing else to say.
                list[id] = kept.isEmpty && !isLinked ? .string(path) : .object(JObject(kept + [("path", .string(path))] + (isLinked ? [("linked", .bool(true))] : [])))
                if kind == "text" { try run.save(texts: list); movesText = true } else { try run.save(files: list) }
            }
            moved += 1
        }
        if moved > 0 { run.changed(moved == 1 ? "1 asset located." : "\(moved) assets located.", unique(users), reflow: movesText) }
    }
}
