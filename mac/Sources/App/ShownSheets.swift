import ImageFlowBook
import ImageFlowBookCore
import ImageFlowMacViews

/// The sheets of a book, as the app knows them at once with every edit.
struct ShownSheets {
    /// `FollowerBook.number`.
    let number: Int
    let revision: BookRevision
    let state: SidebarState
    let info: BookInfo
    /// The pages of the sheets, for the arrow keys.
    let pages: PageSteps
    /// The sheets whose pages have a layout each.
    let split: Set<String>
    /// What several spreads can be done with together.
    let selections: SpreadSelections
}

/// Where the pictures of a book's sheets are. It comes later than the sheets, so each is found by the id of its spread: the sheets on show may be others by then.
struct ShownDrawing {
    /// `FollowerBook.number` of the book that is drawn.
    let number: Int
    /// The drawing's own name: one book can be drawn again, with other pictures.
    let id: String
    let previews: [String: String]
    /// It follows changes of the book, whose sheets the window knows.
    var followsEdit: Bool
    /// The sheets that look different besides those of the changes; nil: all.
    var redraw: Set<String>?
}

extension SidebarState {
    /// What Undo offers is said by the document. `names`: of the rows.
    init(_ list: SheetList, names: [String]) {
        self.init(ids: list.rows.map(\.id.text), movable: list.rows.map(\.isMovable), swappable: list.rows.map(\.canSwapPages), canUndo: false, canRedo: false,
                  labels: zip(list.rows, names).map { SidebarSheetLabel(pages: $0.pages, name: $1) },
                  actions: list.rows.map(\.actions).map {
                      SidebarSheetActions(add: $0.add, duplicate: $0.duplicate, delete: $0.delete, up: $0.up, down: $0.down, start: $0.start, end: $0.end)
                  },
                  layouts: list.rows.map { row in SidebarSheetLayouts(current: row.layout, choices: row.layoutChoices.map { .init(id: $0.id, label: $0.label) }) },
                  book: SidebarBookInfo(title: list.title, pages: list.pageCount, spreads: list.spreadCount, cover: list.listsCover ? "laid-out" : "none", coverLabel: list.coverLabel))
    }
}

/// The facts of the book that the window shows.
struct BookInfo: Equatable {
    let title: String
    let hasCover: Bool
    var formatLabel: String? = nil
    var sheetWidthMM: Double? = nil
    var sheetHeightMM: Double? = nil
}

extension BookInfo {
    init(_ facts: BookFacts) {
        self.init(title: facts.title, hasCover: facts.hasCover, formatLabel: facts.format?.label, sheetWidthMM: facts.format?.sheetWidth, sheetHeightMM: facts.format?.sheetHeight)
    }
}
