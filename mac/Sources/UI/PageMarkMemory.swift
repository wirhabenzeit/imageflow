import Foundation
import ImageFlowBookCore
import ImageFlowPageChannel

/// What the live page has marked, as it last said: which settings of a layout are edited on the page itself, so that the Inspector leaves them out, and the texts there
/// are on the sheet it shows. The page says it once a sheet is drawn with the layout it has. Until then a layout has what it had the last time (as `editedOnPage` of src/Inspector.tsx).
public struct PageMarkMemory: Sendable {
    public struct Place: Hashable, Sendable {
        public let sheet: String, page: PageSide?

        public init(sheet: String, page: PageSide?) {
            self.sheet = sheet
            self.page = page
        }
    }
    private struct Layout: Hashable { let template: String, id: String }
    private struct Shown { let layout: String, targets: [PageMark] }

    private var shown: [Place: Shown] = [:]
    /// Of each layout, by the page of the last sheet that was drawn with it.
    private var seen: [Layout: [PageMark]] = [:]

    public init() {}

    /// False if that was known.
    public mutating func take(_ marks: PageMarks, template: String) -> Bool {
        var isNews = false
        // Only the sheet on show can be drawn otherwise without a word about it.
        shown = shown.filter { $0.key.sheet == marks.spread }
        for place in marks.places {
            let key = Place(sheet: marks.spread, page: place.page.flatMap(PageSide.init)), layout = Layout(template: template, id: place.layout)
            isNews = isNews || seen[layout] != place.targets || shown[key].map { $0.layout != place.layout || $0.targets != place.targets } ?? true
            shown[key] = Shown(layout: place.layout, targets: place.targets)
            seen[layout] = place.targets
        }
        return isNews
    }
    /// The marks of a layout, by the box or element each is on; nil if the page has not drawn it yet.
    public func marks(of layout: String, template: String) -> [(owner: ParameterAddress.Owner, edits: [String])]? {
        seen[Layout(template: template, id: layout)]?.map { mark in
            switch mark.owner?.type {
            case nil: return (.layout, mark.edits)
            case "element": return (.element(ExactString(mark.owner!.id)), mark.edits)
            default: return (.box(ExactString(mark.owner!.id)), mark.edits)
            }
        }
    }
    /// The texts of the layout itself that are marked on this place, in reading order, each once.
    public func texts(on place: Place, layout: String) -> [PageMark] {
        guard let shown = shown[place], shown.layout == layout else { return [] }
        var known = Set<[String]>()
        return shown.targets.filter { $0.owner == nil && !$0.edits.isEmpty }.sorted { $0.order < $1.order }.filter { known.insert($0.edits).inserted }
    }
}

extension InspectorContentItem {
    /// The row of a marked text: named by the settings it edits, with what the first of them holds.
    public init?(_ text: PageMark, fields: [InspectorModel.Field], page: PageSide?) {
        let own = text.edits.compactMap { path in fields.first { $0.target.editPath == path } }
        guard let first = own.first else { return nil }
        // As a reader sees it: without the marks of inline Markdown, and on one line.
        let words = first.parameter.plainText(first.value.words).split(whereSeparator: \.isNewline).joined(separator: " ")
        let key = text.edits.joined(separator: " ")
        self.init(id: "field:" + key + (page.map { "@" + $0.rawValue } ?? ""), kind: .marked(edits: text.edits, occurrence: text.occurrence), label: own.map(\.label).joined(separator: ", "), value: words.isEmpty ? "Empty" : words, page: page)
    }
}
