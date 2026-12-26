import AppKit
import ImageFlowUI

/// The book window's toolbar, across everything beside the sidebar, whose toggle is above it: the book's name at its leading end, and at its
/// trailing end the book's history, the zoom, Export PDF, and what is about the window's layout, Focus Mode and the Inspector's toggle. The
/// toggle of the asset panel is where that panel is, in the status bar.
///
/// Undo and redo validate against the history state the sidebar's own buttons show, and the zoom group steps the canvas's magnification
/// with the middle segment returning to fit (⌘9; ⌘0 is Actual Size). The zoom reads relative to print size: 100% is a sheet at its
/// physical size on the current display. A side pane's button toggles it on a click and opens its Expanded / Compact / Hidden menu on
/// a long press.
@MainActor
final class WindowToolbar: NSObject, NSToolbarDelegate, NSToolbarItemValidation, NSMenuDelegate {
    /// The toolbar's items, by identifier.
    private enum IDs {
        static let sidebar = NSToolbarItem.Identifier("imageflow.sidebar")
        static let sidebarDivider = NSToolbarItem.Identifier("imageflow.sidebar-divider")
        static let undo = NSToolbarItem.Identifier("imageflow.undo")
        static let redo = NSToolbarItem.Identifier("imageflow.redo")
        static let zoom = NSToolbarItem.Identifier("imageflow.zoom")
        static let export = NSToolbarItem.Identifier("imageflow.export")
        static let focus = NSToolbarItem.Identifier("imageflow.focus")
        static let inspector = NSToolbarItem.Identifier("imageflow.inspector")
    }

    private unowned let book: BookWindowController
    private let toolbar = NSToolbar(identifier: "imageflow.book")
    /// Follows the sidebar's divider.
    private let sidebarDivider: NSTrackingSeparatorToolbarItem
    private var sidebarItem: NSToolbarItem!
    private var undoItem: NSToolbarItem!
    private var redoItem: NSToolbarItem!
    private var zoomItem: NSToolbarItem!
    private var inspectorItem: NSToolbarItem!
    private var exportItem: NSMenuToolbarItem!
    private var focusItem: NSToolbarItem!
    /// The zoom group as one segment control: zoom out, the fit-or-percentage middle, zoom in.
    private let zoomControl = NSSegmentedControl()

    init(book: BookWindowController) {
        self.book = book
        sidebarDivider = NSTrackingSeparatorToolbarItem(identifier: IDs.sidebarDivider, splitView: book.sidebar.split.sidebarSplit, dividerIndex: 0)
        super.init()
        sidebarItem = panelItem(IDs.sidebar, label: "Sidebar", symbol: "sidebar.leading",
                                action: #selector(toggleSidebar),
                                menu: PanelPreferences.modeMenu("Sidebar", target: book.sidebar,
                                                                action: #selector(SidebarController.chooseMode(_:)), compactKey: "s"))
        undoItem = buttonItem(IDs.undo, label: "Undo", symbol: "arrow.uturn.backward", action: #selector(undoEdit))
        redoItem = buttonItem(IDs.redo, label: "Redo", symbol: "arrow.uturn.forward", action: #selector(redoEdit))
        inspectorItem = panelItem(IDs.inspector, label: "Inspector", symbol: "sidebar.trailing",
                                  action: #selector(toggleInspector),
                                  menu: PanelPreferences.modeMenu("Inspector", target: book.inspector,
                                                                  action: #selector(InspectorController.chooseMode(_:)), compactKey: "i"))
        focusItem = buttonItem(IDs.focus, label: "Focus Mode", symbol: "arrow.up.left.and.arrow.down.right", action: #selector(toggleFocusMode))
        exportItem = makeExportItem()
        zoomItem = makeZoomItem()
        toolbar.delegate = self
        // Icons only, like Finder and Mail: labels would make the band twice as tall as the editor needs.
        toolbar.displayMode = .iconOnly
        refreshState()
    }

    /// Puts the toolbar on the window, in its title bar and with the small controls of the compact style. Only a document's window shows its title there (`BookDocument`).
    func attach(to window: NSWindow) {
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
        window.titleVisibility = .hidden
    }

    /// A bordered toolbar button with an SF Symbol, in the unified toolbar's own style.
    private func buttonItem(_ identifier: NSToolbarItem.Identifier, label: String, symbol: String, action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.paletteLabel = label
        item.isBordered = true
        item.image = Self.symbol(symbol, label)
        item.target = self
        item.action = action
        return item
    }

    /// A panel's button: a click toggles the panel, a long press opens its modes.
    private func panelItem(_ identifier: NSToolbarItem.Identifier, label: String, symbol: String,
                           action: Selector, menu: NSMenu) -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.paletteLabel = label
        item.isBordered = true
        item.image = Self.symbol(symbol, label)
        item.target = self
        item.action = action
        // On a long press, as the system's own; the View menu has the same one. An arrow would not fit over a narrow sidebar.
        item.menu = menu
        item.showsIndicator = false
        return item
    }

    /// Export PDF: a click exports what the book view shows, or cancels the export in flight, whose progress the status bar has;
    /// the arrow has the content and the cover PDF.
    private func makeExportItem() -> NSMenuToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: IDs.export)
        item.label = "Export PDF"
        item.paletteLabel = "Export PDF"
        item.isBordered = true
        item.image = Self.symbol("square.and.arrow.up", "Export PDF")
        item.target = self
        item.action = #selector(exportClicked)
        item.showsIndicator = true
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        for (title, action) in [("Export Content PDF…", #selector(exportContent)), ("Export Cover PDF…", #selector(exportCover))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        item.menu = menu
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for (index, item) in menu.items.enumerated() { item.isEnabled = !book.jobs.exporting && book.jobs.canExport(cover: index == 1) }
    }

    /// The items' symbols: lighter than the toolbar makes them by itself, and all of one size.
    private static func symbol(_ name: String, _ label: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: label)?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular, scale: .medium))
    }

    /// The zoom group: zoom out, the fit-or-percentage middle, zoom in. The middle returns to fit and, while
    /// the canvas is zoomed, shows the percentage — monospaced digits, so the group does not shift under it.
    private func makeZoomItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: IDs.zoom)
        item.label = "Zoom"
        item.paletteLabel = "Zoom"
        item.toolTip = "Zoom the book"
        zoomControl.segmentCount = 3
        zoomControl.segmentStyle = .texturedRounded
        zoomControl.trackingMode = .momentary
        zoomControl.setImage(
            Self.symbol("minus", "Zoom Out"), forSegment: 0)
        zoomControl.setImage(
            Self.symbol("plus", "Zoom In"), forSegment: 2)
        zoomControl.setImage(Self.zoomLabel("Fit", accent: false), forSegment: 1)
        zoomControl.setWidth(58, forSegment: 1)
        zoomControl.setToolTip("Zoom Out (⌘−)", forSegment: 0)
        zoomControl.setToolTip("Return to Fit (⌘9)", forSegment: 1)
        zoomControl.setToolTip("Zoom In (⌘+)", forSegment: 2)
        zoomControl.target = self
        zoomControl.action = #selector(zoomSegmentClicked(_:))
        item.view = zoomControl
        return item
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        identifiers(isRail: false)
    }
    private func identifiers(isRail: Bool) -> [NSToolbarItem.Identifier] {
        (isRail ? [IDs.sidebarDivider, IDs.sidebar] : [IDs.sidebar, IDs.sidebarDivider])
            + [.flexibleSpace, IDs.undo, IDs.redo, IDs.zoom, IDs.export, .space, IDs.focus, IDs.inspector]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case IDs.sidebar: return sidebarItem
        case IDs.sidebarDivider: return sidebarDivider
        case IDs.undo: return undoItem
        case IDs.redo: return redoItem
        case IDs.zoom: return zoomItem
        case IDs.export: return exportItem
        case IDs.focus: return focusItem
        case IDs.inspector: return inspectorItem
        default: return nil
        }
    }

    // MARK: - Actions

    @objc func toggleSidebar() { book.sidebar.toggle() }
    @objc func toggleInspector() { book.inspector.toggle() }
    @objc func toggleFocusMode() { book.toggleFocusMode() }
    /// Exports the content PDF, or cancels the export in flight.
    @objc func exportClicked() {
        if book.jobs.exporting { book.jobs.cancelExport() } else { book.jobs.export(cover: false) }
    }
    @objc func exportContent() { book.jobs.export(cover: false) }
    @objc func exportCover() { book.jobs.export(cover: true) }
    private var openMenu: NSMenu?

    /// For checks and captures: pops up a toolbar button's menu (`sidebar`, `inspector`, `export`) and
    /// returns the anchor's rect in window coordinates; nil when the item has no view to anchor on.
    func popUpMenu(_ id: String) -> NSRect? {
        let menu: NSMenu?, anchor: NSView?
        switch id {
        case "sidebar": menu = (sidebarItem as? NSMenuToolbarItem)?.menu; anchor = toolbarView(tipPrefix: "Sidebar")
        case "inspector": menu = (inspectorItem as? NSMenuToolbarItem)?.menu; anchor = toolbarView(tipPrefix: "Inspector")
        case "export": menu = exportItem.menu; anchor = toolbarView(tipPrefix: "Export")
        default: return nil
        }
        guard let menu, let anchor else { return nil }
        openMenu = menu
        let rect = anchor.convert(anchor.bounds, to: nil)
        // The menu's tracking loop holds the main thread, so it closes itself after a moment.
        let closer = Timer(timeInterval: 3.5, repeats: false) { _ in menu.cancelTracking() }
        RunLoop.main.add(closer, forMode: .common)
        DispatchQueue.main.async { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor) }
        return rect
    }

    func dismissMenu() { openMenu?.cancelTracking(); openMenu = nil }

    /// A toolbar menu's item titles, for checks (the export menu's content and cover items).
    func menuTitles(_ id: String) -> [String]? {
        switch id {
        case "sidebar": return (sidebarItem as? NSMenuToolbarItem)?.menu.items.map(\.title)
        case "inspector": return (inspectorItem as? NSMenuToolbarItem)?.menu.items.map(\.title)
        case "export": return exportItem.menu.items.map(\.title)
        default: return nil
        }
    }

    /// The toolbar's own view for an item, found by its tooltip (a menu toolbar item has no view of its own to ask).
    private func toolbarView(tipPrefix: String) -> NSView? {
        func search(_ view: NSView) -> NSView? {
            if let tip = view.toolTip, tip.hasPrefix(tipPrefix) { return view }
            for sub in view.subviews { if let found = search(sub) { return found } }
            return nil
        }
        return book.window.contentView?.superview.flatMap(search)
    }
    /// View ▸ Actual Size: sheets at their physical print size on this display.
    @objc func zoomActualSize() {
        if book.zoomsPresentation(.zoomFit) { return }
        book.canvas.zoomToActualSize()
        book.settleEditorZoom()
        book.placeBrowser()
        refreshState()
    }
    /// The book's own history, the same step the sidebar's buttons and ⌘Z perform.
    @objc func undoEdit() { book.sidebar.perform("undo", sheet: book.requested) }
    @objc func redoEdit() { book.sidebar.perform("redo", sheet: book.requested) }
    /// The View menu's zoom steps, one factor of the canvas's magnification each.
    @objc func zoomIn() { if !book.zoomsPresentation(.zoomIn) { zoomCanvas(by: 1.2) } }
    @objc func zoomOut() { if !book.zoomsPresentation(.zoomOut) { zoomCanvas(by: 1 / 1.2) } }

    @objc private func zoomSegmentClicked(_ control: NSSegmentedControl) {
        switch control.selectedSegment {
        case 0: zoomOut()
        case 1: book.resetZoomToFit()
        case 2: zoomIn()
        default: break
        }
    }

    /// One zoom step anchored at the centre of what the canvas shows, like the pinch the scroll view owns.
    private func zoomCanvas(by factor: CGFloat) {
        let clip = book.canvas.contentView
        let centre = clip.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.midY), to: nil)
        book.canvas.magnify(by: factor - 1, atWindowPoint: centre)
        book.settleEditorZoom()
        book.placeBrowser()
        refreshState()
    }

    // MARK: - State

    /// An edit queued or in flight is not a step the history items may take.
    private var editInFlight: Bool { book.sidebar.busy || book.inspector.busy || !book.acceptsEdits }
    /// The history the undo and redo items may step through, matching the sidebar's own buttons.
    private var canUndo: Bool { !editInFlight && (book.editing?.canUndo ?? book.sidebar.state?.canUndo ?? false) }
    private var canRedo: Bool { !editInFlight && (book.editing?.canRedo ?? book.sidebar.state?.canRedo ?? false) }

    /// The export button exports the content PDF, or cancels the export in flight.
    private var canExport: Bool { book.jobs.exporting || book.jobs.canExport(cover: false) }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier {
        case IDs.undo: return canUndo
        case IDs.redo: return canRedo
        case IDs.export: return canExport
        default: return true
        }
    }

    /// Recomputes everything the toolbar shows about the book: the history items' availability and tooltips,
    /// the zoom group's label and limits, and the panels' tooltips. Every report ends here, and the status
    /// bar's poll calls it while work runs.
    func refreshState() {
        undoItem.isEnabled = canUndo
        undoItem.toolTip = canUndo ? "Undo (⌘Z)" : "Nothing to Undo"
        redoItem.isEnabled = canRedo
        redoItem.toolTip = canRedo ? "Redo (⇧⌘Z)" : "Nothing to Redo"

        let canvas = book.canvas
        let zoom = canvas.magnification
        let fitted = canvas.isFitted
        let label = fitted ? "Fit" : "\(Int((canvas.printZoom * 100).rounded()))%"
        let canOut = zoom > canvas.minMagnification + 0.001
        let canIn = zoom < canvas.maxMagnification - 0.001
        if label != zoomText || fitted != zoomFitted {
            zoomText = label
            zoomFitted = fitted
            zoomControl.setImage(Self.zoomLabel(label, accent: !fitted), forSegment: 1)
        }
        zoomControl.setEnabled(canOut, forSegment: 0)
        zoomControl.setEnabled(canIn, forSegment: 2)
        // Mirror toolbar state onto the shared observable chrome model.
        let chrome = book.chrome
        chrome.canUndo = canUndo
        chrome.canRedo = canRedo
        chrome.zoomLabel = label
        chrome.isZoomFitted = fitted
        chrome.canZoomOut = canOut
        chrome.canZoomIn = canIn
        chrome.isExporting = book.jobs.exporting
        chrome.canExportContent = !book.jobs.exporting && book.jobs.canExport(cover: false)
        chrome.canExportCover = !book.jobs.exporting && book.jobs.canExport(cover: true)
        // The fit label stays enabled even while fitted: a disabled segment greys it out like a disabled control,
        // and the middle label is plain state text that returns to fit whenever it is clicked.
        zoomControl.setEnabled(true, forSegment: 1)
        var tip = fitted ? "The book fits the view" : "Return to Fit (⌘9)"
        if canvas.sheetWidthMM != nil {
            tip += "\n100% is the printed size on this display"
            if canvas.displayScale.approximate {
                tip += " (approximate: the display reports no size, so 72 points per inch is assumed)"
            }
        } else {
            tip += "\nPercentages are relative to Fit until the book's print size is known"
        }
        zoomControl.setToolTip(tip, forSegment: 1)

        let jobs = book.jobs
        let exporting = jobs.exporting
        if exporting != showsExporting {
            showsExporting = exporting
            exportItem.image = exporting ? Self.symbol("xmark", "Cancel Export") : Self.symbol("square.and.arrow.up", "Export PDF")
        }
        exportItem.isEnabled = canExport
        exportItem.toolTip = exporting ? "Export: cancel" : "Export PDF (⌘E)"

        let focused = book.isFocusMode
        focusItem.image = Self.symbol(focused ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", "Focus Mode")
        focusItem.toolTip = focused ? "Leave Focus Mode (⌥⌘0)" : "Focus Mode (⌥⌘0)"

        placeSidebarItem()
        sidebarItem.toolTip = "Sidebar: \(book.sidebar.mode.title) (⌃⌘S)"
        inspectorItem.toolTip = "Inspector: \(book.inspector.mode.title) (⌃⌘I)"
    }

    /// The sidebar's button is above it, or beside it while it is a rail, which only the window's own buttons fit over.
    /// It stays there when the rail is hidden: the toolbar keeps the width of a rail for what is above a hidden sidebar.
    private func placeSidebarItem() {
        let isRail = book.sidebar.isRail, wanted = identifiers(isRail: isRail)
        guard toolbar.itemIdentifiers != wanted else { return }
        // Beside the sidebar it comes before the book's name.
        sidebarItem.isNavigational = isRail
        // All at once and without an animation: a button that moves by itself leaves its neighbours where they were.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            toolbar.itemIdentifiers = wanted
        }
    }

    /// The toolbar's state for the test control: each item with its availability and tooltip, and the zoom
    /// group's middle label.
    var testState: [[String: Any]] {
        func entry(_ id: String, _ item: NSToolbarItem, extra: [String: Any] = [:]) -> [String: Any] {
            var value: [String: Any] = ["id": id, "label": item.label, "enabled": item.isEnabled, "visible": item.isVisible,
                                        "tip": item.toolTip ?? ""]
            for (key, any) in extra { value[key] = any }
            return value
        }
        return [
            entry("sidebar", sidebarItem),
            entry("undo", undoItem),
            entry("redo", redoItem),
            entry("zoom", zoomItem, extra: ["value": zoomText, "fitted": zoomFitted,
                                            "approximate": book.canvas.displayScale.approximate,
                                            "tip1": zoomControl.toolTip(forSegment: 1) ?? "",
                                            "outEnabled": zoomControl.isEnabled(forSegment: 0),
                                            "inEnabled": zoomControl.isEnabled(forSegment: 2),
                                            "fitEnabled": zoomControl.isEnabled(forSegment: 1)]),
            entry("export", exportItem, extra: ["exporting": book.jobs.exporting, "arrow": exportItem.showsIndicator,
                                                "buttonEnabled": exportItem.isEnabled]),
            entry("focus", focusItem, extra: ["on": book.isFocusMode]),
            entry("inspector", inspectorItem),
        ]
    }

    private var zoomText = "Fit"
    private var showsExporting = false
    private var zoomFitted = true

    /// The middle segment's label as an image, so the percentage can wear the accent colour: a segmented
    /// control draws its text labels in one colour. Drawn lazily, at the colours the appearance has when it
    /// draws.
    private static func zoomLabel(_ text: String, accent: Bool) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let size = (text as NSString).size(withAttributes: [.font: font])
        let image = NSImage(size: NSSize(width: ceil(size.width), height: ceil(size.height)), flipped: false) { rect in
            let color: NSColor = accent ? .controlAccentColor : .labelColor
            (text as NSString).draw(at: .zero, withAttributes: [.font: font, .foregroundColor: color])
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = text
        return image
    }

    /// The zoom group's rect in window coordinates, so a capture can crop the toolbar's leading group.
    var zoomRect: NSRect { zoomControl.convert(zoomControl.bounds, to: nil) }
}

extension BookWindowController {
    /// Everything the toolbar and the status bar show about the book, recomputed: every report ends here,
    /// a panel's mode change ends here, and everything they are read from calls `chromeChanged` when it is set, so
    /// the two follow handoffs and quiet ends without each having to be named.
    func refreshChrome() {
        endFocusIfBroken()
        windowToolbar.refreshState()
        statusBar.refreshState(from: self)
        sync?.lookAtWork()
        jobs.checkIfQuiet()
        emptyBook.isEnabled = acceptsEdits
    }

    /// Something the bars show was set. They are read again once, after everything that changes with it.
    func chromeChanged() {
        guard !chromeDue else { return }
        chromeDue = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.chromeDue = false
            // Not before the window has its bars, nor once it is gone.
            if self.statusBar.superview != nil { self.refreshChrome() }
        }
    }
}
