import Foundation
import ImageFlowBookCore
import Observation

/// What the Inspector is about.
public enum InspectorSubject: Equatable, Sendable {
    /// The sheet that is selected; nil in a book without any.
    case sheet(String?)
    /// A photo whose crop editor is open on the canvas.
    case photo(spread: String, page: PageSide?, box: String)
    /// The one asset that is selected in the strip.
    case asset(AssetItem.ID)
}

/// What a change of the book makes out of date in one window.
public struct WorkspaceRefreshScope: Equatable, Sendable {
    /// The list of sheets, with what can be done with each.
    public var sheets: Bool
    public var layouts: Bool
    public var inspector: Bool
    /// The settings of the whole book, which are about no sheet.
    public var bookSettings: Bool
    public var assets: Bool

    public init(sheets: Bool, layouts: Bool, inspector: Bool, bookSettings: Bool, assets: Bool) {
        (self.sheets, self.layouts, self.inspector, self.bookSettings, self.assets) = (sheets, layouts, inspector, bookSettings, assets)
    }
    /// All but the assets, which are not read for a window's selection.
    public var panels: Set<WorkspacePanel> {
        Set([(sheets, [.sheets]), (layouts, [.layouts]), (inspector, [.inspector, .kept]), (bookSettings, [.bookSettings])].flatMap { $0.0 ? $0.1 : [] })
    }
}

/// A panel that is read from the book.
public enum WorkspacePanel: Hashable, Sendable, CaseIterable {
    /// About the whole book, whatever is selected and also without any sheet.
    case sheets, bookSettings
    /// About the requested sheet, or the page of it that is selected.
    case layouts, inspector
    /// What layout changes have set aside on the requested sheet.
    case kept

    var isAboutSelection: Bool { Self.ofSelection.contains(self) }
    static let ofSelection: Set<Self> = [.layouts, .inspector, .kept]
}

/// One reading of a panel. Its answer is shown only if the workspace still takes it.
public struct WorkspaceReading: Equatable, Sendable {
    public let panel: WorkspacePanel, sheet: String?, page: PageSide?
    /// Which selection it was asked for (`BookWorkspace.selectionGeneration`).
    let selectionGeneration: Int
    let turn: Int
}

/// What one window (or scene) of a book shows of it: its sheets and what there is of their previews, which of them are requested and selected, what the Inspector is about, and how the panels
/// show. Whatever in the window asks for one of these asks here.
/// The book, its edits and its Undo are the session's, which several workspaces can share; none of them knows of another.
///
/// Sheets are kept by their IDs. An index is worked out from `sheetIDs` when it is asked for, so it cannot be one from before the sheets were ordered anew.
@MainActor @Observable
public final class BookWorkspace {
    public init() {}

    // MARK: - Sheets

    /// The book as its sheets were listed last. nil until they are, also in a book that is open and whose template says nothing of them yet.
    public private(set) var shownSheets: ShownSheets?
    /// The book is open, whether or not its sheets could be listed.
    private var isOpen = false
    /// The list of sheets: nil until the book is open, and without any while they are not known.
    public var sheets: SheetList? { shownSheets?.state ?? (isOpen ? SheetList() : nil) }
    /// The sheets of the book in their order, the cover (".cover") among them.
    public var sheetIDs: [String] { shownSheets?.state.ids ?? [] }
    /// The one that the user asked for last. The canvas, the sidebar and the Inspector are about it.
    public private(set) var requestedSheetID: String?
    /// The page of it that the user chose or that the editor page says is selected; nil for the whole sheet.
    public private(set) var requestedSide: PageSide?
    /// The page of it that the panels are about, on a sheet whose pages have a layout each; nil on any other.
    public var requestedPage: PageSide? {
        guard let shownSheets, let requestedSheetID, shownSheets.split.contains(requestedSheetID), let requestedIndex else { return nil }
        return shownSheets.pages.side(of: requestedIndex, selected: requestedSide) ?? .left
    }
    /// All that are selected, the requested one among them.
    public private(set) var selectedSheetIDs: Set<String> = []

    public func index(of sheet: String?) -> Int? { sheet.flatMap { sheetIDs.firstIndex(of: $0) } }
    public var requestedIndex: Int? { index(of: requestedSheetID) }
    /// The sheet at this place of the list.
    public func sheet(at index: Int) -> String? { sheetIDs.indices.contains(index) ? sheetIDs[index] : nil }
    /// In the order of the book.
    public var selectedIndices: [Int] { sheetIDs.indices.filter { selectedSheetIDs.contains(sheetIDs[$0]) } }

    /// The book has these sheets now. What is requested and selected stays so wherever it is now. For a requested sheet that is gone comes the one in its place,
    /// or the last. `sheets`: nil for a book that is open while nothing is known of them.
    public func show(_ sheets: ShownSheets?) {
        let before = self.sheets, next = sheets?.state.ids ?? []
        guard next != sheetIDs else {
            // A sheet can have a layout for each page now, or one for both: another place for the panels.
            selecting { (shownSheets, isOpen) = (sheets, true) }
            if self.sheets != before { forgetPreviews(but: Set(next)) }
            return
        }
        selecting {
            let place = requestedIndex, known = Set(next)
            (shownSheets, isOpen) = (sheets, true)
            forgetPreviews(but: known)
            if let place, let requestedSheetID, !known.contains(requestedSheetID) { goTo(next.isEmpty ? nil : next[min(place, next.count - 1)]) }
            if let selectedPhoto, !known.contains(selectedPhoto.spread) { self.selectedPhoto = nil }
            set(\.selectedSheetIDs, selectedSheetIDs.intersection(known))
            includeRequested()
        }
    }

    /// Another sheet is asked for. Of several that are selected it is shown among them; any other is selected alone. A sheet that the book has not is none.
    public func request(_ sheet: String?) {
        selecting {
            goTo(index(of: sheet) == nil ? nil : sheet)
            includeRequested()
        }
    }
    /// Another page of the requested sheet is selected, or none (nil). Said after the sheet: a newly requested one begins without.
    public func request(side: PageSide?) { selecting { set(\.requestedSide, requestedSheetID == nil ? nil : side) } }
    private func goTo(_ sheet: String?) {
        guard sheet != requestedSheetID else { return }
        (requestedSheetID, requestedSide) = (sheet, nil)
    }
    private func includeRequested() {
        guard let requestedSheetID else { return set(\.selectedSheetIDs, []) }
        if !selectedSheetIDs.contains(requestedSheetID) { selectedSheetIDs = [requestedSheetID] }
    }
    /// These are selected together. The requested one is said by `request`, before or after.
    public func select(_ sheets: Set<String>) { set(\.selectedSheetIDs, sheets.intersection(sheetIDs)) }

    /// Which sheets a command of the menu bar or a key is for: all that are selected, in the order of the book. A new spread goes behind the requested one.
    public func sheets(for command: SpreadCommand) -> [String] {
        command == .newSpread || selectedSheetIDs.count < 2 ? requestedSheetID.map { [$0] } ?? [] : sheetIDs.filter(selectedSheetIDs.contains)
    }

    // MARK: - Previews

    /// By the sheet. One that is drawn before it is listed has its own already.
    private var previews: [String: SheetPreviewState] = [:]
    /// The book revision that the previews are of.
    public private(set) var currentRevision: String?

    public func preview(of sheet: String) -> SheetPreviewState { previews[sheet] ?? .init() }
    /// Where the newest drawing has each sheet, in their order.
    public var previewURLs: [String] { sheetIDs.map { preview(of: $0).url } }
    public func previewURL(at index: Int) -> String? { sheet(at: index).map { preview(of: $0).url } }
    /// The sheets whose preview is out of date.
    public var dirtyIDs: Set<String> { Set(previews.filter(\.value.isDirty).keys) }
    public func isDirty(at index: Int) -> Bool { sheet(at: index).map { preview(of: $0).isDirty } ?? false }
    /// The previews of these sheets are out of date, also of those that are not listed yet. nil: of all.
    public func markDirty(_ sheets: Set<String>?) { for sheet in sheets ?? Set(sheetIDs) { previews[sheet, default: .init()].isDirty = true } }
    public func setDirty(_ isDirty: Bool, at index: Int) {
        if let sheet = sheet(at: index), preview(of: sheet).isDirty != isDirty { previews[sheet, default: .init()].isDirty = isDirty }
    }
    public func setLacksPictures(_ lacks: Bool, at index: Int) {
        if let sheet = sheet(at: index), preview(of: sheet).lacksPictures != lacks { previews[sheet, default: .init()].lacksPictures = lacks }
    }
    /// A drawing of the book has these sheets there.
    public func show(previews urls: [String: String], of revision: String?) {
        for sheet in sheetIDs { previews[sheet, default: .init()].url = urls[sheet] ?? "" }
        currentRevision = revision
    }
    private func forgetPreviews(but known: Set<String>) { previews = previews.filter { known.contains($0.key) } }

    // MARK: - The Inspector

    /// The box of a photo on a sheet, with what its crop editor edits beside it.
    public struct Photo: Equatable, Sendable {
        public let spread: String, page: PageSide?, box: String, attached: [String]
        public init(spread: String, page: PageSide?, box: String, attached: [String] = []) { (self.spread, self.page, self.box, self.attached) = (spread, page, box, attached) }
    }
    public private(set) var selectedPhoto: Photo?
    public private(set) var selectedAsset: AssetItem.ID?

    /// An open photo comes before an asset, which shows again once the photo is closed; without either it is the requested sheet.
    public var inspectorSubject: InspectorSubject {
        if let selectedPhoto { return .photo(spread: selectedPhoto.spread, page: selectedPhoto.page, box: selectedPhoto.box) }
        return selectedAsset.map(InspectorSubject.asset) ?? .sheet(requestedSheetID)
    }
    /// nil: the crop editor is closed.
    public func select(photo: Photo?) { selecting { set(\.selectedPhoto, photo) } }
    /// nil: the user is at a sheet again.
    public func select(asset: AssetItem.ID?) { selecting { set(\.selectedAsset, asset) } }

    /// Counts what the panels were about: another sheet, page, photo or asset is another selection, and so is the same one when the user comes back to it.
    @ObservationIgnored public private(set) var selectionGeneration = 0
    private struct Selection: Equatable {
        let sheet: String?, page: PageSide?, subject: InspectorSubject
        var photo: InspectorSubject? { if case .photo = subject { subject } else { nil } }
    }
    private var selection: Selection { Selection(sheet: requestedSheetID, page: requestedPage, subject: inspectorSubject) }
    private func selecting(_ change: () -> Void) {
        let before = selection
        change()
        let now = selection
        guard now != before else { return }
        selectionGeneration += 1
        if now.sheet != before.sheet || now.page != before.page { return outdate(WorkspacePanel.ofSelection) }
        // The Inspector has the settings of a photo beside those of its sheet, which stay once the photo is closed. Of what else is on its way the answers are not taken any more.
        outdate(WorkspacePanel.ofSelection.filter { !isSettled($0) || $0 == .inspector && now.photo != nil && now.photo != before.photo })
    }

    // MARK: - The layout of the window

    // Where AppKit has the panes, they are set through those (`SidePane`, `AssetStripController`), which move them too.
    public var sidebarMode = PanelMode.expanded { didSet { if sidebarMode != .hidden { lastSidebarMode = sidebarMode } } }
    public var assetsMode = PanelMode.expanded
    public var inspectorMode = PanelMode.expanded { didSet { if inspectorMode != .hidden { lastInspectorMode = inspectorMode } } }
    /// As which a pane was last there: that is how it looks while it slides away, and comes back.
    public private(set) var lastSidebarMode = PanelMode.expanded
    public private(set) var lastInspectorMode = PanelMode.expanded
    /// Of the expanded panes; nil for one that has its usual width.
    public var sidebarWidth: CGFloat?
    public var inspectorWidth: CGFloat?
    /// Of the expanded assets; nil for the usual height.
    public var assetsHeight: CGFloat?
    public var canvasLayout = CanvasLayout()

    public var modes: PanelModes { PanelModes(sidebar: sidebarMode, assets: assetsMode, inspector: inspectorMode) }
    public var hidesAllPanels: Bool { modes == PanelModes(sidebar: .hidden, assets: .hidden, inspector: .hidden) }

    /// The modes before Focus Mode hid the panels; nil outside Focus Mode.
    public private(set) var modesBeforeFocus: PanelModes?
    /// Focus Mode is on: it hid the panels, and none has come back.
    public var isFocusMode: Bool { modesBeforeFocus != nil && hidesAllPanels }
    /// The panels are about to be hidden.
    public func enterFocus() { modesBeforeFocus = modes }
    /// The modes to bring back, if the panels are to come back as they were.
    @discardableResult
    public func leaveFocus() -> PanelModes? {
        defer { set(\.modesBeforeFocus, nil) }
        return modesBeforeFocus
    }

    /// How the user has arranged the window, for the next one and for this one when it is opened again. Focus Mode passes: it has the panels as they were before.
    public var layout: BookWindowLayout {
        BookWindowLayout(modes: isFocusMode ? modesBeforeFocus ?? modes : modes, sidebarWidth: sidebarWidth.map(Double.init), inspectorWidth: inspectorWidth.map(Double.init),
                         assetsHeight: assetsHeight.map(Double.init), canvas: canvasLayout)
    }

    // MARK: - What is read anew

    /// `changedSheets`: those that a change of the book may have made different, nil for all. The list of sheets also says what can be undone, so every change concerns it.
    /// A change of which sheets there are is seen once they are listed (`show`).
    public func refreshScope(for changedSheets: Set<String>?, concernsSources: Bool) -> WorkspaceRefreshScope {
        let inspected = [requestedSheetID, selectedPhoto?.spread].compactMap(\.self)
        let isConcerned = changedSheets.map { !$0.isDisjoint(with: inspected) || requestedSheetID == nil } ?? true
        return WorkspaceRefreshScope(sheets: true, layouts: isConcerned, inspector: isConcerned, bookSettings: changedSheets == nil, assets: concernsSources)
    }

    /// The panels that do not show the book as it is, and that nobody has begun to read again. Another selection puts those here that are about it; whoever hears of another reason does so with
    /// `outdate`. What reads the panels follows it (`PanelReader` of ImageFlowPanels).
    public private(set) var outdated: Set<WorkspacePanel> = []
    public func outdate(_ panels: Set<WorkspacePanel>) { set(\.outdated, outdated.union(panels)) }

    /// Answers may overtake each other.
    @ObservationIgnored private var asked: [WorkspacePanel: Int] = [:]
    @ObservationIgnored private var taken: [WorkspacePanel: Int] = [:]

    /// A panel is about to be read, for this sheet and this page of it. The settings of the book are of neither.
    public func read(_ panel: WorkspacePanel, of sheet: String? = nil, page: PageSide? = nil) -> WorkspaceReading {
        set(\.outdated, outdated.subtracting([panel]))
        asked[panel, default: 0] += 1
        return WorkspaceReading(panel: panel, sheet: sheet, page: page, selectionGeneration: selectionGeneration, turn: asked[panel]!)
    }
    /// Whether the answer is to be shown. Not if a later reading has been answered, nor if the user has selected something else since it was asked for, even if they are back by now:
    /// what they come back to is read again, and an answer of before may be of an older book. One that is only not the newest for the same selection is shown, or a slider that is dragged
    /// would show nothing until it rests.
    public func takes(_ reading: WorkspaceReading) -> Bool {
        if reading.panel.isAboutSelection {
            guard reading.selectionGeneration == selectionGeneration, isAbout(reading.sheet, page: reading.page) else { return false }
        }
        guard reading.turn > taken[reading.panel, default: 0] else { return false }
        taken[reading.panel] = reading.turn
        return true
    }
    /// Whether this is the place that is requested now: what a panel still shows of another one is not to be edited.
    public func isAbout(_ sheet: String?, page: PageSide?) -> Bool { sheet == requestedSheetID && page == requestedPage }
    /// How often a panel has been read.
    public func readings(of panel: WorkspacePanel) -> Int { asked[panel, default: 0] }
    /// The newest reading has been answered: the panel shows every change that it was read for.
    public func isSettled(_ panel: WorkspacePanel) -> Bool { asked[panel] == taken[panel] && !outdated.contains(panel) }

    /// Only what is another is told to the views.
    private func set<Value: Equatable>(_ property: ReferenceWritableKeyPath<BookWorkspace, Value>, _ value: Value) {
        if self[keyPath: property] != value { self[keyPath: property] = value }
    }
}
