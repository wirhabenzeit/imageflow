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

    func isBeside(_ other: ChangedParts) -> Bool {
        parts.allSatisfy { part, value in
            guard let theirs = other.parts[part] else { return true }
            switch part {
            case .sheet, .order: return false
            case .parameter, .field, .source: return theirs == value
            }
        }
    }
}

extension EditQueue {
    /// The book as it is now, if the edit means the same in it as in the one its sender saw: carried out there, it changes no part that has changed since. nil if it would, and
    /// if that cannot be told, as for a book that was seen long ago.
    func revision(beside request: EditRequest) async -> BookRevision? {
        guard let seen = known(request.basedOn) else { return nil }
        let commands: Data
        switch request.edit {
        case .operations(let operations): commands = EditRequest.commands(operations, label: nil)
        case .text(let id, let contents): commands = EditRequest.text(id, contents: contents, label: nil)
        case .undo, .redo: return nil
        }
        let now = await session.current.snapshot
        guard let wanted = try? await rules.apply(commands, to: seen, context: request.context) else { return nil }
        var documents = seen.documents
        for (path, edit) in wanted.edits {
            guard case .write(let bytes) = edit else { return nil }
            // The manifests are compared by what is in them.
            if path != "project.json", path != "photos.json", seen.documents[path] != now.documents[path] { return nil }
            documents[path] = bytes
        }
        let edited = BookSnapshot(revision: BookRevision(id: UUID().uuidString.lowercased()), folder: seen.folder, bookID: seen.bookID, documents: documents, resources: seen.resources, rulesState: wanted.rulesState)
        guard let (before, mine) = try? await rules.books(seen, edited), let (_, theirs) = try? await rules.books(seen, now) else { return nil }
        return ChangedParts(from: before, to: mine).isBeside(ChangedParts(from: before, to: theirs)) ? now.revision : nil
    }
}
