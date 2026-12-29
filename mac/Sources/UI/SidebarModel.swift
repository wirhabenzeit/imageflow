import Observation

/// The sidebar of a book: its header, its settings, its sheets, and what can be done with the selected ones. The window makes the edits: it is told of them, and gives the sidebar the
/// new state (`update`).
@MainActor
public final class SidebarModel {
    public let header = SidebarHeaderModel()
    /// The book's own settings (the controller wires its commits).
    public let settings = BookSettings()
    public let list = SheetListModel()

    /// A sheet was chosen, also the one that was chosen before.
    public var onSelect: ((Int) -> Void)?
    /// Source and final destination, the cover counted.
    public var onMove: ((Int, Int) -> Void)?
    public var onSwap: ((Int) -> Void)?
    /// "undo" or "redo".
    public var onHistory: ((String) -> Void)?
    /// "add", "duplicate", "delete", "start" or "end" for one sheet.
    public var onAction: ((String, Int) -> Void)?
    /// "duplicate", "delete", "up", "down", "start" or "end" for the selected spreads, in the book's order.
    public var onGroupAction: ((String, [String]) -> Void)?
    /// A layout chosen for a sheet, by its ID, as the Inspector's picker does it.
    public var onChangeLayout: ((Int, String) -> Void)?
    /// Check This Spread, in the menu of a sheet with findings.
    public var onCheck: ((String) -> Void)?
    /// What a selection of several spreads can do, by their IDs. Without it one sheet is selected at a time.
    public var groupActions: ((Set<String>) -> SidebarSheetActions)? { didSet { list.selectsSeveral = groupActions != nil } }

    /// The book has no spreads, and New Spread adds its first.
    public var canStartBook = false { didSet { if canStartBook != oldValue { refreshActions() } } }
    /// The copies of several spreads become the selection once they are listed.
    public var selectsNewSheets = false
    /// Those copies, until the window shows one of them.
    private var added: Set<String> = []
    private var state: SidebarState?

    public init() {
        header.perform = { [weak self] action in
            switch action {
            case .add: self?.run("add")
            case .duplicate: self?.run("duplicate")
            case .delete: self?.run("delete")
            case .up: self?.moveSelection(by: -1)
            case .down: self?.moveSelection(by: 1)
            }
        }
        list.onChoose = { [weak self] index in
            self?.added = []
            self?.refreshActions()
            self?.onSelect?(index)
        }
        list.onMove = { [weak self] in self?.onMove?($0, $1) }
        list.onSwap = { [weak self] in self?.onSwap?($0) }
    }

    public var isCompact: Bool {
        get { list.isCompact }
        set {
            if header.isCompact != newValue { header.isCompact = newValue }
            list.setCompact(newValue)
        }
    }

    /// `items`: the previews of the sheets. `selection`: the sheet that the window shows.
    public func update(items: [SheetItem], state: SidebarState, selection: Int) {
        if selectsNewSheets, let old = self.state?.ids, state.ids != old {
            selectsNewSheets = false
            added = Set(state.ids).subtracting(old)
        }
        self.state = state
        let sheets = zip(state.ids, items).enumerated().map { index, sheet in
            let (id, item) = sheet, isCover = id == ".cover", label = state.label(at: index), name = isCover ? "Cover" : "Sheet \(index + 1)"
            func allows(_ list: [Bool]) -> Bool { !isCover && list.indices.contains(index) && list[index] }
            return SheetListModel.Sheet(id: id, item: item, pages: label.map(\.pages).flatMap { $0.isEmpty ? nil : $0 } ?? name, name: label?.name ?? "",
                                        isMovable: allows(state.movable), isSwappable: allows(state.swappable))
        }
        list.show(sheets, shows: selection, added: added)
        if !added.isEmpty, added.isSubset(of: list.selection) { added = [] }
        header.title = state.book?.title ?? ""
        header.counts = state.book.map { "\($0.pages) pages · \($0.spreads) spreads" } ?? (sheets.isEmpty ? "" : "\(sheets.count) sheets")
        refreshActions()
    }

    // MARK: - What can be done

    /// With this sheet, or with the selection it is part of.
    private func actions(for index: Int?) -> SidebarSheetActions {
        guard let index, list.sheets.indices.contains(index), let own = state?.actions(at: index) else { return .none }
        guard list.isGroup, list.selection.contains(list.sheets[index].id), let group = groupActions?(list.selection) else { return own }
        // A new spread goes behind the one sheet that is shown.
        return SidebarSheetActions(add: own.add, duplicate: group.duplicate, delete: group.delete, up: group.up, down: group.down, start: group.start, end: group.end)
    }
    private func refreshActions() {
        var next = actions(for: list.currentIndex).availability
        if canStartBook { next.add = true }
        if next != header.actions { header.actions = next }
    }

    /// "Delete Spread", or with several selected "Delete 12 Spreads", as the Electron app names them.
    public func spreadTitle(_ verb: String) -> String { list.isGroup ? "\(verb) \(list.selection.count) Spreads" : "\(verb) Spread" }

    /// "add", "duplicate", "delete", "start" or "end" for the selection, if it can.
    public func run(_ op: String) {
        if op == "add", canStartBook { onAction?(op, 0); return }
        guard let index = list.currentIndex else { return }
        run(op, on: list.isGroup && op != "add" ? list.selectedIDs : [list.sheets[index].id], isGroup: list.isGroup)
    }
    /// Runs a spread command on the exact spread IDs it was opened for, revalidating that they still exist and allow `op`.
    public func run(_ op: String, on ids: [String], isGroup: Bool? = nil) {
        let grouped = isGroup ?? (ids.count > 1)
        if grouped, op != "add" {
            guard !ids.isEmpty, ids.allSatisfy({ list.index(of: $0) != nil }) else { return }
            let can = groupActions?(Set(ids)) ?? .none
            guard Self.allows(op, in: can) else { return }
            onGroupAction?(op, ids)
            return
        }
        guard let id = ids.first, let index = list.index(of: id) else { return }
        let can = state?.actions(at: index) ?? .none
        guard Self.allows(op, in: can) else { return }
        onAction?(op, index)
    }
    private static func allows(_ op: String, in can: SidebarSheetActions) -> Bool {
        ["add": can.add, "duplicate": can.duplicate, "delete": can.delete, "up": can.up, "down": can.down, "start": can.start, "end": can.end][op] == true
    }
    /// One sheet up or down. Whether it could.
    @discardableResult
    public func moveSelection(by step: Int) -> Bool {
        guard let index = list.currentIndex else { return false }
        return move(list.isGroup ? list.selectedIDs : [list.sheets[index].id], by: step, isGroup: list.isGroup)
    }
    @discardableResult
    public func move(_ ids: [String], by step: Int, isGroup: Bool? = nil) -> Bool {
        let grouped = isGroup ?? (ids.count > 1)
        if grouped {
            guard !ids.isEmpty, ids.allSatisfy({ list.index(of: $0) != nil }) else { return false }
            let can = groupActions?(Set(ids)) ?? .none
            guard step < 0 ? can.up : can.down else { return false }
            onGroupAction?(step < 0 ? "up" : "down", ids)
            return true
        }
        guard let id = ids.first, let index = list.index(of: id), list.canMove(from: index, to: index + step) else { return false }
        onMove?(index, index + step)
        return true
    }
    public func swapPages() { if let index = list.currentIndex { swapPages(id: list.sheets[index].id) } }
    public func swapPages(id: String) { if let index = list.index(of: id), list.sheets[index].isSwappable { onSwap?(index) } }
    public func undo() { if state?.canUndo == true { onHistory?("undo") } }
    public func redo() { if state?.canRedo == true { onHistory?("redo") } }
    /// Delete, as the key: whether there was something to delete.
    public func deleteSelection() -> Bool {
        guard list.isGroup || actions(for: list.currentIndex).delete else { return false }
        run("delete")
        return true
    }

    // MARK: - The menu of a sheet

    public indirect enum MenuEntry {
        case item(String, isEnabled: Bool = true, isChecked: Bool = false, @MainActor () -> Void)
        case submenu(String, [MenuEntry])
        case separator
    }
    /// As the spread menu of the Electron app, in its order. The sheet is selected first, as by a left click, so the menu always acts on the one under the pointer. The cover has none.
    public func menu(for index: Int) -> [MenuEntry]? {
        guard list.sheets.indices.contains(index), !list.sheets[index].isCover else { return nil }
        list.pick(index)
        let can = actions(for: index), sheet = list.sheets[index], isGroup = list.isGroup
        let targetIDs = isGroup ? list.selectedIDs : [sheet.id]
        func item(_ title: String, _ op: String, _ isEnabled: Bool) -> MenuEntry {
            .item(title, isEnabled: isEnabled) { [weak self] in self?.run(op, on: op == "add" ? [sheet.id] : targetIDs, isGroup: op == "add" ? false : isGroup) }
        }
        var menu = [item("New Spread", "add", can.add), item(spreadTitle("Duplicate"), "duplicate", can.duplicate), .separator,
                    .item("Move Up", isEnabled: can.up) { [weak self] in self?.move(targetIDs, by: -1, isGroup: isGroup) },
                    .item("Move Down", isEnabled: can.down) { [weak self] in self?.move(targetIDs, by: 1, isGroup: isGroup) },
                    item("Move to Start", "start", can.start), item("Move to End", "end", can.end)]
        if sheet.isSwappable, !isGroup { menu.append(.item("Swap Pages") { [weak self] in self?.swapPages(id: sheet.id) }) }
        if let layouts = state?.layouts(at: index), layouts.choices.count > 1, !isGroup {
            menu += [.separator, .submenu("Change Layout", layouts.choices.map { choice in
                .item(choice.label, isChecked: choice.id == layouts.current) { [weak self] in
                    // The sheets may be others by now.
                    if let self, let index = self.list.index(of: sheet.id) { self.onChangeLayout?(index, choice.id) }
                }
            })]
        }
        if list.marks[sheet.id] != nil { menu += [.separator, .item("Check This Spread") { [weak self] in self?.onCheck?(sheet.id) }] }
        return menu + [.separator, item(spreadTitle("Delete"), "delete", can.delete)]
    }
}
