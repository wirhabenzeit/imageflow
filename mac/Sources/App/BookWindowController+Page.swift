import AppKit
import ImageFlowBookCore
import ImageFlowMacViews
import ImageFlowPageChannel
import ImageFlowUI
import SwiftUI
import UniformTypeIdentifiers

/// What the editor page tells the window or leaves to it: which page of a spread is selected, the arrow keys, its notices, and the files of a text box.
extension BookWindowController {
    func connectPage(_ page: PageChannel) {
        page.observe(PageEventSelection.self) { [weak self] in self?.take($0) }
        page.answer(AppAsksArrowKey.self) { [weak self] in PageActionResult(ok: self?.step($0.key) ?? false) }
        page.answer(AppAsksShowLayouts.self) { [weak self] _ in PageActionResult(ok: self?.showLayoutChoices() ?? false) }
        page.answer(AppAsksShowNotice.self) { [weak self] in
            self?.show(notice: $0.text, isError: $0.isError)
            return PageActionResult(ok: true)
        }
        page.answer(AppAsksSourceAction.self) { [weak self] in PageSourceAnswer(error: self?.perform($0) ?? nil) }
        page.answer(AppAsksChooseFiles.self) { [weak self] in PageActionResult(ok: self?.chooseFiles($0) ?? false) }
    }

    // MARK: The selected page

    /// The page that the panels are about, on a sheet whose pages have a layout each.
    var selectedPage: PageSide? { selectedSpread.flatMap { shownSheets?.split.contains($0) == true ? shownSheets?.pages.side(of: requested, selected: selectedSide) ?? .left : nil } }
    var selectedSpread: String? { sidebar.state.flatMap { $0.ids.indices.contains(requested) ? $0.ids[requested] : nil } }

    private func take(_ selection: PageSelected) {
        reportedSelection = selection
        // While the page opens another sheet it speaks of the one before.
        guard selection.spread == selectedSpread, active == requested, pending == nil else { return }
        setSide(selection.page.flatMap(PageSide.init))
    }
    /// The page has opened the sheet: it shows the page that was chosen meanwhile, or the app takes the one it shows.
    func matchSelectedPage() {
        guard let spread = selectedSpread else { return }
        if let side = selectedSide {
            if reportedSelection != PageSelected(spread: spread, page: side.rawValue) { page?.send(PageAsksSelectPage(spread: spread, page: side.rawValue)) { _ in } }
        } else if let reportedSelection, reportedSelection.spread == spread { setSide(reportedSelection.page.flatMap(PageSide.init)) }
    }
    /// The page of the selected sheet that the panels and Place on Current Spread are about, as a click on it chooses it.
    func choosePage(_ side: PageSide) {
        setSide(side)
        matchSelectedPage()
    }
    private func setSide(_ side: PageSide?) {
        let before = selectedPage
        selectedSide = side
        showPageOutline()
        guard selectedPage != before else { return }
        refreshLayouts()
        refreshInspector()
    }
    func showPageOutline() {
        guard let spread = selectedSpread, let sheets = shownSheets else { return canvas.document.pageOutline = nil }
        let isSplit = sheets.split.contains(spread), side = sheets.pages.side(of: requested, selected: selectedSide) ?? (isSplit ? .left : nil)
        let isWhole = sheets.pages.halves.indices.contains(requested) && sheets.pages.halves[requested].count < 2
        canvas.document.pageOutline = isWhole ? nil : side.map { PageOutline(side: $0, isSplit: isSplit) }
        // Over an editor that came since.
        canvas.document.showPageOutline()
    }
    /// A sheet, and the page of it that was clicked or stepped to.
    func select(_ index: Int, side: PageSide?) {
        let before = requested
        select(index)
        guard requested == index, let side else { return }
        setSide(side)
        // Otherwise it is told when the sheet is open.
        if before == index, active == index, pending == nil { matchSelectedPage() }
    }
    func select(_ index: Int, at point: CGPoint) {
        select(index, side: shownSheets?.pages.side(of: index, selected: point.x < 0.5 ? .left : .right))
    }

    // MARK: Arrow keys

    /// Left and right go from page to page, up and down from sheet to sheet, as in the Electron app.
    @discardableResult
    func step(_ key: String) -> Bool {
        guard !coordinator.isClosing, let count = sidebar.state?.ids.count else { return false }
        sidebar.list.selectShownOnly()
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

    /// "Choose a cover layout": the Inspector with its layouts open.
    private func showLayoutChoices() -> Bool {
        if inspector.mode != .expanded { inspector.setMode(.expanded) }
        inspector.sections.layouts.isOpen = true
        inspector.pane.scroll(to: 0)
        return true
    }

    /// For the checks: where the user is, and what the panels are about.
    var placeForChecks: [String: Any] {
        ["sheet": requested, "spread": selectedSpread ?? NSNull(), "side": selectedSide?.rawValue ?? NSNull(), "isLive": active == requested && pending == nil,
         "page": selectedPage?.rawValue ?? NSNull(), "layouts": inspector.layoutPicker.state.page ?? NSNull(), "inspector": inspector.sections.parameters.state.page ?? NSNull(),
         "current": inspector.layoutPicker.state.current ?? NSNull(), "outline": canvas.document.pageOutline.map { [$0.side.rawValue, $0.isSplit] as [Any] } ?? NSNull(),
         "halves": shownSheets?.pages.halves.map { $0.map(\.rawValue) } ?? [], "split": shownSheets?.split.sorted() ?? [], "reported": reportedSelection?.page ?? NSNull(),
         "notice": notices.notice.map { ["text": $0.text, "isError": $0.isError] as [String: Any] } ?? NSNull(), "opened": filesOpened, "quickLook": assetStrip.isQuickLookOpen,
         "layoutsOpen": inspector.isShown && inspector.sections.layouts.isOpen]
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

    // MARK: The files of a box

    /// Why it was not done; nil if it was.
    private func perform(_ ask: AppAsksSourceAction) -> String? {
        let isPhoto = ask.kind == "photo"
        // Its window opens the text also where the original is away.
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

    private func chooseFiles(_ ask: AppAsksChooseFiles) -> Bool {
        guard acceptsEdits, let sheet = sidebar.state?.ids.firstIndex(of: ask.spread) else { return false }
        let isPhoto = ask.kind == "photo", panel = NSOpenPanel()
        panel.title = isPhoto ? "Choose Photo" : "Choose Markdown File"
        panel.prompt = "Choose"
        panel.canChooseDirectories = false
        panel.resolvesAliases = true
        panel.allowedContentTypes = isPhoto ? [.image] : UTType(filenameExtension: "md").map { [$0] } ?? []
        panel.beginSheetModal(for: bookWindow) { [weak self] response in
            guard response == .OK, let path = panel.url?.path else { return }
            self?.importFile(path, isPhoto: isPhoto, spread: ask.spread, sheet: sheet, box: ask.box, page: ask.page.flatMap(PageSide.init))
        }
        return true
    }
    /// One step of Undo: the file into the book, and into the box.
    func importFile(_ path: String, isPhoto: Bool, spread: String, sheet: Int, box: String, page: PageSide?) {
        let place = SheetPlace(kind: isPhoto ? "photo" : "markdown", id: box, page: page?.rawValue, x: 0, y: 0, width: 1, height: 1), mode = assets?.importPolicy ?? "copy"
        report("Importing files…")
        changeSources { try await $0.importFiles([path], mode: mode, dragged: [], onto: DropPlace(sheet: sheet, spread: spread, half: page ?? .left, place: place)).words }
    }
}

/// A SwiftUI view over others: it takes the clicks on what it shows, and none beside it.
final class PassingHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        intrinsicContentSize.height > 1 ? super.hitTest(point) : nil
    }
}
