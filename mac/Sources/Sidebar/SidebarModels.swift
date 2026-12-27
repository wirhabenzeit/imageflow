import Foundation
import ImageFlowUI

// The sidebar's view of the book: spread IDs in order (the cover is ".cover"), what each may do, its labels, its quick
// actions, the book facts the header shows, and history.

struct SidebarState: Equatable {
    let ids: [String]
    let movable: [Bool]
    let swappable: [Bool]
    let canUndo: Bool
    let canRedo: Bool
    var labels: [SidebarSheetLabel]? = nil
    var actions: [SidebarSheetActions]? = nil
    var layouts: [SidebarSheetLayouts]? = nil
    var book: SidebarBookInfo? = nil
}

struct SidebarSheetLabel: Equatable {
    let pages: String
    let name: String
}

struct SidebarSheetActions: Equatable {
    let add: Bool
    let duplicate: Bool
    let delete: Bool
    let up: Bool
    let down: Bool
    let start: Bool
    let end: Bool
}

struct SidebarSheetLayouts: Equatable {
    struct Choice: Equatable {
        let id: String
        let label: String
    }
    let current: String?
    let choices: [Choice]
}

struct SidebarBookInfo: Equatable {
    let title: String
    let pages: Int
    let spreads: Int
    let cover: String
    let coverLabel: String?
}

extension SidebarSheetActions {
    static let none = SidebarSheetActions(add: false, duplicate: false, delete: false, up: false, down: false,
                                          start: false, end: false)
    var availability: SidebarActionAvailability {
        SidebarActionAvailability(add: add, duplicate: duplicate, delete: delete, up: up, down: down, start: start, end: end)
    }
}

extension SidebarSheetLayouts {
    static let none = SidebarSheetLayouts(current: nil, choices: [])
}

extension SidebarBookInfo {
    var coverIsSheet: Bool { cover == "laid-out" }
}

extension SidebarState {
    /// The book has no sheet but, perhaps, its cover.
    var isWithoutSpreads: Bool { ids.allSatisfy { $0 == ".cover" } }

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
