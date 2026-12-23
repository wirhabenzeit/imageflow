import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules

/// What lies between two states of a book, for whoever shows the first and is to show the second.
public struct BookDifference: Sendable {
    /// A `LiveChange` with the new data of the changed sheets, as JSON.
    public let change: String
    /// The sheets that may look different; nil for all of them.
    public let sheets: Set<String>?
    public init(change: String, sheets: Set<String>?) { (self.change, self.sheets) = (change, sheets) }
}

extension EditQueue {
    /// nil when it cannot be said, as without the template's declarations: then everything may be different.
    public func difference(from old: FollowerBook, to new: FollowerBook) async -> BookDifference? {
        guard let (before, after) = try? await rules.books(old.snapshot, new.snapshot) else { return nil }
        let change = LiveChange(from: before, to: after)
        return BookDifference(change: String(decoding: JSONText.compact(.record(change.record(with: after))), as: UTF8.self), sheets: change.sheets(from: before, to: after))
    }
}

extension LiveChange {
    /// The changed sheets, those with other page numbers, and those a text runs through that a changed sheet has or had.
    func sheets(from old: LiveBook, to new: LiveBook) -> Set<String>? {
        // Any sheet may show the title, a parameter of the document or a photo's description.
        if isDocumentWide || !fields.isEmpty || !sources.isEmpty { return nil }
        let ids = new.spreads.map(\.id)
        var found = Set(spreads.map(\.id))
        if cover { found.insert(coverID) }
        switch order {
        case .same: break
        case .moved(_, let from, let to): found.formUnion(ids[min(from, to)...max(from, to)])
        case .replaced(let start, _, _): found.formUnion(ids[min(start, ids.count)...])
        }
        let before = Dictionary(old.spreads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var texts = old.spreads.filter { new.position(of: $0.id) == nil }.reduce(into: Set<ExactString>()) { $0.formUnion($1.texts) }
        for id in found { texts.formUnion((new.sheet(id)?.texts ?? []).union(before[id]?.texts ?? [])) }
        if !texts.isEmpty { for sheet in new.spreads where !sheet.texts.isDisjoint(with: texts) { found.insert(sheet.id) } }
        return Set(found.map(\.text))
    }
}

private extension Sheet {
    /// The texts in its boxes.
    var texts: Set<ExactString> {
        func inBoxes(_ state: Record?) -> [ExactString] { (state?["boxes"]?.record?.entries ?? []).compactMap { $0.value.record?["text"]?.text } }
        let pages = record["pages"]?.record?.entries.flatMap { inBoxes($0.value.record) } ?? []
        return Set(inBoxes(record) + pages)
    }
}
