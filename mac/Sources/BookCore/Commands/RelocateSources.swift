/// `relocate_sources`: says of photos, texts and files where their originals are now: each a linked file (`relocateSource` of desktop/source-actions.ts), of whose absolute path only the name
/// comes into the book, or, for a text or
/// file that was renamed in the book's folder, a relative path there (`renameSource`). What else the book says of them stays. A photo of a library becomes the file that was chosen for it. The TypeScript rules have no such operation.
///
/// With `copies`, the originals were copied into the book (`collectSources`): the paths are of these copies, and what is imported from then on is copied as well. `provided` is
/// what a photo's library says of it, which a file cannot: the book takes over what it does not say itself.
///
/// It is no step of Undo, which leaves every source where it is, so a batch may have no other operation beside it.
struct RelocateSources: BookCommand {
    static let name = "relocate_sources"
    static let shape = OperationShape([OperationShape.required("sources", Check { value in
        guard let items = value?.array?.items else { return Check.expected("array", value) }
        return items.lazy.compactMap { source.check.problem($0) }.first ?? (items.isEmpty ? "Too small: expected array to have >=1 items" : nil)
    }), OperationShape.optional("copies", .onlyTrue)])
    private static let source = OperationShape([OperationShape.required("kind", .oneOf("photo", "text", "file")), OperationShape.required("id", .id),
        OperationShape.required("path", Check { value in
            guard let path = value?.string else { return Check.expected("string", value) }
            return ["/", "photos/", "texts/", "files/"].contains(where: path.begins) ? nil : "Use an absolute path, or one in photos/, texts/ or files/."
        }), OperationShape.optional("provided", OperationShape(providedFields.map { OperationShape.optional($0, Check { value in value?.string == nil ? Check.expected("string", value) : nil }) }).check)],
        rule: { fields in
            guard let path = fields.string("path"), let folder = ["photo": "photos/", "text": "texts/", "file": "files/"][fields.string("kind") ?? ""], !path.begins(with: "/") else { return nil }
            return path.begins(with: folder) ? nil : "The path is not in the folder for this kind of source."
        })
    /// `providedFieldNames` of src/asset-facts.ts.
    private static let providedFields = ["title", "caption", "credit", "altText"]

    private let sources: [JObject], areCopies: Bool
    init(_ fields: OperationFields) throws {
        sources = (try fields.value("sources").array?.items ?? []).compactMap(\.object)
        areCopies = fields.has("copies")
    }

    func run(in run: inout CommandRun) throws {
        var moved = 0, users: [ExactString] = [], movesText = false
        for source in sources {
            guard let kind = source.string("kind"), let id = source.string("id"), let path = source.string("path") else { continue }
            func unknown() -> CommandError { CommandError("SOURCE_NOT_FOUND", "Unknown " + kind + " source " + id + ".") }
            if kind == "photo" {
                guard let photo = run.book.photos[ExactString(id)] else { throw unknown() }
                let linked = SourceLocator.linkedMembers(at: path, over: photo["linked"]?.record)
                let entry = (path.begins(with: "/") ? SourceLocator.linked(linked) : .package(path: path)).relocating(photo).object, provided = source.object("provided")
                for field in Self.providedFields where !entry.has(field) { if let value = provided?[field] { entry[field] = value } }
                try run.save(photo: entry, as: ExactString(id))
                // Compared as the book has it: the schema puts the keys in its order.
                if run.book.photos[ExactString(id)] == photo { continue }
                users += run.users(of: ExactString(id))
            } else {
                let list = ((kind == "text" ? run.book.texts : run.book.files).value.record?.object ?? JObject()).shallowCopy()
                guard let old = list[id] else { throw unknown() }
                // `relocatedReference`
                let kept = (old.object?.entries ?? []).filter { !["path", "linked"].contains($0.key) }, new: JSON
                if path.begins(with: "/") { new = .object(JObject(kept + [("linked", .object(SourceLocator.linkedMembers(at: path, over: old.object?.object("linked").map(Record.init)).object))])) }
                // Only a path, where there is nothing else to say.
                else { new = kept.isEmpty ? .string(path) : .object(JObject(kept + [("path", .string(path))])) }
                if JSON.equal(old, new) { continue }
                list[id] = new
                if kind == "text" { try run.save(texts: list); movesText = true } else { try run.save(files: list) }
            }
            moved += 1
        }
        guard moved > 0 else { return }
        if areCopies { run.set(importMode: "copy") }
        run.changed((moved == 1 ? "1 asset" : "\(moved) assets") + (areCopies ? " copied into the book." : " located."), unique(users), reflow: movesText)
    }
}
