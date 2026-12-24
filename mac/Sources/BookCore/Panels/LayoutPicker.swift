/// The layouts that a sheet can have, for the layout picker (`layoutsState` of mac/service/backend.ts).
public struct LayoutPicker: Equatable, Sendable {
    public struct Choice: Equatable, Sendable {
        /// The layout's ID, or `blankPage`.
        public let id: String
        /// What the layout is called, or its family if that has a picker: one tile then stands for all its variants.
        public let label: String
        /// False for a tile that only keeps its place, such as a layout for the other page: choosing it is refused.
        public let isAllowed: Bool
        public let span: Span
        /// What choosing it does to the content: "Hero moves to the left page". Empty if nothing is worth saying.
        public let consequence: String
        /// Of the tile.
        public let aspectRatio: Double
    }
    /// What a choice calls ImageFlow's blank page, which is no layout of the template.
    public static let blankPage = "__blank__"

    /// A spread, or the cover (`coverID`).
    public let sheet: ExactString
    /// The page the choices are for; nil for the whole sheet.
    public let page: PageSide?
    /// The layout it has. nil for the blank page.
    public let current: String?
    /// Those for the whole sheet first.
    public let choices: [Choice]
}

extension LiveBook {
    /// The picker for a sheet, or for one of its pages; nil for a sheet the book does not have. A sheet shown as pages has
    /// a layout for each, so without a `page` it is the left one's.
    public func layoutPicker(for id: ExactString, page: PageSide? = nil) -> LayoutPicker? {
        guard let sheet = listedSheet(id) else { return nil }
        func definition(_ state: Record?) -> String? { state?["definition"]?.text.flatMap { $0.text.isEmpty ? nil : $0.text } }
        if id == coverID { return LayoutPicker(sheet: id, page: nil, current: definition(sheet.record), choices: coverChoices) }
        guard let position = position(of: id) else { return nil }
        let page = page ?? (sheet.isSplit ? .left : nil)
        return LayoutPicker(sheet: id, page: page, current: definition(sheet.state(sheet.isSplit ? page : nil)), choices: choices(for: sheet, at: position, page: page))
    }

    /// The sheet with this ID among those the window lists: the cover is one only if the format has a cover for this
    /// number of pages.
    func listedSheet(_ id: ExactString) -> Sheet? {
        id == coverID && (context.defaultCover == nil || resolvedCover == nil) ? nil : sheet(id)
    }
    private var resolvedCover: ResolvedCover? {
        context.template.resolvedCover(interiorPages: context.template.format.pageSequence(spreads.map(\.footprint)).count)
    }

    /// The cover has no place among the pages, so each of its layouts fits; and its content stays, by its IDs.
    private var coverChoices: [LayoutPicker.Choice] {
        let template = context.template, ratio = resolvedCover?.geometry.sheet.aspectRatio ?? template.format.geometry?.sheetAspectRatio ?? 1
        return template.coverLayouts(fitting: template.formatID).entries.map {
            .init(id: $0.key, label: $0.value.label, isAllowed: true, span: .spread, consequence: "", aspectRatio: ratio)
        }
    }

    private func choices(for sheet: Sheet, at index: Int, page: PageSide?) -> [LayoutPicker.Choice] {
        let template = context.template, format = template.format, layouts = template.layouts, geometry = format.geometry
        let position = format.position(index, of: spreads.count), spread = sheet.record.object
        func ratio(_ span: Span) -> Double { (span == .page ? geometry?.pageAspectRatio : geometry?.sheetAspectRatio) ?? 1 }
        /// nil for the blank page.
        func consequence(_ id: String?) -> String {
            // `editorLayoutTarget`: at a full spread, a page layout is for one page.
            let isForPage = position == .spread && id.map { layouts[$0]?.span == .page } ?? true
            let target = LayoutTarget(definition: id, page: isForPage ? page ?? .left : nil, side: page ?? .left)
            return (try? LayoutPlanner.plan(spread, target, layouts, random: .system).summary) ?? ""
        }

        var choices = template.pickerTiles(current: sheet.state(sheet.isSplit ? page ?? .left : nil)?["definition"]?.text?.text, at: position, page: page).map { id, layout, isAllowed in
            LayoutPicker.Choice(id: id, label: template.pickerFamily(of: id).flatMap { template.families[$0]?.label } ?? layout.label, isAllowed: isAllowed,
                                span: layout.span, consequence: consequence(id), aspectRatio: ratio(layout.span))
        }
        choices = choices.filter { $0.span == .spread } + choices.filter { $0.span == .page }
        if position == .spread {
            choices.append(.init(id: LayoutPicker.blankPage, label: Layout.blankPage.label, isAllowed: true, span: .page, consequence: consequence(nil), aspectRatio: ratio(.page)))
        }
        return choices
    }
}

private extension Template {
    /// `editorLayoutChoices`: whether a layout can be chosen for a place in the book, or for one page of a spread there.
    func isChoice(_ layout: Layout, at position: Position, page: PageSide?) -> Bool {
        switch position {
        case .page: return layout.span == .page
        case .spread: return isChoice(layout, forPage: page ?? .left)
        case .end(let side): return layout.span == .page && isChoice(layout, forPage: side)
        }
    }
    /// `editorLayoutPreviews` with those that are not allowed: the layouts with a tile, in the order the template declares
    /// them, the variants of a family together. On facing pages every page layout has one, so that the tiles keep their
    /// places when the other page is selected.
    func pickerTiles(current: String?, at position: Position, page: PageSide?) -> [(id: String, layout: Layout, isAllowed: Bool)] {
        let shown = layouts.entries.map { (id: $0.key, layout: $0.value, isAllowed: isChoice($0.value, at: position, page: page)) }
            .filter { $0.isAllowed || format.hasFacingPages && $0.layout.span == .page }
        var tiles: [(id: String, layout: Layout, isAllowed: Bool)] = [], done = Set<ExactString>()
        for tile in shown {
            guard let name = tile.layout.family, let family = families[name] else { tiles.append(tile); continue }
            if !done.insert(ExactString(name)).inserted { continue }
            let variants = shown.filter { $0.layout.family.map { sameBytes($0, name) } ?? false }
            // One tile for a family with a picker: the variant the page has, else the first.
            if family.picker == nil { tiles += variants } else { tiles.append(variants.first { variant in current.map { sameBytes($0, variant.id) } ?? false } ?? tile) }
        }
        return tiles
    }
}
