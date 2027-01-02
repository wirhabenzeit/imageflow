import ImageFlowBookCore
import Observation

/// The sidebar of a book: its header, its settings, its sheets, and what can be done with the selected ones. The window makes the edits: it is told of them, and gives the sidebar the
/// new state (`update`).
@MainActor
public final class SidebarModel {
    public let header = SidebarHeaderModel()
    /// The book's own settings (the controller wires its commits).
    public let settings: BookSettings
    public let list: SheetListModel
    private let workspace: BookWorkspace

    /// A sheet was chosen, by its ID, also the one that was chosen before. Whoever hears of it requests it of the workspace, which has the others that are selected with it.
    public var onSelect: ((String) -> Void)?
    /// What is to be done with these sheets, by their IDs and in the book's order. The book may have changed since the list was drawn, so the window asks the rules again.
    public var onCommand: ((SpreadCommand, [String]) -> Void)?
    /// Check This Spread, in the menu of a sheet with findings.
    public var onCheck: ((String) -> Void)?
    /// What a selection of several spreads can do, by their IDs. Without it one sheet is selected at a time.
    public var groupActions: ((Set<String>) -> SheetList.Actions)? { didSet { list.selectsSeveral = groupActions != nil } }

    /// The copies of several spreads become the selection once the window shows one of them.
    public var selectsNewSheets = false
    private var added: Set<String> = []
    private var state: SheetList?

    public init(workspace: BookWorkspace? = nil, preferences: PanelPreferences = PanelPreferences()) {
        settings = BookSettings(preferences)
        self.workspace = workspace ?? BookWorkspace()
        list = SheetListModel(workspace: self.workspace)
        header.perform = { [weak self] in self?.run($0.command) }
        list.onChoose = { [weak self] sheet, together in
            guard let self else { return }
            added = []
            // Before the one of them that is shown, so that they stay together.
            self.workspace.select(together)
            onSelect?(sheet)
            refreshActions()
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
        list.onAction = { [weak self] in self?.run($0, on: [$1]) }
    }

    public var isCompact: Bool { list.isCompact }
    /// The workspace has another mode for the sidebar.
    public func modeChanged() { list.modeChanged() }
    /// It is on its way there, or has arrived (nil).
    public func slides(_ slide: PanelSlide?) { list.slides(slide) }

    /// `items`: the previews of the sheets. What is selected the workspace has.
    public func update(items: [SheetItem], state: SheetList) {
        if selectsNewSheets, let old = self.state?.ids, state.ids != old {
            selectsNewSheets = false
            added = Set(state.ids).subtracting(old)
        }
        self.state = state
        let sheets = zip(state.rows, items).map { SheetListModel.Sheet(id: $0.id.text, item: $1, pages: $0.pages, name: $0.name, isMovable: $0.isMovable, isSwappable: $0.canSwapPages, actions: spoken($0)) }
        if added.count > 1, let shown = workspace.requestedSheetID, added.contains(shown) {
            workspace.select(added)
            added = []
        }
        list.show(sheets)
        header.title = state.title
        header.counts = state == SheetList() ? "" : "\(state.pageCount) pages · \(state.spreadCount) spreads"
        refreshActions()
    }

    // MARK: - What can be done

    private func spoken(_ row: SheetList.Row) -> [SheetListModel.Action] {
        let can = row.actions
        return [("Move Up", .moveUp, can.up), ("Move Down", .moveDown, can.down), ("Move to Start", .moveToStart, can.start), ("Move to End", .moveToEnd, can.end), ("Swap Pages", .swapPages, row.canSwapPages)]
            .compactMap { (title: String, command: SpreadCommand, isOffered: Bool) in isOffered ? .init(title: title, command: command) : nil }
    }
    /// With this sheet, or with the selection it is part of.
    private func actions(for index: Int?) -> SheetList.Actions {
        guard let index, list.sheets.indices.contains(index), let own = state?.rows[index].actions else { return .init() }
        guard list.isGroup, list.selection.contains(list.sheets[index].id), var group = groupActions?(list.selection) else { return own }
        // A new spread goes behind the one sheet that is shown.
        group.add = own.add
        return group
    }
    private func refreshActions() {
        var next = actions(for: list.currentIndex)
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

    public typealias MenuEntry = ImageFlowUI.MenuEntry
    public struct LayoutMenu {
        let choices: [LayoutChoice], current: String?, choose: @MainActor (String) -> Void
        public init(choices: [LayoutChoice], current: String?, choose: @escaping @MainActor (String) -> Void) { (self.choices, self.current, self.choose) = (choices, current, choose) }
    }
    /// As the spread menu of the Electron app, in its order. The sheet is selected first, as by a left click, so the menu always acts on the one under the pointer. The cover has none.
    /// `layouts`: those of one page of a sheet that has a layout for each. `isEditing`: something is open on the sheet, whose keys these would be: only its layout can be chosen then.
    public func menu(for index: Int, isEditing: Bool = false, layouts: LayoutMenu? = nil) -> [MenuEntry]? {
        guard list.sheets.indices.contains(index), !list.sheets[index].isCover else { return nil }
        list.pick(index)
        let can = actions(for: index), sheet = list.sheets[index], isGroup = list.isGroup
        let targets = isGroup ? list.selectedIDs : [sheet.id]
        func item(_ title: String, _ command: SpreadCommand, _ isEnabled: Bool) -> MenuEntry {
            .item(title, isEnabled: isEnabled && !isEditing) { [weak self] in self?.run(command, on: command == .newSpread ? [sheet.id] : targets) }
        }
        var menu = [item("New Spread", .newSpread, can.add), item(SpreadCommandRules.title("Duplicate", for: targets.count), .duplicate, can.duplicate), .separator,
                    item("Move Up", .moveUp, can.up), item("Move Down", .moveDown, can.down),
                    item("Move to Start", .moveToStart, can.start), item("Move to End", .moveToEnd, can.end)]
        if sheet.isSwappable, !isGroup { menu.append(item("Swap Pages", .swapPages, true)) }
        if let layouts, !isGroup {
            if layouts.choices.count > 1 { menu += [.separator, .submenu("Change Layout", layouts.choices.map { choice in .item(choice.label, isChecked: choice.id == layouts.current) { layouts.choose(choice.id) } })] }
        } else if let row = state?.rows[index], row.layoutChoices.count > 1, !isGroup {
            menu += [.separator, .submenu("Change Layout", row.layoutChoices.map { choice in
                .item(choice.label, isChecked: choice.id == row.layout) { [weak self] in self?.run(.chooseLayout(choice.id), on: [sheet.id]) }
            })]
        }
        if list.marks[sheet.id] != nil { menu += [.separator, .item("Check This Spread") { [weak self] in self?.onCheck?(sheet.id) }] }
        return menu + [.separator, item(SpreadCommandRules.title("Delete", for: targets.count), .delete, can.delete)]
    }
}
