/// What New Spread adds, as the command that adds it. Which layout that is, is the editor's choice and no rule of the book: the
/// commands `insert_spread` and `insert_page_pair` take any that is allowed.
extension LiveBook {
    /// A new, empty spread behind this one that continues it (`continuedSpread` of src/editing.ts): the same spread layout, or on a sheet shown as
    /// two pages the same page layouts. Otherwise the first layout that fits there, rather one of a whole spread. Behind the closing page
    /// there is no place, so there it goes before that page. nil if there is no such spread, or no layout fits.
    public func newSpread(behind anchor: ExactString) -> EditOperation? {
        guard let at = position(of: anchor) else { return nil }
        let template = context.template, format = template.format
        let index = insertionIndex(behind: at), place = format.position(index, of: spreads.count + 1)
        let layouts = template.layouts.entries.filter { Self.fits($0.value, place) }
        let target = NewSpreadPlace(index == 0 ? .first : .after(spreads[index - 1].id))
        return continued(spreads[at], place, at: target) ?? (layouts.first { $0.value.span == .spread } ?? layouts.first).map { Self.empty($0.key, $0.value, place, at: target) }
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
    public func firstSpread(_ id: String) -> EditOperation? {
        let place = context.template.format.position(0, of: 2)
        return context.template.layouts[id].flatMap { Self.fits($0, place) ? Self.empty(id, $0, place) : nil }
    }
    /// What a new book of this template starts with (`openingSpreadStates`), as one batch. Empty if the template declares none.
    public var openingSpreads: [EditOperation] { context.template.openingSpreads }

    /// Reads what the template declares as any other record: of what has another form, the rules say so when it is asked for.
    static func opening(_ entry: JObject) -> EditOperation {
        func content(_ entry: JObject) -> Record {
            var content = Record()
            if let layout = entry.string("layout") { content.set("definition", .string(layout)) }
            if let values = entry["params"] { content.set("params", Value(values)) }
            return content
        }
        guard let pages = entry.object("pages") else {
            var operation = content(entry)
            operation.set("op", .string(OperationName.insertSpread.rawValue))
            return EditOperation(operation)
        }
        var record = Record()
        for side in PageSide.allCases { if let page = pages.object(side.rawValue) { record.set(ExactString(side.rawValue), .record(content(page))) } }
        return EditOperation(Record(["op": .string(OperationName.insertPagePair.rawValue), "pages": .record(record)]))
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
    private static func empty(_ id: String, _ layout: Layout, _ place: Position, at target: NewSpreadPlace = NewSpreadPlace()) -> EditOperation {
        guard place == .spread, layout.span == .page else { return .insertSpread(ExactString(id), at: target) }
        let page = NewPage(ExactString(id))
        return layout.sides?.contains(.left) != false ? .insertPagePair(left: page, right: nil, at: target) : .insertPagePair(left: nil, right: page, at: target)
    }
    private func continued(_ previous: Sheet, _ place: Position, at target: NewSpreadPlace) -> EditOperation? {
        let layouts = context.template.layouts
        guard previous.isSplit else {
            guard let id = previous.state(nil)?["definition"]?.text?.text, let layout = layouts[id], Self.fits(layout, place) else { return nil }
            // A single end page is not repeated in the middle of the book.
            if place == .spread, layout.span == .page { return nil }
            return Self.empty(id, layout, place, at: target)
        }
        guard place == .spread else { return nil }
        func page(_ side: PageSide) -> NewPage? {
            guard let id = previous.state(side)?["definition"]?.text, let layout = layouts[id.text], layout.span == .page, layout.sides?.contains(side) != false else { return nil }
            return NewPage(id)
        }
        let left = page(.left), right = page(.right)
        return left == nil && right == nil ? nil : .insertPagePair(left: left, right: right, at: target)
    }
}
