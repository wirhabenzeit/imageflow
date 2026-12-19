import Foundation

/// One sheet's sidebar label, the Electron tile's two spans: its printed pages ("2–3", "Cover") and what names it:
/// the title its layout gave it in the last render ("The coast", a calendar month), else the layout's label
/// ("Full-bleed photo / Contents").
struct SidebarSheetLabel: Decodable, Equatable {
    let pages: String
    let name: String
}

/// Whether each quick action may run on a sheet: an add anchored after it, duplicate, delete, move up or down,
/// to the start or to the end of the book.
struct SidebarSheetActions: Decodable, Equatable {
    let add: Bool
    let duplicate: Bool
    let delete: Bool
    let up: Bool
    let down: Bool
    var start: Bool = false
    var end: Bool = false

    static let none = SidebarSheetActions(add: false, duplicate: false, delete: false, up: false, down: false)
}

/// The layouts a sheet's context menu lists under Change Layout (the Electron spread menu's submenu) and the one the
/// sheet shows now. Empty for the cover, and for a sheet with nothing to change to.
struct SidebarSheetLayouts: Decodable, Equatable {
    struct Choice: Decodable, Equatable {
        let id: String
        let label: String
    }
    var current: String? = nil
    var choices: [Choice] = []

    static let none = SidebarSheetLayouts()
}

/// The book facts the sidebar's header shows: its title, "32 pages · 17 spreads", and the cover entry's label.
struct SidebarBookInfo: Decodable, Equatable {
    let title: String
    let pages: Int
    let spreads: Int
    /// "laid-out" the format has an exterior cover, which the book always has, in a layout (the first one while it
    /// chose none); "none" the format has no exterior cover, so the sidebar lists no cover entry.
    let cover: String
    /// The cover layout's label; nil without a cover.
    let coverLabel: String?

    var coverIsSheet: Bool { cover == "laid-out" }
}

/// The sidebar's view of the book: spread IDs in order (the cover is ".cover"), what each may do, its labels,
/// its quick actions and the book facts the header shows, and history.
struct SidebarState: Decodable {
    let ids: [String]
    let movable: [Bool]
    let swappable: [Bool]
    let canUndo: Bool
    let canRedo: Bool
    /// One label per sheet, in `ids` order. An older service sends none; the list falls back to its own.
    var labels: [SidebarSheetLabel]? = nil
    /// Whether each quick action may run on the sheet, in `ids` order.
    var actions: [SidebarSheetActions]? = nil
    /// The layouts each sheet's Change Layout menu offers, in `ids` order.
    var layouts: [SidebarSheetLayouts]? = nil
    /// The book's title, its page and spread counts, and its cover entry.
    var book: SidebarBookInfo? = nil

    /// The label of one sheet, as far as this state knows it.
    func label(at index: Int) -> SidebarSheetLabel? {
        guard let labels, labels.indices.contains(index) else { return nil }
        return labels[index]
    }

    /// The layouts the sheet's Change Layout menu offers; unknown states offer none.
    func layouts(at index: Int) -> SidebarSheetLayouts {
        guard let layouts, layouts.indices.contains(index) else { return .none }
        return layouts[index]
    }

    /// Whether each quick action may run on the sheet; unknown states allow nothing.
    func actions(at index: Int) -> SidebarSheetActions {
        guard let actions, actions.indices.contains(index) else { return .none }
        return actions[index]
    }
}
