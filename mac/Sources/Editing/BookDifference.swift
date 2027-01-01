import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules

/// What lies between two states of a book, for whoever shows the first and is to show the second.
public struct BookDifference: Sendable {
    /// A `LiveChange` with the new data of the changed sheets, as JSON.
    public let change: String
    /// The sheets that may look different; nil for all of them. Also one that is the same in both, but was another in a book in between: what was read then may still be on show.
    public let sheets: Set<String>?
    /// Whether what is said of the photos, texts and files may be another, or was in between: which there are, and on which pages each is.
    public let concernsSources: Bool
    public init(change: String, sheets: Set<String>?, concernsSources: Bool = true) { (self.change, self.sheets, self.concernsSources) = (change, sheets, concernsSources) }
}

extension EditQueue {
    /// `new` is the book that a follower got after `old`; a follower that missed too many of those in between is to read everything anew (`FollowerBook.needsReload`). nil when it cannot be said, as without the template's declarations: then everything may be different.
    public func difference(from old: FollowerBook, to new: FollowerBook) async -> BookDifference? {
        guard let (before, after) = try? await rules.books(old.snapshot, new.snapshot) else { return nil }
        let change = LiveChange(from: before, to: after)
        // What is in a text or in the template shows on sheets that are the same in both.
        func others(_ book: BookSnapshot) -> [String: Data] { book.documents.filter { $0.key != "project.json" && $0.key != "photos.json" } }
        var sheets = Set<String>?.some([]), concernsSources = false, last = (snapshot: old.snapshot, book: before)
        // An edit and its Undo leave no difference, and yet a panel may have been read in between.
        for next in (new.passed ?? []) + [new.snapshot] {
            guard let (_, book) = try? await rules.books(last.snapshot, next) else { return nil }
            let step = new.passed?.isEmpty == false ? LiveChange(from: last.book, to: book) : change
            let isElsewhere = new.needsReload && (others(last.snapshot) != others(next) || last.snapshot.resources != next.resources)
            sheets = isElsewhere ? nil : step.sheets(from: last.book, to: book).flatMap { sheets?.union($0) }
            concernsSources = concernsSources || step.concernsSources(from: last.book, to: book)
            last = (next, book)
        }
        return BookDifference(change: String(decoding: JSONText.compact(.record(change.record(with: after))), as: UTF8.self), sheets: new.passed == nil ? nil : sheets, concernsSources: concernsSources)
    }
}

extension LiveChange {
    /// The changed sheets, those with other page numbers, and those a text runs through that a changed sheet has or had.
    func sheets(from old: LiveBook, to new: LiveBook) -> Set<String>? {
        // Any sheet may show the title, a parameter of the document or a photo's description. A photo that comes or goes shows only where the sheet names it.
        let isOther = sources.contains { source in source.kind != .photos || source.entry != nil && old.photos[source.id] != nil }
        if isDocumentWide || !fields.isEmpty || isOther { return nil }
        let ids = new.spreads.map(\.id)
        var found = Set(spreads.map(\.id))
        if cover { found.insert(coverID) }
        switch order {
        case .same: break
        case .moved(_, let from, let to): found.formUnion(ids[min(from, to)...max(from, to)])
        case .replaced(let start, _, _): found.formUnion(ids[min(start, ids.count)...])
        }
        let before = Dictionary(old.spreads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var texts = old.spreads.filter { new.position(of: $0.id) == nil }.reduce(into: Set<ExactString>()) { $0.formUnion($1.named("text")) }
        for id in found { texts.formUnion((new.sheet(id)?.named("text") ?? []).union(before[id]?.named("text") ?? [])) }
        if !texts.isEmpty { for sheet in new.spreads where !sheet.named("text").isDisjoint(with: texts) { found.insert(sheet.id) } }
        // One that another program listed or took out may be named by a sheet that is as it was.
        let photos = Set(sources.map(\.id))
        if !photos.isEmpty { for sheet in new.spreads + (new.cover.map { [$0] } ?? []) where !sheet.named("photo").isDisjoint(with: photos) { found.insert(sheet.id) } }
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
    /// The texts or photos in its boxes: `key` is `text` or `photo`.
    func named(_ key: ExactString) -> Set<ExactString> {
        func inBoxes(_ state: Record?) -> [ExactString] { (state?["boxes"]?.record?.entries ?? []).compactMap { $0.value.record?[key]?.text } }
        let pages = record["pages"]?.record?.entries.flatMap { inBoxes($0.value.record) } ?? []
        return Set(inBoxes(record) + pages)
    }
}
