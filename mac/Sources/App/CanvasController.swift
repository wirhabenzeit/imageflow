import AppKit
import ImageFlowUI

/// How the canvas shows the book: its layout, the guides, the cover, the captions and marks above the sheets, the menus
/// of the sheets that are not being edited, and Space-drag. The canvas draws; this says what.
@MainActor
final class CanvasController: NSObject, NSMenuItemValidation {
    private unowned let book: BookWindowController
    /// The canvas's layout and the books whose cover is hidden, across launches; neither is read nor written by checks.
    private static var layout: (grid: Bool, columns: Int) {
        get { (PanelPreferences.flag("canvas.grid"), (1...4).first { PanelPreferences.flag("canvas.columns.\($0)") } ?? 2) }
        set {
            PanelPreferences.setFlag("canvas.grid", newValue.grid)
            for count in 1...4 { PanelPreferences.setFlag("canvas.columns.\(count)", count == newValue.columns) }
        }
    }
    private(set) var isGrid: Bool, columns: Int
    private(set) var showsCover = true
    /// The book whose choice about the cover was read.
    private var coverRead: String?
    private var coverLabel: String?
    private var shownRequested = -1
    private var places: [UUID: SheetPlaces] = [:]
    private var monitors: [Any] = []
    private var resigned: NSObjectProtocol?
    private var isSpaceHeld = false, drag: NSPoint?

    init(book: BookWindowController) {
        self.book = book
        (isGrid, columns) = Self.layout
        super.init()
    }

    private var canvas: CanvasScrollView { book.canvas }
    private var ids: [String] { book.sidebar.state?.ids ?? [] }

    /// Once the canvas is in its window.
    func start() {
        canvas.document.columns = isGrid ? columns : 1
        canvas.document.onMenu = { [weak self] in self?.menu(of: $0) }
        canvas.document.boxUnder = { [weak self] in self?.box(of: $0, at: $1) }
        canvas.document.isSplit = { [weak self] in self?.pages(of: $0).split ?? false }
        monitors = [
            NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                self?.book.revealSelection(for: event)
                return self?.space(event) == true ? nil : event
            },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown]) { [weak self] event in
                if self?.pan(event) == true { return nil }
                self?.chooseAlone(event)
                return event
            },
        ].compactMap { $0 }
        // The key comes up in another window, or in another app.
        resigned = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: book.window, queue: .main) { [weak self] _ in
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
        let sheets = book.shownSheets
        let count = sheets.flatMap { $0.pages.halves.indices.contains(index) ? $0.pages.halves[index].count : nil } ?? 1
        return (count, count > 1 && ids.indices.contains(index) && sheets?.split.contains(ids[index]) == true)
    }

    private func caption(of index: Int, _ id: String, mark: BookCheckRow.Level?) -> SheetCaption {
        let labels = book.sidebar.state?.labels ?? []
        let label = labels.indices.contains(index) ? labels[index] : nil
        let pages = pages(of: index)
        let symbol = pages.split ? ("rectangle.split.2x1", "Two page layouts") : pages.count > 1 ? ("rectangle", "Spread layout") : ("rectangle.portrait", "Single page")
        if id == ".cover" {
            return SheetCaption(title: coverLabel ?? ["Cover", label?.name ?? ""].filter { !$0.isEmpty }.joined(separator: " · "), mark: mark)
        }
        let number = label?.pages ?? ""
        let title = [number.isEmpty ? "" : (number.contains("–") ? "Pages " : "Page ") + number, label?.name ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        return SheetCaption(title: title, mark: mark, symbol: book.shownSheets == nil ? nil : symbol.0, symbolName: symbol.1)
    }

    /// With every change of what the window shows.
    func refresh() {
        let document = canvas.document, ids = ids
        if ids.count != document.sheets.count { return }
        let marks = book.jobs.rows.marks
        let captions = ids.enumerated().map { caption(of: $0.offset, $0.element, mark: marks[$0.element]) }
        document.captions = captions
        document.coverIndex = ids.firstIndex(of: ".cover")
        readCover()
        // A cover that is chosen is shown, as in the Electron app.
        if shownRequested != book.requested {
            shownRequested = book.requested
            if !showsCover, book.requested == document.coverIndex { setCover(shown: true) }
        }
        apply()
    }

    // MARK: - Cover and layout

    private var bookKey: String? { book.folderOfDocument?.path }

    private func readCover() {
        guard let key = bookKey, coverRead != key else { return }
        coverRead = key
        let flag = "canvas.hiddenCover." + key
        showsCover = PanelPreferences.hasFlag(flag) ? !PanelPreferences.flag(flag) : book.shownByElectron { $0.hidesCover($1) } != true
    }

    private var hasCover: Bool { canvas.document.coverIndex != nil }

    private func setCover(shown: Bool) {
        showsCover = shown
        if let bookKey { PanelPreferences.setFlag("canvas.hiddenCover." + bookKey, !shown) }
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
        book.panelsResized()
    }

    @objc func toggleCover(_ sender: Any?) {
        // The selection does not stay on a sheet that goes.
        if showsCover, book.requested == canvas.document.coverIndex {
            guard ids.count > 1 else { return NSSound.beep() }
            book.goToSheet(book.requested == 0 ? 1 : 0)
            if book.requested == canvas.document.coverIndex { return }
        }
        shownRequested = book.requested
        setCover(shown: !showsCover)
    }

    @objc func toggleGuides(_ sender: Any?) {
        canvas.document.showsGuides.toggle()
        canvas.document.placeGuides()
    }

    @objc func chooseVertical(_ sender: Any?) { setLayout(grid: false, columns: columns) }
    @objc func chooseGrid(_ sender: Any?) { setLayout(grid: true, columns: columns) }
    @objc func chooseColumns(_ sender: NSMenuItem) { setLayout(grid: true, columns: sender.tag) }

    func setLayout(grid: Bool, columns: Int) {
        (isGrid, self.columns) = (grid, min(max(columns, 1), 4))
        Self.layout = (isGrid, self.columns)
        apply()
        canvas.document.scrollToVisible(canvas.document.sheetFrames.indices.contains(book.requested) ? canvas.document.sheetFrames[book.requested] : .zero)
    }

    /// Canvas Layout, Show Guides and Show Cover of the View menu.
    func installItems(in view: NSMenu) {
        let layout = NSMenu(title: "Canvas Layout"), count = NSMenu(title: "Columns")
        func add(_ menu: NSMenu, _ title: String, _ action: Selector, tag: Int = 0) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            (item.target, item.tag) = (self, tag)
        }
        add(layout, "Vertical", #selector(chooseVertical))
        add(layout, "Grid", #selector(chooseGrid))
        layout.addItem(.separator())
        for columns in 1...4 { add(count, columns == 1 ? "1 Column" : "\(columns) Columns", #selector(chooseColumns(_:)), tag: columns) }
        layout.addItem(withTitle: "Columns", action: nil, keyEquivalent: "").submenu = count
        view.addItem(withTitle: "Canvas Layout", action: nil, keyEquivalent: "").submenu = layout
        add(view, "Show Guides", #selector(toggleGuides))
        add(view, "Show Cover", #selector(toggleCover))
        view.addItem(.separator())
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(chooseVertical): item.state = isGrid ? .off : .on
        case #selector(chooseGrid): item.state = isGrid ? .on : .off
        case #selector(chooseColumns(_:)):
            item.state = isGrid && columns == item.tag ? .on : .off
            return isGrid
        case #selector(toggleGuides): item.state = canvas.document.showsGuides ? .on : .off
        case #selector(toggleCover):
            item.state = hasCover && canvas.document.hiddenSheets.isEmpty ? .on : .off
            return hasCover
        default: break
        }
        return true
    }

    // MARK: - The pointer over sheets that are not edited

    private func menu(of index: Int) -> NSMenu? {
        if index == canvas.document.coverIndex {
            let menu = NSMenu(title: "Cover")
            menu.addItem(withTitle: "Hide Cover", action: #selector(toggleCover), keyEquivalent: "").target = self
            return menu
        }
        // The sidebar's menu of the sheet, which selects it first. A menu on the canvas is about its one sheet.
        book.sidebar.list.selectShownOnly()
        return book.sidebar.list.contextMenu(forRow: index)
    }

    /// A sheet clicked on the canvas, on its preview or in its live editor, is meant alone and not with the spreads selected in the list.
    private func chooseAlone(_ event: NSEvent) {
        guard event.type == .leftMouseDown || event.type == .rightMouseDown, event.window === book.window, book.sidebar.list.isGroup else { return }
        let document = canvas.document, point = document.convert(event.locationInWindow, from: nil)
        guard document.sheetFrames.contains(where: { $0.contains(point) }),
              book.window.contentView?.hitTest(event.locationInWindow)?.isDescendant(of: document) == true else { return }
        book.sidebar.list.selectShownOnly()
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
        guard event.keyCode == 49, event.window === book.window else { return false }
        if event.type == .keyUp {
            guard isSpaceHeld else { return false }
            release()
            return true
        }
        if isSpaceHeld { return true }
        let focus = book.window.firstResponder
        guard !book.pageTyping, !(focus is NSText), !(focus is NSButton), canvas.magnification > 1.01,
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
        guard isSpaceHeld, event.window === book.window else { return false }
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
