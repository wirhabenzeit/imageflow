import Observation

/// The sidebar of a book: its header, its settings, its sheets, and what can be done with the selected ones. The window makes the edits: it is told of them, and gives the sidebar the
/// new state (`update`).
@MainActor
public final class SidebarModel {
    public let header = SidebarHeaderModel()
    /// The book's own settings (the controller wires its commits).
    public let settings = BookSettings()
    public let list = SheetListModel()

    /// A sheet was chosen, by its ID, also the one that was chosen before.
    public var onSelect: ((String) -> Void)?
    /// What is to be done with these sheets, by their IDs and in the book's order. The book may have changed since the list was drawn, so the window asks the rules again.
    public var onCommand: ((SpreadCommand, [String]) -> Void)?
    /// Check This Spread, in the menu of a sheet with findings.
    public var onCheck: ((String) -> Void)?
    /// What a selection of several spreads can do, by their IDs. Without it one sheet is selected at a time.
    public var groupActions: ((Set<String>) -> SidebarSheetActions)? { didSet { list.selectsSeveral = groupActions != nil } }

    /// The copies of several spreads become the selection once they are listed.
    public var selectsNewSheets = false
    /// Those copies, until the window shows one of them.
    private var added: Set<String> = []
    private var state: SidebarState?

    public init() {
        header.perform = { [weak self] in self?.run($0.command) }
        list.onChoose = { [weak self] index in
            guard let self else { return }
            added = []
            refreshActions()
            onSelect?(list.sheets[index].id)
        }
        list.onMove = { [weak self] from, to in
            guard let self else { return }
            var others = list.ids
            let id = others.remove(at: from)
            run(.move(after: to > 0 ? others[to - 1] : nil), on: [id])
        }
        list.onSwap = { [weak self] index in
            guard let self else { return }
            run(.swapPages, on: [list.sheets[index].id])
        }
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
        // The first spread of a book is behind none.
        if state?.isWithoutSpreads == true { next.add = true }
        if next != header.actions { header.actions = next }
    }

    /// For the selection. A new spread goes behind the one sheet that is shown.
    @discardableResult
    public func run(_ command: SpreadCommand) -> Bool {
        run(command, on: list.isGroup && command != .newSpread ? list.selectedIDs : list.current.map { [$0] } ?? [])
    }
    /// For the sheets it was offered for, wherever they are now. Whether they are all still there and allow it.
    @discardableResult
    public func run(_ command: SpreadCommand, on sheets: [String]) -> Bool {
        // Whether the book takes edits at all is the window's to say.
        guard SpreadCommandRules.allows(command, on: sheets, in: SpreadCommandContext(state, acceptsEdits: true, groupActions: groupActions)) else { return false }
        onCommand?(command, sheets)
        return true
    }
    /// Delete, as the key: whether there was something to delete.
    public func deleteSelection() -> Bool {
        guard list.isGroup || actions(for: list.currentIndex).delete else { return false }
        run(.delete)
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
        let targets = isGroup ? list.selectedIDs : [sheet.id]
        func item(_ title: String, _ command: SpreadCommand, _ isEnabled: Bool) -> MenuEntry {
            .item(title, isEnabled: isEnabled) { [weak self] in self?.run(command, on: command == .newSpread ? [sheet.id] : targets) }
        }
        var menu = [item("New Spread", .newSpread, can.add), item(SpreadCommandRules.title("Duplicate", for: targets.count), .duplicate, can.duplicate), .separator,
                    item("Move Up", .moveUp, can.up), item("Move Down", .moveDown, can.down),
                    item("Move to Start", .moveToStart, can.start), item("Move to End", .moveToEnd, can.end)]
        if sheet.isSwappable, !isGroup { menu.append(item("Swap Pages", .swapPages, true)) }
        if let layouts = state?.layouts(at: index), layouts.choices.count > 1, !isGroup {
            menu += [.separator, .submenu("Change Layout", layouts.choices.map { choice in
                .item(choice.label, isChecked: choice.id == layouts.current) { [weak self] in self?.run(.chooseLayout(choice.id), on: [sheet.id]) }
            })]
        }
        if list.marks[sheet.id] != nil { menu += [.separator, .item("Check This Spread") { [weak self] in self?.onCheck?(sheet.id) }] }
        return menu + [.separator, item(SpreadCommandRules.title("Delete", for: targets.count), .delete, can.delete)]
    }
}
