import Foundation

// The sidebar's view of the book: spread IDs in order (the cover is ".cover"), what each may do, its labels, its quick
// actions, the book facts the header shows, and history.

public struct SidebarState: Equatable, Sendable {
    public let ids: [String]
    public let movable: [Bool]
    public let swappable: [Bool]
    public let canUndo: Bool
    public let canRedo: Bool
    public var labels: [SidebarSheetLabel]? = nil
    public var actions: [SidebarSheetActions]? = nil
    public var layouts: [SidebarSheetLayouts]? = nil
    public var book: SidebarBookInfo? = nil

    public init(ids: [String], movable: [Bool], swappable: [Bool], canUndo: Bool, canRedo: Bool, labels: [SidebarSheetLabel]? = nil,
                actions: [SidebarSheetActions]? = nil, layouts: [SidebarSheetLayouts]? = nil, book: SidebarBookInfo? = nil) {
        self.ids = ids
        self.movable = movable
        self.swappable = swappable
        self.canUndo = canUndo
        self.canRedo = canRedo
        self.labels = labels
        self.actions = actions
        self.layouts = layouts
        self.book = book
    }
}

public struct SidebarSheetLabel: Equatable, Sendable {
    public let pages: String
    public let name: String

    public init(pages: String, name: String) {
        self.pages = pages
        self.name = name
    }
}

public struct SidebarSheetActions: Equatable, Sendable {
    public let add: Bool
    public let duplicate: Bool
    public let delete: Bool
    public let up: Bool
    public let down: Bool
    public let start: Bool
    public let end: Bool

    public init(add: Bool, duplicate: Bool, delete: Bool, up: Bool, down: Bool, start: Bool, end: Bool) {
        self.add = add
        self.duplicate = duplicate
        self.delete = delete
        self.up = up
        self.down = down
        self.start = start
        self.end = end
    }
}

public struct SidebarSheetLayouts: Equatable, Sendable {
    public struct Choice: Equatable, Sendable {
        public let id: String
        public let label: String

        public init(id: String, label: String) {
            self.id = id
            self.label = label
        }
    }
    public let current: String?
    public let choices: [Choice]

    public init(current: String?, choices: [Choice]) {
        self.current = current
        self.choices = choices
    }
}

public struct SidebarBookInfo: Equatable, Sendable {
    public let title: String
    public let pages: Int
    public let spreads: Int
    public let cover: String
    public let coverLabel: String?

    public init(title: String, pages: Int, spreads: Int, cover: String, coverLabel: String?) {
        self.title = title
        self.pages = pages
        self.spreads = spreads
        self.cover = cover
        self.coverLabel = coverLabel
    }
}

extension SidebarSheetActions {
    public static let none = SidebarSheetActions(add: false, duplicate: false, delete: false, up: false, down: false,
                                          start: false, end: false)
    var availability: SidebarActionAvailability {
        SidebarActionAvailability(add: add, duplicate: duplicate, delete: delete, up: up, down: down, start: start, end: end)
    }
}

extension SidebarSheetLayouts {
    public static let none = SidebarSheetLayouts(current: nil, choices: [])
}

extension SidebarBookInfo {
    var coverIsSheet: Bool { cover == "laid-out" }
}

extension SidebarState {
    /// The book has no sheet but, perhaps, its cover.
    public var isWithoutSpreads: Bool { ids.allSatisfy { $0 == ".cover" } }

    /// The label of one sheet, as far as this state knows it.
    public func label(at index: Int) -> SidebarSheetLabel? {
        guard let labels, labels.indices.contains(index) else { return nil }
        return labels[index]
    }

    /// The layouts the sheet's Change Layout menu offers; unknown states offer none.
    public func layouts(at index: Int) -> SidebarSheetLayouts {
        guard let layouts, layouts.indices.contains(index) else { return .none }
        return layouts[index]
    }

    /// Whether each quick action may run on the sheet; unknown states allow nothing.
    public func actions(at index: Int) -> SidebarSheetActions {
        guard let actions, actions.indices.contains(index) else { return .none }
        return actions[index]
    }
}
