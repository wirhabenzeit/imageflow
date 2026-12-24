/// What New Spread adds, as the command that adds it. Which layout that is, is the editor's choice and no rule of the book: the
/// commands `insert_spread` and `insert_page_pair` take any that is allowed.
extension LiveBook {
    /// A new, empty spread behind this one that continues it (`continuedSpread` of src/editing.ts): the same spread layout, or on a sheet shown as
    /// two pages the same page layouts. Otherwise the first layout that fits there, rather one of a whole spread. Behind the closing page
    /// there is no place, so there it goes before that page. nil if there is no such spread, or no layout fits.
    public func newSpread(behind anchor: ExactString) -> Record? {
        guard let at = position(of: anchor) else { return nil }
        let template = context.template, format = template.format
        let index = insertionIndex(behind: at), place = format.position(index, of: spreads.count + 1)
        let layouts = template.layouts.entries.filter { Self.fits($0.value, place) }
        guard let content = continued(spreads[at], place) ?? (layouts.first { $0.value.span == .spread } ?? layouts.first).map({ Self.empty($0.key, $0.value, place) })
        else { return nil }
        var operation = content
        operation.set("after", index == 0 ? .null : .text(spreads[index - 1].id))
        return operation
    }

    /// `insertionAfter` of src/spread-commands.ts: behind the closing page there is no place, so a new spread goes before it.
    func insertionIndex(behind at: Int) -> Int {
        let isClosing = context.template.format.hasSingleEnds && spreads.count > 1 && at == spreads.count - 1 && spreads[at].footprint.span == .page
        return isClosing ? at : at + 1
    }

    /// The layouts that can start an empty book (`firstEditorLayouts`), in the template's order.
    public var firstLayouts: [(id: String, label: String)] {
        let place = context.template.format.position(0, of: 2)
        return context.template.layouts.entries.filter { Self.fits($0.value, place) }.map { ($0.key, $0.value.label) }
    }
    /// The first spread of an empty book, with one of `firstLayouts`; nil for another layout.
    public func firstSpread(_ id: String) -> Record? {
        let place = context.template.format.position(0, of: 2)
        return context.template.layouts[id].flatMap { Self.fits($0, place) ? Self.empty(id, $0, place) : nil }
    }
    /// What a new book of this template starts with (`openingSpreadStates`), as one batch. Empty if the template declares none.
    public var openingSpreads: [Record] { context.template.openingSpreads }

    static func opening(_ entry: JObject) -> Record {
        func content(_ entry: JObject) -> Record {
            var content = Record()
            if let layout = entry.string("layout") { content.set("definition", .text(ExactString(layout))) }
            if let values = entry["params"] { content.set("params", Value(values)) }
            return content
        }
        guard let pages = entry.object("pages") else {
            var operation = content(entry)
            operation.set("op", .text("insert_spread"))
            return operation
        }
        var record = Record()
        for side in PageSide.allCases { if let page = pages.object(side.rawValue) { record.set(ExactString(side.rawValue), .record(content(page))) } }
        return insertion("insert_page_pair", "pages", .record(record))
    }

    /// `editorLayoutsAt`: where a whole spread has to stand, a page layout can too, beside a blank page.
    static func fits(_ layout: Layout, _ place: Position) -> Bool {
        switch place {
        case .spread: return layout.span == .spread || layout.sides?.isEmpty != true
        case .page: return layout.span == .page
        case .end(let side): return layout.span == .page && layout.sides?.contains(side) != false
        }
    }
    /// `newEditorSpread`, for a layout that fits.
    private static func empty(_ id: String, _ layout: Layout, _ place: Position) -> Record {
        guard place == .spread, layout.span == .page else { return insertion("insert_spread", "definition", .text(ExactString(id))) }
        return pair([(layout.sides?.contains(.left) != false ? .left : .right, id)])
    }
    private func continued(_ previous: Sheet, _ place: Position) -> Record? {
        let layouts = context.template.layouts
        guard previous.isSplit else {
            guard let id = previous.state(nil)?["definition"]?.text?.text, let layout = layouts[id], Self.fits(layout, place) else { return nil }
            // A single end page is not repeated in the middle of the book.
            if place == .spread, layout.span == .page { return nil }
            return Self.empty(id, layout, place)
        }
        guard place == .spread else { return nil }
        let pages = PageSide.allCases.compactMap { side -> (PageSide, String)? in
            guard let id = previous.state(side)?["definition"]?.text?.text, let layout = layouts[id], layout.span == .page, layout.sides?.contains(side) != false else { return nil }
            return (side, id)
        }
        return pages.isEmpty ? nil : Self.pair(pages)
    }
    private static func pair(_ pages: [(PageSide, String)]) -> Record {
        var record = Record()
        for (side, id) in pages {
            var page = Record()
            page.set("definition", .text(ExactString(id)))
            record.set(ExactString(side.rawValue), .record(page))
        }
        return insertion("insert_page_pair", "pages", .record(record))
    }
    private static func insertion(_ name: ExactString, _ key: ExactString, _ value: Value) -> Record {
        var record = Record()
        record.set("op", .text(name))
        record.set(key, value)
        return record
    }
}
