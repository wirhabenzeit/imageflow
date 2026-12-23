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
    /// Whether what is said of the photos, texts and files may be another: which there are, and on which pages each is.
    public let concernsSources: Bool
    public init(change: String, sheets: Set<String>?, concernsSources: Bool = true) { (self.change, self.sheets, self.concernsSources) = (change, sheets, concernsSources) }
}

extension EditQueue {
    /// nil when it cannot be said, as without the template's declarations: then everything may be different.
    public func difference(from old: FollowerBook, to new: FollowerBook) async -> BookDifference? {
        guard let (before, after) = try? await rules.books(old.snapshot, new.snapshot) else { return nil }
        let change = LiveChange(from: before, to: after)
        return BookDifference(change: String(decoding: JSONText.compact(.record(change.record(with: after))), as: UTF8.self), sheets: change.sheets(from: before, to: after),
                              concernsSources: change.concernsSources(from: before, to: after))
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

    /// False only for what is known to place nothing: a parameter that named no source and names none, and how a photo lies in its box.
    /// A parameter of any type may hold the id of a source, and a layout decides what is shown and which numbers the pages have.
    func concernsSources(from old: LiveBook, to new: LiveBook) -> Bool {
        if old.id != new.id || order != .same || !fields.isEmpty || !sources.isEmpty { return true }
        func isSource(_ id: ExactString) -> Bool {
            new.lists(id)
        }
        func names(_ value: Value) -> Bool {
            switch value {
            case .text(let id): return isSource(id)
            case .list(let items): return items.contains(where: names)
            case .record(let record): return record.entries.contains { names($0.value) }
            case .null, .bool, .number: return false
            }
        }
        /// Whether `matters` for one of the members in which the two differ.
        func differ(_ a: Record?, _ b: Record?, _ matters: (ExactString, Value?, Value?) -> Bool) -> Bool {
            let keys = Set(((a?.entries ?? []) + (b?.entries ?? [])).map(\.key))
            return keys.contains { key in
                let (was, now) = (a?[key], b?[key])
                return was != now && matters(key, was, now)
            }
        }
        func parameters(_ a: Record?, _ b: Record?) -> Bool { differ(a, b) { _, was, now in was.map(names) == true || now.map(names) == true } }
        func holders(_ a: Value?, _ b: Value?) -> Bool {
            differ(a?.record, b?.record) { _, was, now in
                differ(was?.record, now?.record) { key, was, now in
                    switch key {
                    case "params": return parameters(was?.record, now?.record)
                    case "crops", "focus", "rotation", "mirror": return false
                    default: return true
                    }
                }
            }
        }
        func state(_ a: Record?, _ b: Record?) -> Bool {
            differ(a, b) { key, was, now in
                switch key {
                case "params": return parameters(was?.record, now?.record)
                case "boxes", "elements": return holders(was, now)
                case "pages": return differ(was?.record, now?.record) { _, was, now in was == nil || now == nil || state(was?.record, now?.record) }
                default: return true
                }
            }
        }
        if isDocumentWide, parameters(old.parameters, new.parameters) { return true }
        return ((cover ? [coverID] : []) + spreads.map(\.id)).contains { id in
            guard let was = old.sheet(id), let now = new.sheet(id) else { return true }
            return state(was.record, now.record)
        }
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
