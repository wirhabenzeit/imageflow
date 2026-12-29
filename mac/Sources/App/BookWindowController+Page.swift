import AppKit
import ImageFlowAppSupport
import ImageFlowBookCore
import ImageFlowMacViews
import ImageFlowOpenBook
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
    var pageUnconfirmed: String? { editorBridge.pageUnconfirmed }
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

    // MARK: The selected spreads

    /// The book as it is now, for `SpreadCommandRules`.
    var spreadContext: SpreadCommandContext { .init(sidebar.state, acceptsEdits: acceptsEdits, groupActions: sidebar.model.groupActions) }

    /// Whether the book takes this command now for the spread on show, or for all that are selected in the list. A new spread goes behind the one on show.
    func allows(_ command: SpreadCommand) -> Bool {
        let shown = sidebar.state.flatMap { $0.ids.indices.contains(requested) ? [$0.ids[requested]] : nil } ?? []
        return SpreadCommandRules.allows(command, on: sidebar.sheets.isGroup && command != .newSpread ? Array(sidebar.sheets.selection) : shown, in: spreadContext)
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

extension BookWindowController: EditorHost {
    var hasPendingSheetChanges: Bool { !changesToShow.isEmpty }
    var sheetIDs: [String]? { sidebar.state?.ids }
    var sidebarHasFocus: Bool { sidebar.hasFocus }
    func isSheetDirty(_ id: String) -> Bool { sidebar.dirtyIDs.contains(id) }
    func isPreviewOwed(_ index: Int) -> Bool { sidebar.isPreviewOwed(index) }
    func markPreviewOwed(_ index: Int) { sidebar.previewOwed(index) }
    func thumbnailPath(forPhoto id: String) -> String? { assets?.photos.first { $0.id == id }?.thumbnailPath }
    func resetDraftsSeeded() { draftsSeeded = nil }

    func editorCoordinatorDidChange() {
        workspace.follow(requested: requested, active: active)
        chromeChanged()
        previews.windowChanged()
    }
    func editorSelectionDidMove(to index: Int, changed: Bool) {
        if changed {
            tileClock = TileClock(sheet: index)
            // An edit that is still on its way goes without the selection: the user has chosen another sheet since.
            (sheetToSelect, hasSelectedSinceEdit) = (nil, true)
        }
        selectionMoved()
        sidebar.sync()
        if changed {
            refreshLayouts()
            refreshInspector()
        }
    }
    func editorSideDidChange() {
        refreshLayouts()
        refreshInspector()
    }
    func editorDidBecomeLive() {
        refreshLayouts()
        refreshInspector()
    }
    func editorWorkStateDidChange() {
        sync?.lookAtWork()
        historyChanged()
    }
    func editorEditBarDidChange(_ state: EditBarState) {
        previews.windowChanged()
        inspector?.updateEditBarState(state)
    }
    func editorPageEditingEnded() { jobs.checkIfQuiet() }
    func editorAbandonLayoutPreviews() { previews.abandonLayoutPreviewBatch() }
    /// The selection went back to the live sheet, which the editor could not leave.
    func editorSyncSidebar() {
        sidebar.sync()
        refreshLayouts()
        refreshInspector()
    }
    func editorRevealSelection(animated: Bool) { _ = revealSelection(animated: animated) }
    func reportStatus(_ message: String) { report(message) }
    func showNotice(_ text: String, isError: Bool) { show(notice: text, isError: isError) }

    func installLiveCapture(_ live: SheetPreview, places: SheetPlaces?, at index: Int) async throws {
        try await previews.install(live, places: places, at: index)
    }
    func cacheLiveCapture(_ png: Data, places: SheetPlaces?, index: Int, previewURL: String) {
        previews.storeInCache(png, places: places, index: index, previewURL: previewURL)
    }
    func drawOwedPictures(at index: Int) { previews.drawOwedPictures(index) }

    func decoratePageMenu(_ ask: AppAsksShowMenu) -> AppAsksShowMenu { check.added(to: ask) }
    func handleCheckMenuChoice(_ choice: String?) -> Bool { check.takes(choice) }
    func takeCanvasInfo(_ ask: AppAsksCanvasInfo) { canvasShows.take(ask) }
    func startPresentation(from spread: String) -> Bool { present(from: spread) }
    func performSidebarCommand(_ command: String, sheet: Int, target: Int?) { sidebar.perform(command, sheet: sheet, target: target) }
    func switchLayout(of spread: String, page: String?, to layout: String) {
        switchLayout(of: spread, page: page, to: layout, shown: nil, ifStale: .applyBeside)
    }
    func stepSheet(_ key: String) -> Bool { step(key) }
    func beginCarriedDrag() { isDraggingInList = true }

    /// Why a page-initiated source action was not done; nil if it succeeded.
    func performSourceAction(_ ask: AppAsksSourceAction) -> String? {
        let isPhoto = ask.kind == "photo"
        if ask.action == "edit", !isPhoto {
            guard acceptsEdits else { return BookEditing.unsupported }
            editText(ask.id)
            return nil
        }
        switch ask.action {
        case "show-assets": return showInAssets(isPhoto ? .photo : .text, ask.id) ? nil : "The book has no such " + ask.kind + " any more."
        case "show-lightroom": showInLightroom(photoIDs: [ask.id]); return nil
        case "show-photos": showInPhotos([ask.id]); return nil
        default: break
        }
        let path = isPhoto ? assets?.photos.first { $0.id == ask.id }.map { $0.originalPath ?? $0.thumbnailPath ?? "" } : assets?.texts.first { $0.id == ask.id }.map { $0.originalPath ?? "" }
        guard let path else { return "The book has no such " + ask.kind + " any more." }
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return isPhoto ? "The photo’s original is not available." : "The text’s file is missing." }
        if BookJobs.automated { filesOpened.append(ask.action + " " + (path as NSString).lastPathComponent) }
        switch ask.action {
        case "quick-look":
            if assetStrip.model.activeTab != (isPhoto ? .photo : .text) { assetStrip.model.setTab(isPhoto ? .photo : .text) }
            guard assetStrip.quickLook(id: ask.id) else { return "The file cannot be shown." }
        case "reveal": if !BookJobs.automated { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        case "open-app": return assets?.texts.first { $0.id == ask.id }.flatMap(openText)
        case "open": if !BookJobs.automated, !NSWorkspace.shared.open(URL(fileURLWithPath: path)) { return "No app could open " + (path as NSString).lastPathComponent + "." }
        default: return "Not available in the native editor yet."
        }
        return nil
    }

    func importFile(_ path: String, for ask: AppAsksChooseFiles) {
        guard let sheet = sidebar.state?.ids.firstIndex(of: ask.spread) else { return }
        let place = SheetPlace(kind: ask.kind == "photo" ? "photo" : "markdown", id: ask.box, page: ask.page, x: 0, y: 0, width: 1, height: 1), mode = assets?.importPolicy ?? "copy"
        report("Importing files…")
        assetOperations.changeSources { try await $0.importFiles([path], mode: mode, dragged: [], onto: DropPlace(sheet: sheet, spread: ask.spread, half: ask.page.flatMap(PageSide.init) ?? .left, place: place)).words }
    }
}

/// A SwiftUI view over others: it takes the clicks on what it shows, and none beside it.
final class PassingHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        intrinsicContentSize.height > 1 ? super.hitTest(point) : nil
    }
}
