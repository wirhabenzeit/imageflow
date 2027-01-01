import AppKit
import ImageFlowAppSupport
import ImageFlowBookCore
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowUI
import SwiftUI

/// What a page leaves to its window: the arrow keys, its notices, and what `EditorBridge` and `PreviewPipeline` have done with the panels.
extension BookWindowController {
    /// Whether the window takes an edit: the book is open, and not for reading only.
    var acceptsEdits: Bool { editorBridge.acceptsEdits }

    // MARK: Arrow keys

    /// Left and right go from page to page, up and down from sheet to sheet, as in the Electron app.
    @discardableResult
    func step(_ key: String) -> Bool {
        guard !editorBridge.coordinator.isClosing, let count = workspace.sheets?.ids.count else { return false }
        sidebar.sheets.selectCurrentOnly()
        let pages = workspace.shownSheets?.pages ?? PageSteps(halves: Array(repeating: [], count: count))
        let next: PageSteps.Place?, from = workspace.requestedIndex ?? 0
        switch key {
        case "left", "right": next = pages.page(from: .init(sheet: from, side: workspace.requestedPage ?? workspace.requestedSide), forward: key == "right")
        case "up", "down":
            // In a grid, the sheet above or below in the same column.
            let columns = canvas.document.columns, to = from + (key == "down" ? columns : -columns)
            next = columns == 1 ? pages.sheet(from: from, down: key == "down") : (0..<count).contains(to) ? .init(sheet: to, side: nil) : nil
        default: return false
        }
        // The keys go from the selection, which may have been scrolled away.
        if next == nil || next?.sheet == from { revealSelection() }
        guard let next, let sheet = workspace.sheet(at: next.sheet), canvas.document.sheetFrames.indices.contains(next.sheet), !canvas.document.hiddenSheets.contains(next.sheet) else { return false }
        editorBridge.select(sheet, side: next.side)
        if next.sheet != from { canvas.focusSheetForEditing(next.sheet, animated: true) }
        return true
    }
    func step(_ key: NSEvent.SpecialKey) {
        let names: [NSEvent.SpecialKey: String] = [.upArrow: "up", .downArrow: "down", .leftArrow: "left", .rightArrow: "right"]
        if let name = names[key] { step(name) }
    }

    // MARK: The selected spreads

    /// The book as it is now, for `SpreadCommandRules`.
    var spreadContext: SpreadCommandContext { .init(workspace.sheets, acceptsEdits: acceptsEdits, groupActions: sidebar.model.groupActions) }

    /// Whether the book takes this command now for the sheets it is about.
    func allows(_ command: SpreadCommand) -> Bool {
        SpreadCommandRules.allows(command, on: workspace.sheets(for: command), in: spreadContext)
    }

    // MARK: Notices

    /// `isError`: words that the user was told already are not told again.
    func show(notice text: String, isError: Bool) {
        guard !text.isEmpty, !(isError && editing.refusals.words == text && chrome.shows(.refusal(text))) else { return }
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
        if assetsPane.mode != .expanded { assetsPane.set(.expanded) }
        assetStrip.model.setTab(kind)
        if !assetStrip.shows(id) {
            assetStrip.model.setSearch("")
            if !assetStrip.shows(id) { assetStrip.model.setFilter(.all) }
        }
        assetStrip.select(ids: [id], chooses: true)
        return assetStrip.selectedIDs == [id]
    }
}

/// What `EditorBridge` asks of its window.
extension BookWindowController {
    var sidebarHasFocus: Bool { sidebar.hasFocus }
    func thumbnailPath(forPhoto id: String) -> String? { assets?[AssetKey(.photo, id)]?.thumbnailPath }

    func editorCoordinatorDidChange() {
        historyChanged()
        stateChanges.note()
        previews.windowChanged()
    }
    /// The user has selected a sheet: another one, or the same again.
    func editorSelectionDidMove(changed: Bool) {
        if changed {
            previews.tileClock = TileClock(sheet: workspace.requestedIndex ?? 0)
            // An edit that is still on its way goes without the selection: the user has chosen another sheet since.
            (sheetToSelect, hasSelectedSinceEdit) = (nil, true)
        }
        selectionMoved()
        sidebar.sync()
        if changed { refreshSheetPanels() }
    }
    func editorSideDidChange() { refreshSheetPanels() }
    func editorDidBecomeLive() { refreshSheetPanels() }
    func editorWorkStateDidChange() {
        sync?.lookAtWork()
        historyChanged()
    }
    func editorEditBarDidChange(_ state: EditBarState) {
        previews.windowChanged()
        inspector?.updateEditBarState(state)
    }
    /// The selection went back to the live sheet, which the editor could not leave.
    func editorSyncSidebar() {
        sidebar.sync()
        refreshSheetPanels()
    }
    func editorRevealSelection(animated: Bool) { _ = revealSelection(animated: animated) }
    func reportStatus(_ message: String) { report(message) }
    func showNotice(_ text: String, isError: Bool) { show(notice: text, isError: isError) }

    func decoratePageMenu(_ ask: AppAsksShowMenu) -> AppAsksShowMenu { check.added(to: ask) }
    func handleCheckMenuChoice(_ choice: String?) -> Bool { check.takes(choice) }
    func takeCanvasInfo(_ ask: AppAsksCanvasInfo) { canvasShows.take(ask) }
    func startPresentation(from spread: String) -> Bool { present(from: spread) }
    func perform(_ command: SpreadCommand, on sheet: String) { sidebar.perform(command, on: [sheet]) }
    func switchLayout(of spread: String, page: String?, to layout: String) {
        switchLayout(of: spread, page: page.flatMap(PageSide.init), to: layout, shown: nil, ifStale: .applyBeside)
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
        let asset = assets?[AssetKey(isPhoto ? .photo : .text, ask.id)], path = asset.map { $0.shownPath ?? "" }
        guard let path else { return "The book has no such " + ask.kind + " any more." }
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return isPhoto ? "The photo’s original is not available." : "The text’s file is missing." }
        if BookJobs.automated { filesOpened.append(ask.action + " " + (path as NSString).lastPathComponent) }
        switch ask.action {
        case "quick-look":
            if assetStrip.model.activeTab != (isPhoto ? .photo : .text) { assetStrip.model.setTab(isPhoto ? .photo : .text) }
            guard assetStrip.quickLook(id: ask.id) else { return "The file cannot be shown." }
        case "reveal": if !BookJobs.automated { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        case "open-app": return isPhoto ? nil : asset.flatMap(openText)
        case "open": if !BookJobs.automated, !NSWorkspace.shared.open(URL(fileURLWithPath: path)) { return "No app could open " + (path as NSString).lastPathComponent + "." }
        default: return "Not available in the native editor yet."
        }
        return nil
    }

    func importFile(_ path: String, for ask: AppAsksChooseFiles) {
        guard let sheet = workspace.index(of: ask.spread) else { return }
        let place = SheetPlace(kind: ask.kind == "photo" ? "photo" : "markdown", id: ask.box, page: ask.page, x: 0, y: 0, width: 1, height: 1), mode = assets?.importMode ?? .copy
        report("Importing files…")
        assetOperations.changeSources { try await $0.importFiles([path], mode: mode, dragged: [], onto: DropPlace(sheet: sheet, spread: ask.spread, half: ask.page.flatMap(PageSide.init) ?? .left, place: place)).words }
    }
}

/// What the jobs of the book ask of its window.
extension BookWindowController {
    /// What the user is in the middle of here (`BookObserver.work`). All of it is observable.
    var work: WindowWork {
        guard !editorBridge.coordinator.isClosing else { return WindowWork() }
        return WindowWork(isEditing: editorBridge.isEditingInPage, isDrawing: !isBookOpen || isDrawing)
    }
    /// Something is typed here that is not in the book. Where the window takes no edit, it stays in its field, and the user was told (`settle`).
    var hasInput: Bool {
        acceptsEdits && (inspector.uncommittedNotice != nil || editorBridge.pageTyping || editorBridge.pageHasEdits) || textEditors.windows.values.contains { $0.model.isEdited }
    }
    /// The editor opens or leaves a sheet, or pictures are drawn.
    var isDrawing: Bool { editorBridge.pending != nil || previews.previewTask != nil || previews.renderingLayoutKey != nil }
    /// The book is open, and is not being closed.
    var isBookOpen: Bool { editorBridge.coordinator.ready && !editorBridge.coordinator.isClosing }
    func showCheck(scope: String?) { check.show(scope: scope) }
}

/// What `CanvasController` asks of its window.
extension BookWindowController {
    /// Text is being typed on the page, which takes the Space.
    var isTypingOnPage: Bool { editorBridge.pageTyping }
    /// The canvas has another zoom: the live editor goes along, and the bars show it.
    func canvasZoomed() {
        editorBridge.placeBrowser()
        showZoom()
    }
}

/// What `PreviewPipeline` has its window do.
extension BookWindowController {
    /// Sheets have other previews, or one that is out of date: the sidebar shows it.
    func previewsChanged() { sidebar.sync() }
    /// Whether the sidebar shows this sheet, or nearly.
    func isNearInSidebar(_ index: Int) -> Bool { sidebar.sheets.isNear(index) }
    func show(tiles: [String: CGImage], for key: String) { inspector.layoutPicker.applyImages(tiles, for: key) }
}

/// A SwiftUI view over others: it takes the clicks on what it shows, and none beside it.
final class PassingHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        intrinsicContentSize.height > 1 ? super.hitTest(point) : nil
    }
}
