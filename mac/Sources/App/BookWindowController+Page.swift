import AppKit
import ImageFlowAppSupport
import ImageFlowBookCore
import ImageFlowMacViews
import ImageFlowPageChannel
import ImageFlowUI
import SwiftUI

/// What the window, its panels and the sync ask of the editor and its page, which `EditorBridge` has; and what a page leaves to its window: the arrow keys and its notices.
extension BookWindowController {
    var coordinator: DocumentCoordinator {
        get { editorBridge.coordinator }
        set { editorBridge.coordinator = newValue }
    }
    var active: Int? { editorBridge.active }
    var pending: Int? { editorBridge.pending }
    var requested: Int {
        get { editorBridge.requested }
        set { editorBridge.requested = newValue }
    }

    var browser: NSView? { editorBridge.browser }
    var editorContainer: EditorContainerView? { editorBridge.editorContainer }
    var swappedLiveSheet: SwappedSheetView? {
        get { editorBridge.swappedLiveSheet }
        set { editorBridge.swappedLiveSheet = newValue }
    }
    var editorShowsSheet: Bool { editorBridge.editorShowsSheet }

    var page: PageChannel? { editorBridge.page }
    var pageMenu: PageMenu { editorBridge.pageMenu }
    var pageEditing: PageEditing? { editorBridge.pageEditing }
    var pageTyping: Bool { editorBridge.pageTyping }
    var pageHasEdits: Bool { editorBridge.pageHasEdits }
    var pageHasEditor: Bool { editorBridge.pageHasEditor }
    var pageNote: String { editorBridge.pageNote }
    var isEditingInPage: Bool { editorBridge.isEditingInPage }
    var editBarState: EditBarState { editorBridge.editBarState }
    var editBarAppliedAt: Date { editorBridge.editBarAppliedAt }
    var livePlaces: [String: SheetPlaces] { editorBridge.livePlaces }
    var carried: DraggedContent? { editorBridge.carried }
    var filesAsked: AppAsksChooseFiles? {
        get { editorBridge.filesAsked }
        set { editorBridge.filesAsked = newValue }
    }

    var selectedPage: PageSide? { editorBridge.selectedPage }
    var selectedSpread: String? { editorBridge.selectedSpread }
    var selectedSide: PageSide? { editorBridge.selectedSide }

    func select(_ index: Int) { editorBridge.select(index) }
    func select(_ index: Int, side: PageSide?) { editorBridge.select(index, side: side) }
    func select(_ index: Int, at point: CGPoint) { editorBridge.select(index, at: point) }
    func choosePage(_ side: PageSide) { editorBridge.choosePage(side) }
    func showPageOutline() { editorBridge.showPageOutline() }
    func advance() { editorBridge.advance() }
    func pageToCommand() -> PageChannel? { editorBridge.pageToCommand() }
    func performEditBarAction(_ name: String, _ payload: [String: ParameterValue]?) { editorBridge.performEditBarAction(name, payload) }
    func endDragOfPage() { editorBridge.endDragOfPage() }
    func importFile(_ path: String, for ask: AppAsksChooseFiles) { editorBridge.importFile(path, for: ask) }

    // MARK: Arrow keys

    /// Left and right go from page to page, up and down from sheet to sheet, as in the Electron app.
    @discardableResult
    func step(_ key: String) -> Bool {
        guard !coordinator.isClosing, let count = sidebar.state?.ids.count else { return false }
        sidebar.sheets.selectCurrentOnly()
        let pages = shownSheets?.pages ?? PageSteps(halves: Array(repeating: [], count: count))
        let next: PageSteps.Place?
        switch key {
        case "left", "right": next = pages.page(from: .init(sheet: requested, side: selectedPage ?? selectedSide), forward: key == "right")
        case "up", "down":
            // In a grid, the sheet above or below in the same column.
            let columns = canvas.document.columns, to = requested + (key == "down" ? columns : -columns)
            next = columns == 1 ? pages.sheet(from: requested, down: key == "down") : (0..<count).contains(to) ? .init(sheet: to, side: nil) : nil
        default: return false
        }
        // The keys go from the selection, which may have been scrolled away.
        if next == nil || next?.sheet == requested { revealSelection() }
        guard let next, canvas.document.sheetFrames.indices.contains(next.sheet), !canvas.document.hiddenSheets.contains(next.sheet) else { return false }
        let isOther = next.sheet != requested
        select(next.sheet, side: next.side)
        if isOther, requested == next.sheet { canvas.focusSheetForEditing(next.sheet, animated: true) }
        return requested == next.sheet
    }
    func step(_ key: NSEvent.SpecialKey) {
        let names: [NSEvent.SpecialKey: String] = [.upArrow: "up", .downArrow: "down", .leftArrow: "left", .rightArrow: "right"]
        if let name = names[key] { step(name) }
    }

    /// For the checks: where the user is, and what the panels are about.
    var placeForChecks: [String: Any] {
        ["sheet": requested, "spread": selectedSpread ?? NSNull(), "side": selectedSide?.rawValue ?? NSNull(), "isLive": active == requested && pending == nil,
         "page": selectedPage?.rawValue ?? NSNull(), "layouts": inspector.layoutPicker.state.page ?? NSNull(), "inspector": inspector.sections.parameters.state.page ?? NSNull(),
         "current": inspector.layoutPicker.state.current ?? NSNull(), "outline": canvas.document.pageOutline.map { [$0.side.rawValue, $0.isSplit] as [Any] } ?? NSNull(),
         "halves": shownSheets?.pages.halves.map { $0.map(\.rawValue) } ?? [], "split": shownSheets?.split.sorted() ?? [], "reported": editorBridge.reportedSelection?.page ?? NSNull(),
         "notice": notices.notice.map { ["text": $0.text, "isError": $0.isError] as [String: Any] } ?? NSNull(), "opened": filesOpened, "asksFor": filesAsked?.kind ?? NSNull(), "quickLook": assetStrip.isQuickLookOpen]
    }

    // MARK: Notices

    /// `isError`: words that the user was told already are not told again.
    func show(notice text: String, isError: Bool) {
        guard !text.isEmpty, !(isError && editing.refusals.words == text && statusText == text) else { return }
        notices.show(.init(text, isError: isError))
        fputs(text + "\n", stderr)
    }
    func placeNotices() {
        let host = PassingHostingView(rootView: PageNoticeView(state: notices))
        host.sizingOptions = [.intrinsicContentSize]
        host.translatesAutoresizingMaskIntoConstraints = false
        canvasColumn.addSubview(host, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            host.centerXAnchor.constraint(equalTo: canvas.centerXAnchor), host.topAnchor.constraint(equalTo: canvas.safeAreaLayoutGuide.topAnchor, constant: 8),
            host.widthAnchor.constraint(lessThanOrEqualTo: canvas.widthAnchor, constant: -16),
        ])
        if let updates = (NSApp.delegate as? DocumentAppDelegate)?.updates {
            let update = PassingHostingView(rootView: UpdateNoticeView(state: updates.state))
            update.sizingOptions = [.intrinsicContentSize]
            update.translatesAutoresizingMaskIntoConstraints = false
            canvasColumn.addSubview(update, positioned: .above, relativeTo: nil)
            NSLayoutConstraint.activate([update.trailingAnchor.constraint(equalTo: canvas.trailingAnchor), update.topAnchor.constraint(equalTo: canvas.safeAreaLayoutGuide.topAnchor, constant: 8)])
        }
        notices.onShow = { [weak self] notice in
            guard let self else { return }
            NSAccessibility.post(element: bookWindow, notification: .announcementRequested, userInfo: [.announcement: notice.text,
                .priority: (notice.isError ? NSAccessibilityPriorityLevel.high : .medium).rawValue])
        }
    }

    // MARK: Assets

    /// The asset panel with this one selected and in view: what of its filter and search hides it goes.
    func showInAssets(_ kind: AssetKind, _ id: String) -> Bool {
        if assetsMode != .expanded { setAssetsMode(.expanded) }
        assetStrip.model.setTab(kind)
        if !assetStrip.shows(id) {
            assetStrip.model.setSearch("")
            if !assetStrip.shows(id) { assetStrip.model.setFilter(.all) }
        }
        assetStrip.select(ids: [id], chooses: true)
        return assetStrip.selectedIDs == [id]
    }
}

/// A SwiftUI view over others: it takes the clicks on what it shows, and none beside it.
final class PassingHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        intrinsicContentSize.height > 1 ? super.hitTest(point) : nil
    }
}
