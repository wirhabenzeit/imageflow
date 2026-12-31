import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// An edit as the app's own code makes it: what `SwiftBookRules.apply` else reads from JSON. `data` is that JSON.
public struct BookEdit: RulesInput {
    public enum Change: Equatable, Sendable {
        /// Operations of `apply_book_changes`. They may be a page's or an agent's, so the core checks their form in any case.
        case operations([Record])
        /// New contents for a text, by its id.
        case text(ExactString, contents: ExactString)
    }
    public let change: Change, label: String?
    public init(_ change: Change, label: String?) { (self.change, self.label) = (change, label) }

    public var data: Data {
        var request = Record()
        switch change {
        case .operations(let operations): request.set("operations", .list(operations.map(Value.record)))
        case .text(let id, let contents): request.set("text", .record(Record(["id": .text(id), "contents": .text(contents)])))
        }
        if let label { request.set("label", .text(ExactString(label))) }
        return Data(JSONText.compact(.record(request)))
    }
}

/// The document core as the rules of an open book: it stands between the store, which keeps a book as bytes, and the core,
/// which keeps it as a `LiveBook`.
///
/// The store hands over whole files with every call and goes back to earlier files itself. It keeps the `LiveBook` of a state with
/// its files (`BookChange.rulesState`) and hands it back with them; the states it has none for, such as the book as it was opened,
/// are found again by their bytes. Not by the revision: the store lets `validate` see new files under the revision of the old ones.
public actor SwiftBookRules: BookRules {
    /// `reading` tells which declarations the book was read with: after another template a state is no use.
    private struct State { let project: Data, photos: Data, book: LiveBook, reading: UUID }
    /// The latest last. Their files are the ones the store's own history keeps, so they cost little more than that.
    private var states: [State] = []
    private static let maximumStates = 101
    private var declared: (template: Template, reading: UUID)?
    private let source: (any TemplateDeclarationsSource)?
    private let patience: TimeInterval
    /// The source is being asked.
    private var reading: Task<Void, Error>?
    private let random: RandomBytes

    /// `random` is for tests: what new names are made of.
    public init(template: DefaultFormatDeclarations, random: RandomBytes = .system) {
        (declared, source, patience, self.random) = ((template.template, UUID()), nil, 0, random)
    }
    /// Rules that ask for the declarations when the store validates the book it opens: it has the book's lock by then, and has finished
    /// an interrupted save, so another process may read the folder.
    ///
    /// **The book opens without them**, also when its template is broken, since showing a book takes none. An edit needs them. It waits for a source that is being
    /// asked, at most `patience` seconds, and is then refused as `late`; the source goes on, so a later edit finds its answer. After a source
    /// failed, an edit asks it once more, and is refused with its error if it fails again. `use(template:)` ends all that at any time.
    ///
    /// `patience` has to be shorter than `rulesPatience` of `BookSession.open`, or the edit ends with the general words for rules that do not answer.
    public init(template source: any TemplateDeclarationsSource, patience: TimeInterval = 20) {
        (declared, self.source, self.patience, random) = (nil, source, patience, .system)
    }

    /// The template was edited. That the book has another of its formats needs no call: a state goes by its own choice, and
    /// one without a choice by the default format.
    public func use(template: DefaultFormatDeclarations) {
        declared = (template.template, UUID())
        states = []
    }
    /// Read back and compared before it is handed over (`LegacyConversion`).
    public nonisolated func conversion(of book: BookSnapshot) async throws -> BookConversion? {
        guard let new = try LegacyConversion.files(project: Array(book.project), photos: Array(book.photos)) else { return nil }
        return BookConversion(project: Data(new.project), photos: Data(new.photos), paths: new.locations.paths, locals: new.locations.locals)
    }

    /// Asks the source unless it is being asked.
    private func read(for book: BookSnapshot) -> Task<Void, Error>? {
        guard declared == nil, let source else { return nil }
        if let reading { return reading }
        let task = Task {
            defer { reading = nil }
            let found = try await source.defaultFormatDeclarations(for: book)
            // `use` may have been faster, and has the newer ones.
            if declared == nil { use(template: found) }
        }
        reading = task
        return task
    }
    private func prepare(for book: BookSnapshot) async throws {
        guard let reading = read(for: book) else { return }
        // Whichever is first; the end without a value is that of the asking task.
        let (ends, end) = AsyncStream<Result<Void, Error>>.makeStream()
        Task { end.yield(await reading.result) }
        let limit = DispatchWorkItem { end.yield(.failure(TemplateDeclarationsError.late)) }
        DispatchQueue.global().asyncAfter(deadline: .now() + patience, execute: limit)
        defer { limit.cancel() }
        for await result in ends {
            // Also after an error of the source `use` may have given them.
            if case .failure(let error) = result, declared == nil { throw TemplateDeclarationsError.reading(error) }
            return
        }
        throw CancellationError()
    }

    /// For what a caller may give up: not begun for one who has, also while it waited for the declarations.
    private func begin(_ snapshot: BookSnapshot) async throws {
        try Task.checkCancellation()
        try await prepare(for: snapshot)
        try Task.checkCancellation()
    }

    /// The book of a state as an edit of it finds it. Waits for the declarations, as an edit does.
    public func loaded(_ snapshot: BookSnapshot) async throws -> LiveBook {
        try await prepare(for: snapshot)
        return try book(snapshot)
    }
    /// The book of a state as it is shown. Waits for the declarations, as an edit does. With a template that cannot be read it is the book without one: its sheets are
    /// there, with what `project.json` says of them, but no layouts and no cover.
    public func shown(_ snapshot: BookSnapshot) async throws -> LiveBook {
        do { return try await loaded(snapshot) } catch is TemplateDeclarationsError {
            return try LiveBook.withoutTemplate(project: Array(snapshot.project), photos: Array(snapshot.photos))
        }
    }
    /// The photos, texts and files of a state and where they are used. Waits for the declarations, as an edit does. With a template that cannot be read it
    /// tells of the sources all the same, without layouts and page numbers.
    public func sources(_ snapshot: BookSnapshot) async throws -> BookSources {
        do { try await prepare(for: snapshot) } catch is TemplateDeclarationsError {
            return try LiveBook.withoutTemplate(project: Array(snapshot.project), photos: Array(snapshot.photos)).sources(knowsLayouts: false)
        }
        return try book(snapshot).sources()
    }
    private func book(_ snapshot: BookSnapshot) throws -> LiveBook {
        if let state = snapshot.rulesState as? State, state.reading == declared?.reading { return state.book }
        return try book(project: snapshot.project, photos: snapshot.photos)
    }
    private func book(project: Data, photos: Data) throws -> LiveBook {
        if let known = states.last(where: { $0.project == project && $0.photos == photos }) { return known.book }
        guard let declared else { throw TemplateDeclarationsError.missing }
        let book = try LiveBook(project: Array(project), photos: Array(photos), template: declared.template)
        remember(State(project: project, photos: photos, book: book, reading: declared.reading))
        return book
    }
    private func remember(_ state: State) {
        states.append(state)
        if states.count > Self.maximumStates { states.removeFirst() }
    }

    // MARK: BookRules

    // The session gives a call up after a while, or when its caller does, and cancels it (`RulesCall`). A call that waited for the actor meanwhile ends before it does anything, and a batch between
    // two of its operations. Nothing is remembered of either: a state is kept only once the edit is whole.

    public nonisolated var stagedStates: (any StagedStateReader)? { StagedSnapshots() }

    /// Whether a book can be shown does not depend on its template: nothing here waits for that.
    public func validate(_ book: BookSnapshot) async throws {
        try Task.checkCancellation()
        _ = read(for: book)
        if declared == nil { _ = try BookSchema.load(project: Array(book.project), photos: Array(book.photos)) } else { _ = try self.book(book) }
    }

    /// `commands` is `{ "text": { "id", "contents" }, "label": "..." }` for the contents of a text, or `{ "operations": [...], "label": "..." }`, with the operations of `apply_book_changes`; the label is
    /// optional. The reply is `{ "messages", "unchanged", "affectedSpreads", "affectedCover", "reflow", "renumbered",
    /// "created", "references", "change" }`: `created` lists the new spreads and `references` those that got a name in the
    /// batch, and `change` is a `LiveChange` with the new data of the changed spreads. What is empty is left out, but for
    /// the first of the lists and `affectedSpreads`.
    ///
    /// Any number of operations: an edit of 150 selected spreads is one batch. Who passes on the batch of an agent holds it to
    /// `LiveBook.agentBatchLimit`. `replace_source` is refused unless `context` says what is known of both photos
    /// (`RulesContext.init(originals:)`), as the crops it keeps or resets depend on it.
    public func apply(_ commands: Data, to snapshot: BookSnapshot, context: RulesContext) async throws -> BookChange {
        try await begin(snapshot)
        let request = try JSONParser.parse(commands).object, label = request?.string("label")
        guard let text = request?.object("text") else { return try apply(request?["operations"] ?? .null, label: label, to: snapshot, context) }
        guard let id = text.string("id"), let contents = text.string("contents") else { throw CommandError("INVALID_OPERATION", "A text needs an id and contents.") }
        return try write(contents, to: ExactString(id), label: label, in: snapshot)
    }
    /// A `BookEdit` without a detour over JSON text. Its operations are checked as those that come as text are.
    public func apply(_ commands: any RulesInput, to snapshot: BookSnapshot, context: RulesContext) async throws -> BookChange {
        guard let edit = commands as? BookEdit else { return try await apply(commands.data, to: snapshot, context: context) }
        try await begin(snapshot)
        switch edit.change {
        case .operations(let operations): return try apply(.list(operations.map { Self.json(.record($0)) }), label: edit.label, to: snapshot, context)
        case .text(let id, let contents): return try write(contents.text, to: id, label: edit.label, in: snapshot)
        }
    }
    /// The value as it would be read from its own text, which has no number that is not finite and no -0.
    private static func json(_ value: Value) -> JSON {
        switch value {
        case .number(let number): return number.isFinite ? .number(number == 0 ? 0 : number) : .null
        case .list(let items): return .list(items.map(json))
        case .record(let record): return .record(record.entries.map { ($0.key.text, json($0.value)) })
        case .null, .bool, .text: return value.json
        }
    }

    private func apply(_ operations: JSON, label: String?, to snapshot: BookSnapshot, _ context: RulesContext) throws -> BookChange {
        var before = try book(snapshot)
        // The id the store has for the book. One that `project.json` lacks, or has of another book, is written with the first edit.
        if let id = snapshot.bookID, before.id?.text.lowercased() != id { before.id = nil }
        let edit = try before.applying(operations, limit: nil, random: random, originals: originals(for: operations, in: before, context),
                                       makeID: { snapshot.bookID ?? UUID().uuidString.lowercased() }, goesOn: { try Task.checkCancellation() })
        let label = label ?? edit.messages.first ?? "Book edit"
        // The core gives a book its id when project.json changes anyway, but the store does with any edit.
        var book = edit.book
        if let id = snapshot.bookID, !edit.change.isEmpty, book.id == nil { book.id = ExactString(id) }
        var (edits, state) = files(of: book, edit.change, snapshot, gainsID: book.id != before.id)
        if edit.relocates { try edits.merge(movedTexts(from: before, to: book, snapshot)) { $1 } }
        var change = BookChange(edits: edits, label: label, undoable: !edit.relocates, reply: reply(edit), rulesState: state)
        change.takesSourcesBack = SourceMembership(removedBetween: edit.book, and: before) != SourceMembership()
        return change
    }

    /// A text that has another name in the book's folder takes its file along, so that a save changes both at once. The other files of a book are not the rules' to write.
    private func movedTexts(from old: LiveBook, to new: LiveBook, _ snapshot: BookSnapshot) throws -> [String: FileEdit] {
        let (before, after) = (old.textFiles, new.textFiles)
        var edits: [String: FileEdit] = [:]
        for (id, path) in after {
            // Names that differ only in how an accent is composed are one to the volume and to the store.
            guard let from = before[id], from.text != path.text else { continue }
            guard let contents = snapshot.documents[from.text] else { throw CommandError("SOURCE_NOT_FOUND", "Missing book file: " + from.text) }
            guard snapshot.documents[path.text] == nil else { throw CommandError("DUPLICATE_SOURCE", "Another asset already has this name.") }
            edits[path.text] = .write(contents)
            // Another text may be listed with the same file.
            if !after.values.contains(from) { edits[from.text] = .remove }
        }
        return edits
    }

    /// New contents for a text in the book's folder. The manifests stay as they are.
    private func write(_ contents: String, to id: ExactString, label: String?, in snapshot: BookSnapshot) throws -> BookChange {
        let book = try book(snapshot)
        guard let path = book.textFiles[id]?.text else {
            throw book.lists(id) ? CommandError("LINKED_TEXT", "This text is linked from outside the book. Edit it in the app that it belongs to.")
                : CommandError("SOURCE_NOT_FOUND", "This text is no longer in the book.")
        }
        return BookChange(edits: [path: .write(Data(contents.utf8))], label: label ?? "Text edited")
    }

    /// What `replace_source` has to know. Without it the core would reset every crop.
    private func originals(for operations: JSON, in book: LiveBook, _ context: RulesContext) throws -> [ExactString: PhotoOriginal] {
        let replaced = (operations.array?.items ?? []).enumerated().filter { $1.object?.string("op") == "replace_source" }
        if replaced.isEmpty { return [:] }
        let known = try context.originals()
        for (index, operation) in replaced {
            let photos = ["source", "with"].compactMap { operation.object?.string($0).map(ExactString.init) }
            // Replaced with itself it stays, whatever its size.
            if photos.count == 2, photos[0] == photos[1] { continue }
            // Photos the book does not list are the core's to refuse.
            for photo in photos where book.photos[photo] != nil && !known.keys.contains(photo) {
                throw CommandError("ORIGINALS_UNKNOWN", "ImageFlow does not know the size of these photos yet, so it cannot tell whether their crops still fit. Try again in a moment.",
                                   operationIndex: index)
            }
        }
        return known.compactMapValues { $0 }
    }

    /// The files of a step whose book moved on since, as `ProjectSession.undo` of desktop/project-session.ts puts them
    /// together: photos, texts and files listed since stay listed, and all are where they are now. What the step itself took
    /// out of the book goes again when it is repeated. What it added goes when it is taken back only if the step says so
    /// (`BookStep.takesSourcesBack`). Files are only written where the book lists a text (`textEdits`).
    public func replay(_ step: BookStep, _ direction: BookStep.Direction, on snapshot: BookSnapshot, context: RulesContext) async throws -> BookChange {
        try await begin(snapshot)
        let wanted = direction == .undo ? step.undo : step.redo
        func bytes(_ path: String, otherwise current: Data) -> Data {
            if case .write(let data)? = wanted[path] { return data }
            return current
        }
        let now = try book(snapshot)
        let then = try book(project: bytes("project.json", otherwise: snapshot.project), photos: bytes("photos.json", otherwise: snapshot.photos))
        var removed = SourceMembership()
        if direction == .redo || step.takesSourcesBack {
            let start = direction == .undo ? step.redo : step.undo
            func before(_ path: String, _ current: Data) -> Data { if case .write(let data)? = start[path] { data } else { current } }
            removed = SourceMembership(removedBetween: try book(project: before("project.json", snapshot.project), photos: before("photos.json", snapshot.photos)), and: then)
        }
        try Task.checkCancellation()
        let next = try relocated(then.restored(over: now, membership: removed), step.moved), change = LiveChange(from: now, to: next)
        var (edits, state) = files(of: next, change, snapshot)
        for (path, edit) in textEdits(of: step, direction, then: then, next: next, snapshot) { edits[path] = edit }
        return BookChange(edits: edits, label: step.label, reply: encoded(record(of: change, next)), rulesState: state)
    }

    /// The book with those of its sources that `places` names, by kind and id, in these places.
    private func relocated(_ book: LiveBook, _ places: [String: String]) throws -> LiveBook {
        let sources = places.sorted { $0.key < $1.key }.compactMap { source, path -> JSON? in
            let parts = source.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, book.lists(ExactString(parts[1])) else { return nil }
            return .object(JObject([("kind", .string(parts[0])), ("id", .string(parts[1])), ("path", .string(path))]))
        }
        if sources.isEmpty { return book }
        let operation = JObject([("op", .string("relocate_sources")), ("sources", .array(JArray(sources)))])
        var moved = try book.applying(.array(JArray([.object(operation)])), limit: nil, random: random).book
        moved.id = book.id
        return moved
    }

    /// What a step does to texts. A text may have moved since: its content goes where the text is in `next`, and nowhere if
    /// that file does not hold what the step left there, or if it is not known which text it was. So no step writes a
    /// file that the book does not list, or over a file it knows nothing of.
    private func textEdits(of step: BookStep, _ direction: BookStep.Direction, then: LiveBook, next: LiveBook, _ snapshot: BookSnapshot) -> [String: FileEdit] {
        let (wanted, left) = direction == .undo ? (step.undo, step.redo) : (step.redo, step.undo)
        let files = next.textFiles, listed = Set(files.values)
        func isAsLeft(_ path: String, leftAt origin: String) -> Bool {
            [origin, path].contains { place in
                switch left[place] {
                case .write(let data)?: return snapshot.documents[path] == data
                case .remove?: return snapshot.documents[path] == nil
                case nil: return false
                }
            }
        }
        // Where the text was that is meant: in the state the step leads to, or in the latest that has the file.
        let earlier = [then] + states.reversed().map(\.book)
        var edits: [String: FileEdit] = [:]
        for (path, edit) in wanted where path != "project.json" && path != "photos.json" {
            guard case .write = edit else {
                // A text that stays listed keeps its file.
                if !listed.contains(ExactString(path)) && snapshot.documents[path] != nil { edits[path] = edit }
                continue
            }
            for book in earlier {
                let places = book.textFiles.filter { $0.value == ExactString(path) }.compactMap { files[$0.key]?.text }.filter { isAsLeft($0, leftAt: path) }
                if places.isEmpty { continue }
                for place in places { edits[place] = edit }
                break
            }
        }
        return edits
    }

    /// The files that are new, and the state for the store to keep with them.
    private func files(of book: LiveBook, _ change: LiveChange, _ snapshot: BookSnapshot, gainsID: Bool = false) -> ([String: FileEdit], State?) {
        guard !change.isEmpty, let declared else { return ([:], nil) }
        let isNew = change.project || gainsID
        let project = isNew ? Data(book.projectFile()) : snapshot.project, photos = change.photos ? Data(book.photosFile()) : snapshot.photos
        let state = State(project: project, photos: photos, book: book, reading: declared.reading)
        remember(state)
        var edits: [String: FileEdit] = [:]
        if isNew { edits["project.json"] = .write(project) }
        if change.photos { edits["photos.json"] = .write(photos) }
        return (edits, state)
    }

    // MARK: Replies

    /// What lies between two states of the store, in the form of an edit's reply. The store takes most steps back itself
    /// and has no reply for those; whoever shows the book asks here.
    public func change(from old: BookSnapshot, to new: BookSnapshot) async throws -> Data {
        try await prepare(for: new)
        let (before, after) = try books(old, new)
        return encoded(record(of: LiveChange(from: before, to: after), after))
    }
    /// Two states of the store as the core holds them, to compare. Throws `TemplateDeclarationsError.missing` while there are no declarations, and does not
    /// wait for them.
    public func books(_ old: BookSnapshot, _ new: BookSnapshot) throws -> (LiveBook, LiveBook) { (try book(old), try book(new)) }
    private func record(of change: LiveChange, _ book: LiveBook) -> Record {
        var reply = Record()
        reply.set("change", .record(change.record(with: book)))
        return reply
    }
    private func reply(_ edit: LiveEdit) -> Data {
        var reply = Record()
        reply.set("messages", .list(edit.messages.map { .text(ExactString($0)) }))
        if !edit.unchanged.isEmpty { reply.set("unchanged", .list(edit.unchanged.map { .text(ExactString($0)) })) }
        reply.set("affectedSpreads", .list(edit.affectedSpreads.map { .text($0) }))
        reply.set("affectedCover", .bool(edit.affectsCover))
        reply.set("reflow", .bool(edit.reflow))
        if let renumbered = edit.renumbered { reply.set("renumbered", .text(ExactString(renumbered))) }
        if !edit.created.isEmpty { reply.set("created", .list(edit.created.map { .text($0) })) }
        if !edit.references.isEmpty { reply.set("references", .record(edit.references)) }
        reply.set("change", .record(edit.change.record(with: edit.book)))
        return encoded(reply)
    }
    private func encoded(_ record: Record) -> Data { Data(JSONText.compact(.record(record))) }
}
