import AppKit

/// The book window's toolbar: a unified title bar carrying the panels' toggles, the book's history and its
/// zoom — the row of buttons the content view used to hold above the split view, become a real `NSToolbar`.
///
/// The leading group sits over the canvas, framed by tracking separators that follow the sidebar's and the
/// inspector's dividers the way Finder and Mail align theirs: the sidebar's toggle leads over the sidebar
/// itself, and the assets and inspector toggles trail over their panes. Undo and redo validate against the
/// history state the sidebar's own buttons show, and the zoom group steps the canvas's magnification with
/// the middle segment returning to fit (⌘9; ⌘0 is Actual Size). The zoom reads relative to print size: 100% is
/// a sheet at its physical size on the current display. The panel buttons toggle on a click and open their
/// Expanded / Compact / Hidden menu on a long press; Export PDF and Focus Mode sit before the assets button.
@MainActor
final class WindowToolbar: NSObject, NSToolbarDelegate, NSToolbarItemValidation {
    /// The toolbar's items, by identifier.
    private enum IDs {
        static let sidebar = NSToolbarItem.Identifier("imageflow.sidebar")
        static let sidebarDivider = NSToolbarItem.Identifier("imageflow.sidebar-divider")
        static let undo = NSToolbarItem.Identifier("imageflow.undo")
        static let redo = NSToolbarItem.Identifier("imageflow.redo")
        static let zoom = NSToolbarItem.Identifier("imageflow.zoom")
        static let export = NSToolbarItem.Identifier("imageflow.export")
        static let focus = NSToolbarItem.Identifier("imageflow.focus")
        static let assets = NSToolbarItem.Identifier("imageflow.assets")
        static let inspectorDivider = NSToolbarItem.Identifier("imageflow.inspector-divider")
        static let inspector = NSToolbarItem.Identifier("imageflow.inspector")
    }

    private unowned let book: BookWindowController
    private let toolbar = NSToolbar(identifier: "imageflow.book")
    /// The separators that follow the split view's dividers: the sidebar's (divider 0) and the inspector's (1).
    private let sidebarDivider, inspectorDivider: NSTrackingSeparatorToolbarItem
    private var sidebarItem: NSToolbarItem!
    private var undoItem: NSToolbarItem!
    private var redoItem: NSToolbarItem!
    private var zoomItem: NSToolbarItem!
    private var assetsItem: NSToolbarItem!
    private var inspectorItem: NSToolbarItem!
    private var exportItem: NSToolbarItem!
    private var focusItem: NSToolbarItem!
    private let exportButton = NSButton()
    private let exportArrow = NSButton()
    private let exportSpinner = NSProgressIndicator()
    private let exportView = NSStackView()
    private var knownCover = false
    /// The zoom group as one segment control: zoom out, the fit-or-percentage middle, zoom in.
    private let zoomControl = NSSegmentedControl()

    init(book: BookWindowController) {
        self.book = book
        let split = book.sidebar.split.splitView
        sidebarDivider = NSTrackingSeparatorToolbarItem(identifier: IDs.sidebarDivider, splitView: split, dividerIndex: 0)
        inspectorDivider = NSTrackingSeparatorToolbarItem(identifier: IDs.inspectorDivider, splitView: split, dividerIndex: 1)
        super.init()
        sidebarItem = panelItem(IDs.sidebar, label: "Sidebar", symbol: "sidebar.leading", fallback: "sidebar.left",
                                action: #selector(toggleSidebar),
                                menu: PanelPreferences.modeMenu("Sidebar", target: book.sidebar,
                                                                action: #selector(SidebarController.chooseMode(_:)), compactKey: "s"))
        undoItem = buttonItem(IDs.undo, label: "Undo", symbol: "arrow.uturn.backward",
                              fallback: "arrow.uturn.left", action: #selector(undoEdit))
        redoItem = buttonItem(IDs.redo, label: "Redo", symbol: "arrow.uturn.forward",
                              fallback: "arrow.uturn.right", action: #selector(redoEdit))
        assetsItem = panelItem(IDs.assets, label: "Assets", symbol: "rectangle.bottomthird.inset.filled", fallback: "rectangle.split.3x1",
                               action: #selector(toggleAssets),
                               menu: PanelPreferences.modeMenu("Assets", target: book,
                                                               action: #selector(BookWindowController.chooseAssetsMode(_:)), compactKey: "a"))
        inspectorItem = panelItem(IDs.inspector, label: "Inspector", symbol: "sidebar.trailing", fallback: "sidebar.right",
                                  action: #selector(toggleInspector),
                                  menu: PanelPreferences.modeMenu("Inspector", target: book.inspector,
                                                                  action: #selector(InspectorController.chooseMode(_:)), compactKey: "i"))
        focusItem = buttonItem(IDs.focus, label: "Focus Mode", symbol: "arrow.up.left.and.arrow.down.right",
                               fallback: "viewfinder", action: #selector(toggleFocusMode))
        exportItem = makeExportItem()
        zoomItem = makeZoomItem()
        toolbar.delegate = self
        // Icons only, like Finder and Mail: labels would make the band twice as tall as the editor needs.
        toolbar.displayMode = .iconOnly
        refreshState()
    }

    /// Puts the toolbar on the window as a unified title bar. Only a document's window shows its title there (`BookDocument`).
    func attach(to window: NSWindow) {
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
    }

    /// A bordered toolbar button with an SF Symbol, in the unified toolbar's own style.
    private func buttonItem(_ identifier: NSToolbarItem.Identifier, label: String, symbol: String,
                            fallback: String, action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.paletteLabel = label
        item.isBordered = true
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            ?? NSImage(systemSymbolName: fallback, accessibilityDescription: label)!
        item.target = self
        item.action = action
        return item
    }

    /// A panel's button: a click toggles the panel, a long press opens its modes.
    private func panelItem(_ identifier: NSToolbarItem.Identifier, label: String, symbol: String, fallback: String,
                           action: Selector, menu: NSMenu) -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.paletteLabel = label
        item.isBordered = true
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            ?? NSImage(systemSymbolName: fallback, accessibilityDescription: label)!
        item.target = self
        item.action = action
        // On a long press, as the system's own; the View menu has the same one. An arrow would not fit over a narrow sidebar.
        item.menu = menu
        item.showsIndicator = false
        return item
    }

    /// Export PDF: one button that exports what the book view shows, cancels while exporting (the spinner
    /// replaces the icon), and — for a book with a cover — an arrow with the content and cover PDFs.
    private func makeExportItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: IDs.export)
        item.label = "Export PDF"
        item.paletteLabel = "Export PDF"
        item.isBordered = true
        exportButton.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Export PDF")
        exportButton.imagePosition = .imageOnly
        exportButton.isBordered = false
        exportButton.target = self
        exportButton.action = #selector(exportClicked)
        exportButton.translatesAutoresizingMaskIntoConstraints = false
        exportSpinner.style = .spinning
        exportSpinner.controlSize = .small
        exportSpinner.isDisplayedWhenStopped = false
        exportSpinner.translatesAutoresizingMaskIntoConstraints = false
        exportButton.addSubview(exportSpinner)
        exportArrow.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Export options")?
            .withSymbolConfiguration(.init(pointSize: 8, weight: .semibold))
        exportArrow.imagePosition = .imageOnly
        exportArrow.isBordered = false
        exportArrow.target = self
        exportArrow.action = #selector(exportArrowClicked)
        exportArrow.toolTip = "Export options"
        exportArrow.translatesAutoresizingMaskIntoConstraints = false
        exportArrow.isHidden = false
        exportView.orientation = .horizontal
        exportView.alignment = .centerY
        exportView.spacing = 0
        exportView.addArrangedSubview(exportButton)
        exportView.addArrangedSubview(exportArrow)
        NSLayoutConstraint.activate([
            exportButton.widthAnchor.constraint(equalToConstant: 34),
            exportButton.heightAnchor.constraint(equalToConstant: 28),
            exportArrow.widthAnchor.constraint(equalToConstant: 16),
            exportArrow.heightAnchor.constraint(equalToConstant: 22),
            exportSpinner.centerXAnchor.constraint(equalTo: exportButton.centerXAnchor),
            exportSpinner.centerYAnchor.constraint(equalTo: exportButton.centerYAnchor),
        ])
        item.view = exportView
        return item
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
            NSImage(systemSymbolName: "minus", accessibilityDescription: "Zoom Out"), forSegment: 0)
        zoomControl.setImage(
            NSImage(systemSymbolName: "plus", accessibilityDescription: "Zoom In"), forSegment: 2)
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
        (isRail ? [IDs.sidebarDivider, IDs.sidebar, .space] : [IDs.sidebar, IDs.sidebarDivider]) + [IDs.undo, IDs.redo, IDs.zoom, .flexibleSpace,
            IDs.export, IDs.focus, IDs.assets, IDs.inspectorDivider, .flexibleSpace, IDs.inspector]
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
        case IDs.assets: return assetsItem
        case IDs.inspectorDivider: return inspectorDivider
        case IDs.inspector: return inspectorItem
        default: return nil
        }
    }

    // MARK: - Actions

    @objc func toggleSidebar() { book.sidebar.toggle() }
    @objc func toggleAssets() { book.toggleAssetStrip() }
    @objc func toggleInspector() { book.inspector.toggle() }
    @objc func toggleFocusMode() { book.toggleFocusMode() }
    /// Exports the content PDF, or cancels the export in flight.
    @objc func exportClicked() {
        if book.jobs.exporting { book.jobs.cancelExport() } else { book.jobs.export(cover: false) }
    }
    @objc func exportContent() { book.jobs.export(cover: false) }
    @objc func exportCover() { book.jobs.export(cover: true) }
    @objc private func exportArrowClicked() {
        let menu = makeExportMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: exportArrow.bounds.height + 2), in: exportArrow)
    }

    private func makeExportMenu() -> NSMenu {
        let menu = NSMenu()
        let content = menu.addItem(withTitle: "Export Content PDF…", action: #selector(exportContent), keyEquivalent: "")
        let cover = menu.addItem(withTitle: "Export Cover PDF…", action: #selector(exportCover), keyEquivalent: "")
        content.target = self
        cover.target = self
        content.isEnabled = book.jobs.canExport(cover: false)
        cover.isEnabled = book.jobs.canExport(cover: true)
        return menu
    }

    private var openMenu: NSMenu?

    /// For checks and captures: pops up a toolbar button's menu (`sidebar`, `assets`, `inspector`, `export`) and
    /// returns the anchor's rect in window coordinates; nil when the item has no view to anchor on.
    func popUpMenu(_ id: String) -> NSRect? {
        let menu: NSMenu?, anchor: NSView?
        switch id {
        case "sidebar": menu = (sidebarItem as? NSMenuToolbarItem)?.menu; anchor = toolbarView(tipPrefix: "Sidebar")
        case "assets": menu = (assetsItem as? NSMenuToolbarItem)?.menu; anchor = toolbarView(tipPrefix: "Assets")
        case "inspector": menu = (inspectorItem as? NSMenuToolbarItem)?.menu; anchor = toolbarView(tipPrefix: "Inspector")
        case "export": menu = makeExportMenu(); anchor = exportArrow.isHidden ? exportButton : exportArrow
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
        case "assets": return (assetsItem as? NSMenuToolbarItem)?.menu.items.map(\.title)
        case "inspector": return (inspectorItem as? NSMenuToolbarItem)?.menu.items.map(\.title)
        case "export": return makeExportMenu().items.map(\.title)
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

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier {
        case IDs.undo: return canUndo
        case IDs.redo: return canRedo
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
        if label != zoomText || fitted != zoomFitted {
            zoomText = label
            zoomFitted = fitted
            zoomControl.setImage(Self.zoomLabel(label, accent: !fitted), forSegment: 1)
        }
        zoomControl.setEnabled(zoom > canvas.minMagnification + 0.001, forSegment: 0)
        zoomControl.setEnabled(zoom < canvas.maxMagnification - 0.001, forSegment: 2)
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
        exportButton.image = exporting ? nil : NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Export PDF")
        if exporting { exportSpinner.startAnimation(nil) } else { exportSpinner.stopAnimation(nil) }
        let hasCover = jobs.info?.hasCover == true
        // The menu arrow is always visible, like Electron's export ▾ menu; its items disable while exporting or
        // when the book cannot export. The button itself exports the content PDF, or cancels the export in flight.
        exportArrow.isHidden = false
        exportButton.isEnabled = exporting || jobs.canExport(cover: false)
        exportArrow.isEnabled = !exporting && jobs.canExport(cover: false)
        exportArrow.toolTip = hasCover ? "Export options: content or cover PDF" : "Export options"
        exportButton.toolTip = exporting ? "Cancel export" : "Export PDF (⌘E)"
        knownCover = hasCover

        let focused = book.isFocusMode
        focusItem.image = NSImage(systemSymbolName: focused ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                  accessibilityDescription: "Focus Mode")
        focusItem.toolTip = focused ? "Leave Focus Mode (⌥⌘0)" : "Focus Mode (⌥⌘0)"

        placeSidebarItem()
        sidebarItem.toolTip = "Sidebar: \(book.sidebar.mode.title) (⌃⌘S)"
        assetsItem.toolTip = "Assets: \(book.assetsMode.title) (⌃⌘A)"
        inspectorItem.toolTip = "Inspector: \(book.inspector.mode.title) (⌃⌘I)"
    }
    /// The sidebar's button is above it, or beside it while it is a rail, which only the window's own buttons fit over.
    /// It stays there when the rail is hidden: the toolbar keeps the width of a rail for what is above a hidden sidebar.
    private func placeSidebarItem() {
        let wanted = identifiers(isRail: book.sidebar.isRail)
        guard toolbar.itemIdentifiers != wanted else { return }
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
            entry("export", exportItem, extra: ["exporting": book.jobs.exporting, "arrow": !exportArrow.isHidden,
                                                "buttonEnabled": exportButton.isEnabled]),
            entry("focus", focusItem, extra: ["on": book.isFocusMode]),
            entry("assets", assetsItem),
            entry("inspector", inspectorItem),
        ]
    }

    private var zoomText = "Fit"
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
