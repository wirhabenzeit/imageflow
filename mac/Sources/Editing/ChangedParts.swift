import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules

/// The parts of a book in which two states of it differ, to tell whether two changes of the same book are beside one another.
struct ChangedParts {
    private enum Part: Hashable {
        /// A spread or the cover; one that is shown as two pages by page, with nil for what belongs to neither.
        case sheet(ExactString, PageSide?)
        case order
        case parameter(ExactString), field(ExactString)
        case source(LiveChange.SourceKind, ExactString)
    }
    /// With the new value, where it is small enough to say that both changes came to the same.
    private var parts: [Part: Value?] = [:]

    init(from old: LiveBook, to new: LiveBook) {
        let change = LiveChange(from: old, to: new)
        for place in change.spreads { addSheet(place.id, old.sheet(place.id), new.sheet(place.id)) }
        if change.order != .same {
            add(.order)
            // Whoever takes a spread out has seen it as it was.
            for sheet in old.spreads where new.sheet(sheet.id) == nil { addSheet(sheet.id, sheet, nil) }
        }
        if change.cover { addSheet(coverID, nil, nil) }
        for parameter in change.parameters { add(.parameter(parameter.address.key), parameter.value) }
        for field in change.fields { add(.field(field.key), field.value) }
        for source in change.sources { add(.source(source.kind, source.id), source.entry) }
    }
    private mutating func add(_ part: Part, _ value: Value? = nil) { parts[part] = .some(value) }
    private mutating func addSheet(_ id: ExactString, _ old: Sheet?, _ new: Sheet?) {
        let pages: ExactString = "pages"
        if let old, let new, old.isSplit, new.isSplit, old.record.removing([pages]) == new.record.removing([pages]) {
            for side in PageSide.allCases where old.state(side) != new.state(side) { add(.sheet(id, side)) }
        } else {
            for side in [nil] + PageSide.allCases.map(Optional.some) { add(.sheet(id, side)) }
        }
    }

    /// Another format or template: every sheet is laid out anew, and the cover may be another one, though none of them has other contents.
    private var concernsAllSheets: Bool { concernsTemplate || parts.keys.contains(.field("format")) }
    private var concernsTemplate: Bool { parts.keys.contains(.field("template")) }
    private var concernsSheets: Bool { parts.keys.contains { if case .sheet = $0 { true } else { false } } }

    /// Whether this change, by the user, has nothing in common with the `other` one, which came first.
    ///
    /// What was chosen before another format or template was not chosen for that one, whatever it is about: a crop, a setting of the book, or a format itself. The other way round a format is
    /// one of the whole book, whatever its sheets hold by then: `select_format` leaves them as they are, so it takes nothing back that came first. A setting of the book is beside every
    /// change but one of the same setting to another value.
    func isBeside(_ other: ChangedParts) -> Bool {
        guard !other.concernsAllSheets, !(concernsTemplate && other.concernsSheets) else { return false }
        return parts.allSatisfy { part, value in
            guard let theirs = other.parts[part] else { return true }
            switch part {
            case .sheet, .order: return false
            case .parameter, .field, .source: return theirs == value
            }
        }
    }
}

extension EditQueue {
    /// The book as it is now, if the edit has nothing in common with what has changed since its sender saw the book: neither in what it changes there, nor in what it changes now. The first
    /// alone would let it write over a newer value where it only repeats the older one. nil if it has, and if that cannot be told, as for a book that was seen long ago. Throws the
    /// rules' reason if the edit is beside the change and cannot be carried out in the book as it is now.
    func revision(beside request: EditRequest) async throws -> BookRevision? {
        guard let seen = known(request.basedOn) else { return nil }
        let commands: BookEdit
        switch request.edit {
        case .operations(let operations): commands = EditRequest.commands(operations, label: nil)
        case .text(let id, let contents): commands = EditRequest.text(id, contents: contents, label: nil)
        case .undo, .redo: return nil
        }
        let now = await session.current.snapshot
        guard Self.template(seen) == Self.template(now), let (before, theirs) = try? await rules.books(seen, now) else { return nil }
        let others = ChangedParts(from: before, to: theirs)
        /// Whether what the edit makes of `book` is beside the others' change.
        func isBeside(_ change: BookChange, in book: BookSnapshot) async -> Bool {
            var documents = book.documents
            for (path, edit) in change.edits {
                guard case .write(let bytes) = edit else { return false }
                // The manifests are compared by what is in them.
                if path != "project.json", path != "photos.json", seen.documents[path] != now.documents[path] { return false }
                documents[path] = bytes
            }
            let edited = BookSnapshot(revision: BookRevision(id: UUID().uuidString.lowercased()), folder: book.folder, bookID: book.bookID, documents: documents, resources: book.resources, rulesState: change.rulesState)
            guard let (old, new) = try? await rules.books(book, edited) else { return false }
            return ChangedParts(from: old, to: new).isBeside(others)
        }
        guard let wanted = try? await rules.apply(commands, to: seen, context: request.context), await isBeside(wanted, in: seen) else { return nil }
        let change = try await rules.apply(commands, to: now, context: request.context)
        return await isBeside(change, in: now) ? now.revision : nil
    }
    /// The template's files, which are no documents of the book.
    private static func template(_ book: BookSnapshot) -> [String: FileStamp] { book.resources.filter { $0.key.hasPrefix("template/") } }
}
