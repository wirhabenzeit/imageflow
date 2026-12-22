import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// The document core as the rules of an open book: it stands between the store, which keeps a book as bytes, and the core,
/// which keeps it as a `LiveBook`.
///
/// The store hands over whole files with every call and goes back to earlier files itself. So the states that are in
/// memory are found again by their bytes. Not by the revision: the store lets `validate` see new files under the
/// revision of the old ones.
public actor SwiftBookRules: BookRules {
    private struct State { let project: Data, photos: Data, book: LiveBook }
    /// The latest last. Their files are the ones the store's own history keeps, so they cost little more than that.
    private var states: [State] = []
    private static let maximumStates = 101
    private var template: Template

    /// `template`: what the book's template declares in its default format, as `templateInfo(chooseFormat(template))` of
    /// src/template.tsx gives it, in JSON. It has to be the default format, whatever the book chose: the declarations do not
    /// say which one that is, and a book that chose none opens in the one they were read for.
    public init(template: Data) throws { self.template = try Template(json: Array(template)) }

    /// The template was edited; `template` is as in `init`. That the book has another of its formats needs no call: a state
    /// goes by its own choice, and one without a choice by the default format.
    public func use(template: Data) throws {
        self.template = try Template(json: Array(template))
        states = []
    }

    private func book(_ snapshot: BookSnapshot) throws -> LiveBook { try book(project: snapshot.project, photos: snapshot.photos) }
    private func book(project: Data, photos: Data) throws -> LiveBook {
        if let known = states.last(where: { $0.project == project && $0.photos == photos }) { return known.book }
        let book = try LiveBook(project: Array(project), photos: Array(photos), template: template)
        remember(State(project: project, photos: photos, book: book))
        return book
    }
    private func remember(_ state: State) {
        states.append(state)
        if states.count > Self.maximumStates { states.removeFirst() }
    }

    // MARK: BookRules

    public func validate(_ book: BookSnapshot) throws { _ = try self.book(book) }

    /// `commands` is `{ "operations": [...], "label": "..." }`, with the operations of `apply_book_changes`; the label is
    /// optional. The reply is `{ "messages", "unchanged", "affectedSpreads", "affectedCover", "reflow", "renumbered",
    /// "created", "references", "change" }`: `created` lists the new spreads and `references` those that got a name in the
    /// batch, and `change` is a `LiveChange` with the new data of the changed spreads. What is empty is left out, but for
    /// the first of the lists and `affectedSpreads`.
    public func apply(_ commands: Data, to snapshot: BookSnapshot, context: RulesContext) throws -> BookChange {
        let request = try JSONParser.parse(commands).object, before = try book(snapshot)
        let edit = try before.applying(request?["operations"] ?? .null)
        let label = request?.string("label") ?? edit.messages.first ?? "Book edit"
        return BookChange(edits: files(of: edit.book, edit.change, snapshot), label: label, reply: reply(edit))
    }

    /// The files of a step whose book moved on since, as `ProjectSession.undo` of desktop/project-session.ts puts them
    /// together: photos, texts and files listed since stay listed, and all are where they are now. What the step itself took
    /// out of the book goes again when it is repeated. (What it added stays when it is taken back, as the store wants it;
    /// `ProjectSession.undo` takes it out.) Files are only written where the book lists a text (`textEdits`).
    public func replay(_ step: BookStep, _ direction: BookStep.Direction, on snapshot: BookSnapshot, context: RulesContext) throws -> BookChange {
        let wanted = direction == .undo ? step.undo : step.redo
        func bytes(_ path: String, otherwise current: Data) -> Data {
            if case .write(let data)? = wanted[path] { return data }
            return current
        }
        let now = try book(snapshot)
        let then = try book(project: bytes("project.json", otherwise: snapshot.project), photos: bytes("photos.json", otherwise: snapshot.photos))
        var removed = SourceMembership()
        if direction == .redo {
            func before(_ path: String, _ current: Data) -> Data { if case .write(let data)? = step.undo[path] { data } else { current } }
            removed = SourceMembership(removedBetween: try book(project: before("project.json", snapshot.project), photos: before("photos.json", snapshot.photos)), and: then)
        }
        let next = try then.restored(over: now, membership: removed), change = LiveChange(from: now, to: next)
        var edits = files(of: next, change, snapshot)
        for (path, edit) in textEdits(of: step, direction, then: then, next: next, snapshot) { edits[path] = edit }
        return BookChange(edits: edits, label: step.label, reply: encoded(record(of: change, next)))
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

    private func files(of book: LiveBook, _ change: LiveChange, _ snapshot: BookSnapshot) -> [String: FileEdit] {
        if change.isEmpty { return [:] }
        let project = change.project ? Data(book.projectFile()) : snapshot.project, photos = change.photos ? Data(book.photosFile()) : snapshot.photos
        remember(State(project: project, photos: photos, book: book))
        var edits: [String: FileEdit] = [:]
        if change.project { edits["project.json"] = .write(project) }
        if change.photos { edits["photos.json"] = .write(photos) }
        return edits
    }

    // MARK: Replies

    /// What lies between two states of the store, in the form of an edit's reply. The store takes most steps back itself
    /// and has no reply for those; whoever shows the book asks here.
    public func change(from old: BookSnapshot, to new: BookSnapshot) throws -> Data {
        let (before, after) = (try book(old), try book(new))
        return encoded(record(of: LiveChange(from: before, to: after), after))
    }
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
