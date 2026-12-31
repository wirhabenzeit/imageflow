/// What the list of sheets shows of a book: a row for each sheet, and what stands above them.
///
/// It follows from the book and its template's declarations alone, and is what the window, the sidebar and the commands for spreads have of a book's sheets. What the layouts themselves call their sheets (`title` in a
/// template) only the page can work out: whoever has these names puts them into `name`.
public struct SheetList: Equatable, Sendable {
    /// A layout of the Change Layout menu.
    public struct LayoutChoice: Equatable, Sendable {
        public let id: String, label: String
        public init(id: String, label: String) { (self.id, self.label) = (id, label) }
    }
    /// What the commands for a single sheet can do with it.
    public struct Actions: Equatable, Sendable {
        public init(add: Bool = false, duplicate: Bool = false, delete: Bool = false, up: Bool = false, down: Bool = false, start: Bool = false, end: Bool = false) {
            (self.add, self.duplicate, self.delete, self.up, self.down, self.start, self.end) = (add, duplicate, delete, up, down, start, end)
        }
        /// Whether a new spread can go behind it.
        public var add: Bool
        public let duplicate: Bool, delete: Bool
        public let up: Bool, down: Bool, start: Bool, end: Bool
    }
    public struct Row: Equatable, Sendable {
        /// The spread's, or `coverID`.
        public let id: ExactString
        /// Its page numbers, "3–4" or "3", or "Cover".
        public let pages: String
        /// The halves of the sheet that are pages of a book with facing pages; none for the cover and a single page.
        public let halves: [PageSide]
        /// Whether each of its pages has a layout of its own.
        public let isSplit: Bool
        /// The label of its layout, or those of both pages; the caller replaces it where the template gives the sheet a name.
        public var name: String
        /// Whether some other place in the book can take it.
        public let isMovable: Bool
        public let canSwapPages: Bool
        public let actions: Actions
        /// The layout the menu marks, on a sheet shown as pages that of the left one; nil for the cover and a blank page.
        public let layout: String?
        /// None for the cover.
        public let layoutChoices: [LayoutChoice]

        public init(id: ExactString, pages: String, halves: [PageSide] = [], isSplit: Bool = false, name: String, isMovable: Bool, canSwapPages: Bool, actions: Actions = .init(), layout: String? = nil,
                    layoutChoices: [LayoutChoice] = []) {
            (self.id, self.pages, self.halves, self.isSplit, self.name) = (id, pages, halves, isSplit, name)
            (self.isMovable, self.canSwapPages, self.actions, self.layout, self.layoutChoices) = (isMovable, canSwapPages, actions, layout, layoutChoices)
        }
    }

    /// In the order of the book. The exterior cover comes first where the format has one.
    public private(set) var rows: [Row]
    /// Of the sheets, by which the app knows them. Kept, not worked out: the window asks for one of them for every sheet it draws.
    public let ids: [String]
    public let title: String
    public let pageCount: Int, spreadCount: Int
    /// The label of the cover's layout. A cover saved in one of the format's layouts has it even if the format has no cover to list.
    public let coverLabel: String?
    public var listsCover: Bool { rows.first?.id == coverID }
    /// What a selection of several spreads can do.
    public let selections: SpreadSelections

    /// Without any, the list of a book that could not be read.
    public init(rows: [Row] = [], title: String = "", pageCount: Int = 0, spreadCount: Int = 0, coverLabel: String? = nil, selections: SpreadSelections = .init()) {
        (self.rows, self.title, self.pageCount, self.spreadCount, self.coverLabel, self.selections) = (rows, title, pageCount, spreadCount, coverLabel, selections)
        ids = rows.map(\.id.text)
    }

    /// The names that the template gives the sheets, in their order.
    public mutating func name(_ names: [String]) {
        for (at, name) in names.enumerated() where rows.indices.contains(at) { rows[at].name = name }
    }
    /// The book has no sheet but, perhaps, its cover.
    public var isWithoutSpreads: Bool { rows.allSatisfy { $0.id == coverID } }
}

/// What the commands for several spreads can do, `spreadCommandState` of src/spread-commands.ts. The cover is no spread.
public struct SpreadSelections: Equatable, Sendable {
    let ids: [ExactString]
    let footprints: [Sheet.Footprint]
    let rule: PositionRule
    init(ids: [ExactString], footprints: [Sheet.Footprint], rule: PositionRule) { (self.ids, self.footprints, self.rule) = (ids, footprints, rule) }
    /// Nothing: of a book without spreads.
    public init() { self.init(ids: [], footprints: [], rule: PositionRule(hasFacingPages: false, hasSingleEnds: false)) }

    public func actions(for selected: Set<String>) -> SheetList.Actions {
        let chosen = Set(ids.indices.filter { selected.contains(ids[$0].text) })
        guard !chosen.isEmpty, chosen.count == selected.count else { return .init() }
        func canMove(_ direction: MoveSpreads.Direction) -> Bool { MoveSpreads.order(footprints, selected: chosen, direction, rule) != nil }
        // The book has one opening and one closing page.
        let isFixed = rule.hasSingleEnds && chosen.contains { if case .end = rule.position($0, of: ids.count) { return true }; return false }
        return .init(add: false, duplicate: !isFixed, delete: true, up: canMove(.up), down: canMove(.down), start: canMove(.start), end: canMove(.end))
    }
}

extension LiveBook {
    /// `sidebarMetadata`
    public var sheetList: SheetList {
        let template = context.template, format = template.format
        let sequence = format.pageSequence(spreads.map(\.footprint)), moves = format.moves(of: spreads.map(\.footprint))
        let coverLabel = context.completed(cover)?.state(nil)?["definition"]?.text.flatMap { template.coverLayouts(fitting: template.formatID)[$0.text]?.label }
        let menu = LayoutMenu(template)

        var rows: [SheetList.Row] = []
        rows.reserveCapacity(spreads.count + 1)
        if listsCover(interiorPages: sequence.count) {
            rows.append(.init(id: coverID, pages: "Cover", halves: [], isSplit: false, name: coverLabel ?? "", isMovable: false, canSwapPages: false, actions: .init(), layout: nil, layoutChoices: []))
        }
        for (at, sheet) in spreads.enumerated() {
            let entry = sequence.entries[at], move = moves[at]
            let place = format.position(insertionIndex(behind: at), of: spreads.count + 1)
            // The book has one opening and one closing page.
            let isFixed = format.hasSingleEnds && entry.shown.side != nil
            let actions = SheetList.Actions(add: menu.layouts.contains { Self.fits($0.layout, place) }, duplicate: !isFixed, delete: true,
                                            up: move.up, down: move.down, start: move.start, end: move.end)
            let layout = sheet.state(sheet.isSplit ? .left : nil)?["definition"]?.text?.text
            rows.append(.init(id: sheet.id, pages: entry.label, halves: entry.shown == .spread ? [.left, .right] : entry.shown.side.map { [$0] } ?? [], isSplit: sheet.isSplit, name: template.name(of: sheet) ?? "Spread \(at + 1)", isMovable: move.isMovable,
                              canSwapPages: entry.shown == .spread && template.canSwapPages(of: sheet), actions: actions,
                              layout: layout, layoutChoices: menu.choices(at: format.position(at, of: spreads.count), current: layout)))
        }
        return SheetList(rows: rows, title: title.text, pageCount: sequence.count, spreadCount: spreads.count, coverLabel: coverLabel,
                         selections: SpreadSelections(ids: spreads.map(\.id), footprints: spreads.map(\.footprint), rule: format.positionRule))
    }

    /// `sheetIds`: the sheets in the order of the list, by which an index names one.
    public var sheetIDs: [ExactString] {
        (listsCover(interiorPages: context.template.format.pageSequence(spreads.map(\.footprint)).count) ? [coverID] : []) + spreads.map(\.id)
    }

    /// `coverAvailable`: whether the book's format has an exterior cover, and one for this many pages.
    private func listsCover(interiorPages: Int) -> Bool { context.defaultCover != nil && context.template.resolvedCover(interiorPages: interiorPages) != nil }
}

extension Template {
    /// `sheetLayoutLabel`, or the layout's ID if the template no longer has it.
    func name(of sheet: Sheet) -> String? {
        func definition(_ page: PageSide?) -> String? { sheet.state(page)?["definition"]?.text?.text }
        if sheet.isSplit {
            return PageSide.allCases.map { side in definition(side).flatMap { layouts[$0]?.label } ?? Layout.blankPage.label }.joined(separator: " / ")
        }
        return definition(nil).map { layouts[$0]?.label ?? $0 }
    }
    /// `canSwapPages`: whether each of the two pages can stand on the other side.
    fileprivate func canSwapPages(of sheet: Sheet) -> Bool {
        sheet.isSplit && PageSide.allCases.allSatisfy { side in
            guard let definition = sheet.state(side)?["definition"]?.text else { return true }
            return layouts[definition.text].map { $0.span == .page && $0.sides?.contains(side.opposite) ?? true } ?? false
        }
    }
}

/// The Change Layout menu of every sheet (`editorLayoutPreviews`): the layouts a place in the book takes, with one entry for a
/// family that has a picker.
private struct LayoutMenu {
    typealias Entry = (id: String, layout: Layout)
    /// Layouts that stand together: the variants of a family, or a single one.
    private struct Group { let isPicked: Bool; var choices: [SheetList.LayoutChoice] }

    let layouts: [Entry]
    /// By what a place holds: the opening page, the closing one, and all between them.
    private let groups: [(place: Position, groups: [Group])]

    init(_ template: Template) {
        let layouts: [Entry] = template.layouts.entries.map { ($0.key, $0.value) }
        self.layouts = layouts
        groups = [Position.spread, .page, .end(.left), .end(.right)].map { place in
            (place, Self.groups(layouts.filter { Self.takes(place, $0.layout, template) }, template.families))
        }
    }
    /// `editorLayoutChoices`, for the left page of a full spread.
    private static func takes(_ place: Position, _ layout: Layout, _ template: Template) -> Bool {
        switch place {
        case .spread: return template.isChoice(layout, forPage: .left)
        case .page: return layout.span == .page
        case .end(let side): return layout.span == .page && template.isChoice(layout, forPage: side)
        }
    }
    private static func groups(_ allowed: [Entry], _ families: OrderedMap<LayoutFamily>) -> [Group] {
        var groups: [Group] = [], places: [ExactString: Int] = [:]
        for (id, layout) in allowed {
            let choice = SheetList.LayoutChoice(id: id, label: layout.label)
            guard let name = layout.family, let family = families[name] else { groups.append(Group(isPicked: false, choices: [choice])); continue }
            if let place = places[ExactString(name)] { groups[place].choices.append(choice); continue }
            places[ExactString(name)] = groups.count
            groups.append(Group(isPicked: family.picker != nil, choices: [choice]))
        }
        return groups
    }

    /// A family with a picker is shown by the current layout if that is one of its variants, else by its first.
    func choices(at place: Position, current: String?) -> [SheetList.LayoutChoice] {
        (groups.first { $0.place == place }?.groups ?? []).flatMap { group in
            if !group.isPicked { return group.choices }
            return [group.choices.first { choice in current.map { sameBytes($0, choice.id) } ?? false } ?? group.choices[0]]
        }
    }
}
