import AppKit
import ImageFlowBookCore
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowBookCheck
import ImageFlowUI

/// How the canvas shows the book: its layout, the guides, the cover, the captions and marks above the sheets, the menus
/// of the sheets that are not being edited, and Space-drag. The canvas draws; this says what.
@MainActor
final class CanvasController: NSObject, NSMenuItemValidation {
    private unowned let host: BookWindowController
    private let canvas: CanvasScrollView, workspace: BookWorkspace, checks: BookChecks, sidebar: ThumbnailSidebar, bookWindow: NSWindow
    var isGrid: Bool { workspace.canvasLayout.isGrid }
    var columns: Int { workspace.canvasLayout.columns }
    private(set) var showsCover = true
    /// Whether the cover is hidden is remembered for the book, for its next window. nil until the book is open.
    private var coverIsHidden: BookFlag?
    private var coverLabel: String?
    private var shownRequested = -1
    private var places: [UUID: SheetPlaces] = [:]
    private var monitors: [Any] = []
    private var resigned: NSObjectProtocol?
    private var isSpaceHeld = false, drag: NSPoint?

    init(host: BookWindowController, canvas: CanvasScrollView, workspace: BookWorkspace, checks: BookChecks, sidebar: ThumbnailSidebar, bookWindow: NSWindow) {
        (self.host, self.canvas, self.workspace) = (host, canvas, workspace)
        (self.checks, self.sidebar, self.bookWindow) = (checks, sidebar, bookWindow)
        super.init()
    }

    private var ids: [String] { workspace.sheetIDs }
    private var requested: Int { workspace.requestedIndex ?? 0 }

    /// Once the canvas is in its window.
    func start() {
        canvas.document.columns = isGrid ? columns : 1
        canvas.document.onMenu = { [weak self] in self?.menu(of: $0) }
        canvas.document.boxUnder = { [weak self] in self?.box(of: $0, at: $1) }
        canvas.document.isSplit = { [weak self] in self?.pages(of: $0).split ?? false }
        monitors = [
            NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                self?.space(event) == true || self?.host.holdsBack(event) == true ? nil : event
            },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown]) { [weak self] event in
                if self?.pan(event) == true { return nil }
                self?.chooseAlone(event)
                return event
            },
        ].compactMap { $0 }
        // The key comes up in another window, or in another app.
        resigned = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: bookWindow, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.release() }
        }
    }

    func end() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        resigned.map(NotificationCenter.default.removeObserver)
        release()
    }

    // MARK: - What stands above and over the sheets

    /// The page worked out the guides of the template's format and what the cover is called.
    func take(_ info: AppAsksCanvasInfo) {
        let guides = { (shapes: [CanvasGuideShape]) in shapes.compactMap { shape in
            SheetGuide.Kind(rawValue: shape.kind).map { SheetGuide(kind: $0, rect: CGRect(x: shape.x, y: shape.y, width: shape.width, height: shape.height)) }
        } }
        (canvas.document.spreadGuides, canvas.document.coverGuides, coverLabel) = (guides(info.spread), guides(info.cover), info.coverLabel)
        canvas.document.placeGuides()
        refresh()
    }

    private func pages(of index: Int) -> (count: Int, split: Bool) {
        let sheets = workspace.shownSheets
        let count = sheets.flatMap { $0.pages.halves.indices.contains(index) ? $0.pages.halves[index].count : nil } ?? 1
        return (count, count > 1 && ids.indices.contains(index) && sheets?.split.contains(ids[index]) == true)
    }

    private func caption(of index: Int, _ row: SheetList.Row, mark: BookCheckRow.Level?) -> SheetCaption {
        let pages = pages(of: index)
        let symbol = pages.split ? ("rectangle.split.2x1", "Two page layouts") : pages.count > 1 ? ("rectangle", "Spread layout") : ("rectangle.portrait", "Single page")
        if row.id == coverID {
            return SheetCaption(title: coverLabel ?? ["Cover", row.name].filter { !$0.isEmpty }.joined(separator: " · "), mark: mark)
        }
        let title = [(row.pages.contains("–") ? "Pages " : "Page ") + row.pages, row.name].filter { !$0.isEmpty }.joined(separator: " · ")
        return SheetCaption(title: title, mark: mark, symbol: workspace.shownSheets == nil ? nil : symbol.0, symbolName: symbol.1)
    }

    /// With every change of what the window shows.
    func refresh() {
        let document = canvas.document, rows = workspace.sheets?.rows ?? []
        if rows.count != document.sheets.count { return }
        let marks = checks.rows.marks
        let captions = rows.enumerated().map { caption(of: $0.offset, $0.element, mark: marks[$0.element.id.text]) }
        document.captions = captions
        document.coverIndex = rows.firstIndex { $0.id == coverID }
        // A cover that is chosen is shown, as in the Electron app.
        if shownRequested != requested {
            shownRequested = requested
            if !showsCover, requested == document.coverIndex { setCover(shown: true) }
        }
        apply()
    }

    // MARK: - Cover and layout

    /// The book is known now, and none of its sheets is on show yet.
    func bookOpened(id: String?, folder: URL) {
        let flag = BookFlag("canvas.hiddenCover", book: id, folder: folder.path, in: host.services.preferences)
        flag.adopt()
        (coverIsHidden, showsCover) = (flag, !flag.value)
    }

    private var hasCover: Bool { canvas.document.coverIndex != nil }

    private func setCover(shown: Bool) {
        showsCover = shown
        coverIsHidden?.set(!shown)
        apply()
    }

    /// Lays the canvas out again if its columns or the hidden sheets are others now.
    private func apply() {
        let document = canvas.document
        // A book without spreads shows its cover: an empty canvas would give the editor no size, and CEF ends the app over that.
        let hides = !showsCover && document.sheets.count > 1
        let hidden = hides ? Set([document.coverIndex].compactMap { $0 }) : []
        let columns = isGrid ? columns : 1
        guard hidden != document.hiddenSheets || columns != document.columns else { return }
        (document.hiddenSheets, document.columns) = (hidden, columns)
        canvas.updateDocumentLayout(preservingViewport: true)
        host.panelsResized()
    }

    @objc func toggleCanvasCover(_ sender: Any?) {
        // The selection does not stay on a sheet that goes.
        if showsCover, requested == canvas.document.coverIndex {
            guard let other = workspace.sheet(at: requested == 0 ? 1 : 0), ids.count > 1 else { return host.ports.beep() }
            host.goToSheet(other)
            if requested == canvas.document.coverIndex { return }
        }
        shownRequested = requested
        setCover(shown: !showsCover)
    }

    @objc func toggleCanvasGuides(_ sender: Any?) {
        canvas.document.showsGuides.toggle()
        canvas.document.placeGuides()
    }

    @objc func chooseCanvasVertical(_ sender: Any?) { setLayout(grid: false, columns: columns) }
    @objc func chooseCanvasGrid(_ sender: Any?) { setLayout(grid: true, columns: columns) }
    @objc func chooseCanvasColumns(_ sender: NSMenuItem) { setLayout(grid: true, columns: sender.tag) }

    func show(_ layout: CanvasLayout) {
        workspace.canvasLayout = layout
        apply()
    }
    func setLayout(grid: Bool, columns: Int) {
        show(CanvasLayout(isGrid: grid, columns: columns))
        host.layoutChanged()
        canvas.document.scrollToVisible(canvas.document.sheetFrames.indices.contains(requested) ? canvas.document.sheetFrames[requested] : .zero)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(chooseCanvasVertical(_:)): item.state = isGrid ? .off : .on
        case #selector(chooseCanvasGrid(_:)): item.state = isGrid ? .on : .off
        case #selector(chooseCanvasColumns(_:)):
            item.state = isGrid && columns == item.tag ? .on : .off
            return isGrid
        case #selector(toggleCanvasGuides(_:)): item.state = canvas.document.showsGuides ? .on : .off
        case #selector(toggleCanvasCover(_:)):
            item.state = hasCover && canvas.document.hiddenSheets.isEmpty ? .on : .off
            return hasCover
        case #selector(zoomInAction(_:)): return host.presentationHasKeys || canZoomIn
        case #selector(zoomOutAction(_:)): return host.presentationHasKeys || canZoomOut
        default: break
        }
        return true
    }

    // MARK: - Zoom

    var canZoomIn: Bool { canvas.magnification < canvas.maxMagnification - 0.001 }
    var canZoomOut: Bool { canvas.magnification > canvas.minMagnification + 0.001 }

    @objc func zoomInAction(_ sender: Any?) { if !host.zoomsPresentation(.zoomIn) { zoom(by: 1.2) } }
    @objc func zoomOutAction(_ sender: Any?) { if !host.zoomsPresentation(.zoomOut) { zoom(by: 1 / 1.2) } }
    @objc func zoomActualSizeAction(_ sender: Any?) {
        if host.zoomsPresentation(.zoomFit) { return }
        canvas.zoomToActualSize()
        host.canvasZoomed()
    }
    @objc func zoomToFitAction(_ sender: Any?) {
        if host.zoomsPresentation(.zoomFit) { return }
        canvas.resetZoomToFit()
        host.canvasZoomed()
    }
    private func zoom(by factor: CGFloat) {
        let clip = canvas.contentView
        let centre = clip.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.midY), to: nil)
        canvas.magnify(by: factor - 1, atWindowPoint: centre)
        host.canvasZoomed()
    }

    // MARK: - The pointer over sheets that are not edited

    /// `layouts` and `isEditing`: as for `SidebarModel.menu`, where the sheet is the live one.
    func menu(of index: Int, isEditing: Bool = false, layouts: SidebarModel.LayoutMenu? = nil) -> NSMenu? {
        if index == canvas.document.coverIndex {
            let menu = NSMenu(title: "Cover")
            menu.addItem(withTitle: "Hide Cover", action: #selector(toggleCanvasCover(_:)), keyEquivalent: "").target = self
            return menu
        }
        // The sidebar's menu of the sheet, which selects it first. A menu on the canvas is about its one sheet.
        sidebar.model.list.selectCurrentOnly()
        return sidebar.model.menu(for: index, isEditing: isEditing, layouts: layouts).map { NSMenu("Spread", $0) }
    }

    /// A sheet clicked on the canvas, on its preview or in its live editor, is meant alone and not with the spreads selected in the list.
    private func chooseAlone(_ event: NSEvent) {
        guard event.type == .leftMouseDown || event.type == .rightMouseDown, event.window === bookWindow, sidebar.model.list.isGroup else { return }
        let document = canvas.document, point = document.convert(event.locationInWindow, from: nil)
        guard document.sheetFrames.contains(where: { $0.contains(point) }),
              bookWindow.contentView?.hitTest(event.locationInWindow)?.isDescendant(of: document) == true else { return }
        sidebar.model.list.selectCurrentOnly()
    }

    /// Where a box of a sheet is, in parts of it, from what is kept with its picture.
    private func box(of index: Int, at point: CGPoint) -> CGRect? {
        guard canvas.document.sheets.indices.contains(index) else { return nil }
        let sheet = canvas.document.sheets[index]
        if places.count > 400 { places = [:] }
        let found = places[sheet.id] ?? SheetPlaces.kept(with: sheet.url)
        if let found { places[sheet.id] = found }
        return found?.places.last { $0.rect.contains(point) }?.rect
    }

    // MARK: - Space-drag

    /// Space held with the canvas zoomed in: a drag moves it. Not while text is typed, and not at fit, where there is nowhere to go sideways.
    private func space(_ event: NSEvent) -> Bool {
        guard event.keyCode == 49, event.window === bookWindow else { return false }
        if event.type == .keyUp {
            guard isSpaceHeld else { return false }
            release()
            return true
        }
        if isSpaceHeld { return true }
        let focus = bookWindow.firstResponder
        guard !host.isTypingOnPage, !(focus is NSText), !(focus is NSButton), canvas.magnification > 1.01,
              event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else { return false }
        isSpaceHeld = true
        NSCursor.openHand.set()
        return true
    }

    private func release() {
        guard isSpaceHeld else { return }
        (isSpaceHeld, drag) = (false, nil)
        NSCursor.arrow.set()
    }

    private func pan(_ event: NSEvent) -> Bool {
        guard isSpaceHeld, event.window === bookWindow else { return false }
        switch event.type {
        case .leftMouseDown:
            guard canvas.bounds.contains(canvas.convert(event.locationInWindow, from: nil)) else { return false }
            drag = event.locationInWindow
            NSCursor.closedHand.set()
        case .leftMouseDragged:
            guard let from = drag else { return false }
            drag = event.locationInWindow
            let clip = canvas.contentView, scale = max(canvas.magnification, 0.01)
            let proposed = CGRect(origin: CGPoint(x: clip.bounds.minX - (event.locationInWindow.x - from.x) / scale,
                                                  // The document is flipped, the window is not.
                                                  y: clip.bounds.minY + (event.locationInWindow.y - from.y) / scale), size: clip.bounds.size)
            clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
            canvas.reflectScrolledClipView(clip)
            NSCursor.closedHand.set()
        case .leftMouseUp:
            guard drag != nil else { return false }
            drag = nil
            NSCursor.openHand.set()
        default: return false
        }
        return true
    }
}
