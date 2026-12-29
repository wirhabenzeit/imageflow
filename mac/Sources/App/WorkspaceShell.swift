import AppKit
import ImageFlowMacViews
import ImageFlowUI
import QuartzCore

/// How the sidebar, the assets and the Inspector open, close and change their mode: alike, with the time and curve that the system's
/// own Inspector takes. Nothing moves in a window that nobody sees, with Reduce Motion, or in the checks, which read the
/// layout right after a change.
@MainActor
enum PanelMotion {
    static let duration: TimeInterval = 0.25

    static func isOn(in window: NSWindow?) -> Bool {
        window?.occlusionState.contains(.visible) == true && !BookJobs.automated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

/// One side pane ("sidebar" or "inspector") backed directly by an AppKit `NSSplitViewItem` and coordinated with
/// `PanelPreferences`, `BookWorkspace` (its mode) and `BookChromeState`.
@MainActor
final class SidePane {
    let widths: ClosedRange<CGFloat>
    private let name: String
    private let isLeading: Bool
    private let chrome: BookChromeState
    private weak var contentView: NSView?
    weak var splitItem: NSSplitViewItem?
    weak var splitView: NSSplitView?

    /// The workspace has it, for all that show or ask for it.
    private(set) var mode: PanelMode {
        get { chrome[keyPath: modeOfPane] }
        set { chrome.set(modeOfPane, newValue) }
    }
    private var modeOfPane: ReferenceWritableKeyPath<BookChromeState, PanelMode> { isLeading ? \.sidebarMode : \.inspectorMode }
    private var lastVisibleMode = PanelMode.expanded
    private(set) var savedWidth: CGFloat
    /// True while a programmatic mode/visibility change (including its animation) is in flight,
    /// so intermediate split-view resize notifications never overwrite the target mode or saved width.
    private(set) var isSetting = false
    private var transitionGeneration = 0
    /// The width of the column while it slides from one mode to another.
    private var slide: NSLayoutConstraint?

    var willChange: ((PanelMode) -> Void)?
    var onMode: ((PanelMode) -> Void)?
    /// Whether the window's panels are as the user wants them, and not as Focus Mode has them.
    var persists: () -> Bool = { true }
    var onSettled: (() -> Void)?

    init(_ name: String, in chrome: BookChromeState, content: NSView, isLeading: Bool, widths: ClosedRange<CGFloat>, usual: CGFloat) {
        self.name = name
        self.chrome = chrome
        self.contentView = content
        self.isLeading = isLeading
        self.widths = widths
        let initialWidth = PanelPreferences.size(name).map { min(max($0, widths.lowerBound), widths.upperBound) } ?? usual
        savedWidth = initialWidth
        syncChrome()
    }

    var width: CGFloat { contentView?.frame.width ?? (mode == .compact ? PanelMode.compactExtent : savedWidth) }
    var occupiedWidth: CGFloat { mode == .hidden ? 0 : width }
    var isShown: Bool { mode != .hidden }
    var isRail: Bool { (isShown ? mode : lastVisibleMode) == .compact }

    func restore() {
        set(PanelPreferences.mode(name) ?? mode, animated: false)
    }

    func toggle() {
        set(mode == .hidden ? lastVisibleMode : .hidden, animated: true)
    }

    func set(_ next: PanelMode, animated: Bool = false) {
        transitionGeneration &+= 1
        let generation = transitionGeneration
        willChange?(next)
        isSetting = true
        let isOther = mode != next
        if next != .hidden { lastVisibleMode = next }
        mode = next
        PanelPreferences.save(name, mode: next, size: savedWidth, persists: persists())
        syncChrome()

        let allowAnimation = animated && PanelMotion.isOn(in: contentView?.window)
        applyToSplitView(next, animated: allowAnimation, generation: generation)

        if isOther { onMode?(next) }
        if !allowAnimation {
            isSetting = false
            onSettled?()
        }
    }

    /// Applies thickness bounds, collapse state, and target divider position directly to the owned `NSSplitViewItem`.
    private func applyToSplitView(_ next: PanelMode, animated: Bool, generation: Int) {
        guard let item = splitItem else { return }
        // A slide on its way ends where it is.
        let column = item.viewController.view, from = column.frame.width
        slide?.isActive = false
        slide = nil

        let settle: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.slide?.isActive = false
            self.slide = nil
            if next == .hidden { return item.isCollapsed = true }
            let limits = next == .compact ? PanelMode.compactExtent...PanelMode.compactExtent : self.widths
            (item.minimumThickness, item.maximumThickness) = (limits.lowerBound, limits.upperBound)
            if item.isCollapsed { item.isCollapsed = false }
            self.placeDivider(width: next == .compact ? PanelMode.compactExtent : self.savedWidth)
        }
        guard animated else { return settle() }

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = PanelMotion.duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            if next == .hidden {
                item.animator().isCollapsed = true
            } else if item.isCollapsed {
                // Its width is that of the new mode from the start, and AppKit slides it in as a whole.
                let width = next == .compact ? PanelMode.compactExtent : savedWidth
                (item.minimumThickness, item.maximumThickness) = (width, width)
                item.animator().isCollapsed = false
            } else {
                // The limits of the new mode would hold at once, and the pane jump to them: until it is there it may have every width between.
                let to = next == .compact ? PanelMode.compactExtent : savedWidth
                (item.minimumThickness, item.maximumThickness) = (min(from, to), max(from, to))
                let width = column.widthAnchor.constraint(equalToConstant: from)
                width.priority = NSLayoutConstraint.Priority(999)
                width.isActive = true
                slide = width
                width.animator().constant = to
            }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.transitionGeneration == generation else { return }
                settle()
                self.isSetting = false
                self.onSettled?()
            }
        })
    }

    func placeDivider(width: CGFloat) {
        guard let splitView, splitView.arrangedSubviews.count > 1 else { return }
        let dividerIndex = isLeading ? 0 : splitView.arrangedSubviews.count - 2
        let position = isLeading ? width : splitView.bounds.width - width - splitView.dividerThickness
        guard position.isFinite, position >= 0 else { return }
        splitView.setPosition(position, ofDividerAt: dividerIndex)
        // The divider beside a sidebar or an Inspector may take no room, whatever thickness the split view gives: the pane would be wider each time it opens.
        splitView.layoutSubtreeIfNeeded()
        guard !isLeading, let actual = splitView.arrangedSubviews.last?.frame.width, abs(actual - width) > 0.1, abs(actual - width) <= splitView.dividerThickness + 0.1 else { return }
        splitView.setPosition(position + actual - width, ofDividerAt: dividerIndex)
    }

    /// Follows a user-driven edge-collapse or reopen of the underlying split-view item.
    func followSystemCollapse(collapsed: Bool) {
        guard !isSetting, collapsed != (mode == .hidden) else { return }
        let next = collapsed ? PanelMode.hidden : lastVisibleMode
        willChange?(next)
        if next != .hidden { lastVisibleMode = next }
        mode = next
        PanelPreferences.save(name, mode: next, size: savedWidth, persists: persists())
        syncChrome()
        onMode?(next)
        onSettled?()
    }

    /// Persists the current expanded width after an explicit divider drag (never on window resize).
    func noteWidth(_ current: CGFloat? = nil) {
        guard !isSetting, mode == .expanded else { return }
        let current = current ?? width
        guard widths.contains(current.rounded()), abs(current - savedWidth) > 0.5 else { return }
        savedWidth = current
        syncChrome()
        PanelPreferences.save(name, mode: mode, size: current, persists: persists())
    }

    private func syncChrome() {
        if isLeading {
            chrome.set(\.sidebarLastVisibleMode, lastVisibleMode)
            chrome.set(\.sidebarSavedWidth, savedWidth)
        } else {
            chrome.set(\.inspectorLastVisibleMode, lastVisibleMode)
            chrome.set(\.inspectorSavedWidth, savedWidth)
        }
    }
}

extension BookChromeState {
    /// The bars are read anew with everything that may have changed them: only what did is to draw them again.
    fileprivate func set<Value: Equatable>(_ property: ReferenceWritableKeyPath<BookChromeState, Value>, _ value: Value) {
        if self[keyPath: property] != value { self[keyPath: property] = value }
    }
}

/// Native macOS AppKit workspace shell: full-height sidebar `NSSplitViewController` paired with an inner
/// canvas + trailing inspector `NSSplitViewController` above the status bar, plus a native `NSToolbar` with
/// a separator that follows the sidebar's divider. Cross-platform iPadOS builds continue to use `BookWorkspaceView`.
@MainActor
final class WorkspaceShell: NSObject, NSToolbarDelegate, NSMenuItemValidation {
    static let minimumCanvasWidth: CGFloat = 400
    /// Above the canvas (250), so that a window that is resized takes from it and gives to it first; below what drags a divider and resizes a window (490, 500),
    /// or the panes could not be dragged and would keep the window from its least size.
    private static let paneHolding = NSLayoutConstraint.Priority(260)

    private enum ToolbarID {
        static let toolbar = NSToolbar.Identifier("imageflow.book.toolbar")
        static let sidebar = NSToolbarItem.Identifier("imageflow.sidebar")
        static let sidebarTracking = NSToolbarItem.Identifier("imageflow.sidebar.tracking")
        static let undo = NSToolbarItem.Identifier("imageflow.undo")
        static let redo = NSToolbarItem.Identifier("imageflow.redo")
        static let zoom = NSToolbarItem.Identifier("imageflow.zoom")
        static let presentation = NSToolbarItem.Identifier("imageflow.presentation")
        static let export = NSToolbarItem.Identifier("imageflow.export")
        static let focus = NSToolbarItem.Identifier("imageflow.focus")
        static let inspector = NSToolbarItem.Identifier("imageflow.inspector")
    }

    private unowned let book: BookWindowController
    let sidebar: SidePane
    let inspector: SidePane
    private let sidebarContent: NSView
    private let canvasContent: NSView
    private let inspectorContent: NSView
    private let statusBarContent: NSView

    private let outerSplit: ObservedSplitViewController
    private let innerSplit: ObservedSplitViewController
    private let sidebarItem: NSSplitViewItem
    private let inspectorItem: NSSplitViewItem
    private let toolbar = NSToolbar(identifier: ToolbarID.toolbar)

    private var sidebarToolbarItem: NSMenuToolbarItem?
    private var undoToolbarItem: NSToolbarItem?
    private var redoToolbarItem: NSToolbarItem?
    private var zoomToolbarItem: NSToolbarItem?
    private var zoomControl = ToolbarZoomControl()
    private var presentationToolbarItem: NSToolbarItem?
    private var exportToolbarItem: NSMenuToolbarItem?
    private var focusToolbarItem: NSToolbarItem?
    private var inspectorToolbarItem: NSMenuToolbarItem?

    var view: NSView { outerSplit.view }
    var onDrag: (() -> Void)?
    /// Tracks window size so split-view resizes caused by narrowing/widening the window do not
    /// overwrite the user's saved pane widths in `PanelPreferences`.
    private var lastWindowSize: NSSize = .zero
    private var isResizingWindow = false
    private var isAttaching = false

    init(book: BookWindowController, sidebar list: NSView, content: NSView, statusBar: NSView, inspector pane: NSView) {
        self.book = book
        self.sidebarContent = list
        self.canvasContent = content
        self.inspectorContent = pane
        self.statusBarContent = statusBar

        let chrome = book.chrome
        self.sidebar = SidePane("sidebar", in: chrome, content: list, isLeading: true, widths: 180...340, usual: 220)
        self.inspector = SidePane("inspector", in: chrome, content: pane, isLeading: false, widths: 240...360, usual: 280)

        let setupDrop: (FileDropView) -> Void = { [weak book] dropView in
            dropView.assets = { [weak book] in book?.assets }
            dropView.takesFiles = { [weak book] in book?.acceptsEdits == true }
            dropView.onDrop = { [weak book] files, mode in book?.importDropped(files, mode: mode) }
        }

        let sidebarVC = DropPaneViewController(content: list, width: self.sidebar.savedWidth, isBelowToolbar: true, setupDrop: setupDrop)
        let canvasVC = DropPaneViewController(content: content, width: Self.minimumCanvasWidth, setupDrop: setupDrop)
        let inspectorVC = DropPaneViewController(content: pane, width: self.inspector.savedWidth, setupDrop: setupDrop)
        let statusBarHost = FileDropView(frame: .zero)
        statusBar.translatesAutoresizingMaskIntoConstraints = true
        statusBar.autoresizingMask = [.width, .height]
        statusBar.frame = statusBarHost.bounds
        statusBarHost.addSubview(statusBar)
        setupDrop(statusBarHost)

        innerSplit = ObservedSplitViewController()
        let canvasSplitItem = NSSplitViewItem(viewController: canvasVC)
        canvasSplitItem.canCollapse = false
        canvasSplitItem.holdingPriority = .defaultLow
        canvasSplitItem.minimumThickness = Self.minimumCanvasWidth

        inspectorItem = NSSplitViewItem(inspectorWithViewController: inspectorVC)
        inspectorItem.canCollapse = true
        inspectorItem.holdingPriority = Self.paneHolding
        inspectorItem.minimumThickness = self.inspector.widths.lowerBound
        inspectorItem.maximumThickness = self.inspector.widths.upperBound
        inspectorItem.titlebarSeparatorStyle = .automatic

        innerSplit.addSplitViewItem(canvasSplitItem)
        innerSplit.addSplitViewItem(inspectorItem)

        let detailVC = DetailContainerViewController(contentController: innerSplit, statusBar: statusBarHost)

        outerSplit = ObservedSplitViewController()
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.allowsFullHeightLayout = true
        sidebarItem.canCollapse = true
        sidebarItem.holdingPriority = Self.paneHolding
        sidebarItem.minimumThickness = self.sidebar.widths.lowerBound
        sidebarItem.maximumThickness = self.sidebar.widths.upperBound
        sidebarItem.titlebarSeparatorStyle = .automatic

        let detailItem = NSSplitViewItem(viewController: detailVC)
        detailItem.canCollapse = false
        detailItem.holdingPriority = .defaultLow
        detailItem.minimumThickness = Self.minimumCanvasWidth

        outerSplit.addSplitViewItem(sidebarItem)
        outerSplit.addSplitViewItem(detailItem)

        super.init()

        for pane in [self.sidebar, self.inspector] { pane.persists = { [weak book] in book?.remembersPanels ?? false } }
        self.sidebar.splitItem = sidebarItem
        self.sidebar.splitView = outerSplit.splitView
        self.inspector.splitItem = inspectorItem
        self.inspector.splitView = innerSplit.splitView

        outerSplit.onResize = { [weak self] split in self?.handleSplitResize(split) }
        innerSplit.onResize = { [weak self] split in self?.handleSplitResize(split) }

        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false

        zoomControl.onOut = { [weak self] in self?.zoomOut() }
        zoomControl.onFit = { [weak book] in book?.resetZoomToFit() }
        zoomControl.onIn = { [weak self] in self?.zoomIn() }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    var minimumWidth: CGFloat {
        sidebar.widths.lowerBound + Self.minimumCanvasWidth + inspector.widths.lowerBound + 2
    }

    /// Attaches the native split-view hierarchy and toolbar to `window`, preserving `window`'s initial content size.
    func attach(to window: NSWindow) {
        isAttaching = true
        defer { isAttaching = false }
        wireChromeActions()
        let preservedSize = window.contentRect(forFrameRect: window.frame).size
        window.toolbarStyle = .unifiedCompact
        window.contentViewController = outerSplit
        window.toolbar = toolbar
        if preservedSize.width > 0 && preservedSize.height > 0 {
            window.setContentSize(preservedSize)
        }
        outerSplit.view.layoutSubtreeIfNeeded()
        sidebar.placeDivider(width: sidebar.savedWidth)
        inspector.placeDivider(width: inspector.savedWidth)
        outerSplit.view.layoutSubtreeIfNeeded()
        lastWindowSize = window.frame.size

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowWillStartLiveResize(_:)),
                           name: NSWindow.willStartLiveResizeNotification, object: window)
        center.addObserver(self, selector: #selector(windowDidEndLiveResize(_:)),
                           name: NSWindow.didEndLiveResizeNotification, object: window)
        center.addObserver(self, selector: #selector(windowDidResize(_:)),
                           name: NSWindow.didResizeNotification, object: window)

        for change in UndoRouting.changes { center.addObserver(self, selector: #selector(historyChanged), name: change, object: nil) }

        refreshState()
    }

    private func wireChromeActions() {
        let chrome = book.chrome
        chrome.onToggleSidebar = { [weak self] in self?.toggleSidebar() }
        chrome.onChooseSidebarMode = { [weak self] mode in self?.sidebar.set(mode, animated: true) }
        chrome.onToggleInspector = { [weak self] in self?.toggleInspector() }
        chrome.onChooseInspectorMode = { [weak self] mode in self?.inspector.set(mode, animated: true) }
        chrome.onUndo = { [weak self] in self?.undoEdit() }
        chrome.onRedo = { [weak self] in self?.redoEdit() }
        chrome.onZoomOut = { [weak self] in self?.zoomOut() }
        chrome.onZoomFit = { [weak book] in book?.resetZoomToFit() }
        chrome.onZoomIn = { [weak self] in self?.zoomIn() }
        chrome.onExportClick = { [weak self] in self?.exportClicked() }
        chrome.onExportContent = { [weak self] in self?.exportContent() }
        chrome.onExportCover = { [weak self] in self?.exportCover() }
        chrome.onExportProof = { [weak self] in self?.exportProof() }
        chrome.onPresent = { [weak book] in book?.togglePresentation() }
        chrome.onToggleFocusMode = { [weak self] in self?.toggleFocusMode() }
    }

    // MARK: - Split-view access & resize handling

    var sidebarSplit: NSSplitView? { outerSplit.splitView }
    var inspectorSplit: NSSplitView? { innerSplit.splitView }

    /// Full height of the sidebar column under the titlebar, for `panels.mjs`.
    var sidebarColumnHeight: CGFloat {
        guard sidebar.mode != .hidden else { return 0 }
        return outerSplit.splitView.arrangedSubviews.first?.frame.height ?? sidebarContent.frame.height
    }

    @objc private func windowWillStartLiveResize(_ notification: Notification) {
        isResizingWindow = true
    }

    @objc private func windowDidEndLiveResize(_ notification: Notification) {
        isResizingWindow = false
        if let window = notification.object as? NSWindow { lastWindowSize = window.frame.size }
    }

    @objc private func windowDidResize(_ notification: Notification) {
        if let window = notification.object as? NSWindow { lastWindowSize = window.frame.size }
    }

    private func handleSplitResize(_ split: NSSplitView) {
        guard !isAttaching else { return }
        let windowSize = split.window?.frame.size ?? .zero
        let windowResized = isResizingWindow
            || split.window?.inLiveResize == true
            || abs(windowSize.width - lastWindowSize.width) > 0.5
            || abs(windowSize.height - lastWindowSize.height) > 0.5
        if windowResized {
            lastWindowSize = windowSize
            onDrag?()
            return
        }

        if split === outerSplit.splitView {
            sidebar.followSystemCollapse(collapsed: sidebarItem.isCollapsed)
            if !sidebarItem.isCollapsed {
                sidebar.noteWidth(split.arrangedSubviews.first?.frame.width)
            }
        } else if split === innerSplit.splitView {
            inspector.followSystemCollapse(collapsed: inspectorItem.isCollapsed)
            if !inspectorItem.isCollapsed {
                inspector.noteWidth(split.arrangedSubviews.last?.frame.width)
            }
        }
        onDrag?()
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            // Over the sidebar the button is at its trailing edge.
            .flexibleSpace,
            ToolbarID.sidebar,
            ToolbarID.sidebarTracking,
            ToolbarID.undo,
            ToolbarID.redo,
            ToolbarID.zoom,
            .flexibleSpace,
            ToolbarID.presentation,
            ToolbarID.export,
            // At the window's trailing edge whether the Inspector shows or not: the toolbar goes across it.
            ToolbarID.focus,
            ToolbarID.inspector,
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case ToolbarID.sidebar:
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Sidebar"
            item.paletteLabel = "Sidebar"
            item.image = NSImage(systemSymbolName: "sidebar.leading", accessibilityDescription: "Sidebar")
            // The menu of modes is there on a long press.
            item.showsIndicator = false
            item.isBordered = true
            item.target = self
            item.action = #selector(toggleSidebar)
            // Before the title, where it is not over the sidebar.
            item.isNavigational = sidebar.mode == .compact
            item.menu = PanelPreferences.modeMenu("Sidebar", target: book.sidebar, action: #selector(SidebarController.chooseMode(_:)), compactKey: "s")
            sidebarToolbarItem = item
            return item

        case ToolbarID.sidebarTracking:
            return NSTrackingSeparatorToolbarItem(identifier: itemIdentifier, splitView: outerSplit.splitView, dividerIndex: 0)

        case ToolbarID.undo:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Undo"
            item.paletteLabel = "Undo"
            item.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: "Undo")
            item.isBordered = true
            item.target = self
            item.action = #selector(undoEdit)
            item.autovalidates = false
            undoToolbarItem = item
            return item

        case ToolbarID.redo:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Redo"
            item.paletteLabel = "Redo"
            item.image = NSImage(systemSymbolName: "arrow.uturn.forward", accessibilityDescription: "Redo")
            item.isBordered = true
            item.target = self
            item.action = #selector(redoEdit)
            item.autovalidates = false
            redoToolbarItem = item
            return item

        case ToolbarID.zoom:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Zoom"
            item.paletteLabel = "Zoom"
            item.view = zoomControl
            item.menuFormRepresentation = makeZoomMenuItem()
            zoomToolbarItem = item
            return item

        case ToolbarID.presentation:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Presentation"
            item.paletteLabel = "Presentation"
            item.image = NSImage(systemSymbolName: "play.rectangle", accessibilityDescription: "Presentation")
            item.isBordered = true
            item.target = book
            item.action = #selector(BookWindowController.togglePresentation)
            item.autovalidates = false
            presentationToolbarItem = item
            return item

        case ToolbarID.export:
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Export PDF"
            item.paletteLabel = "Export PDF"
            item.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Export PDF")
            item.showsIndicator = true
            item.isBordered = true
            item.target = self
            item.action = #selector(exportClicked)
            item.autovalidates = false
            item.menu = makeExportMenu()
            exportToolbarItem = item
            return item

        case ToolbarID.focus:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Focus Mode"
            item.paletteLabel = "Focus Mode"
            item.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: "Focus Mode")
            item.isBordered = true
            item.target = self
            item.action = #selector(toggleFocusMode)
            focusToolbarItem = item
            return item

        case ToolbarID.inspector:
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Inspector"
            item.paletteLabel = "Inspector"
            item.image = NSImage(systemSymbolName: "sidebar.trailing", accessibilityDescription: "Inspector")
            item.showsIndicator = false
            item.isBordered = true
            item.target = self
            item.action = #selector(toggleInspector)
            item.menu = PanelPreferences.modeMenu("Inspector", target: book.inspector, action: #selector(InspectorController.chooseMode(_:)), compactKey: "i")
            inspectorToolbarItem = item
            return item

        default:
            return nil
        }
    }

    /// The zoom in the overflow menu of a narrow window.
    private func makeZoomMenuItem() -> NSMenuItem {
        let menu = NSMenu(title: "Zoom")
        for (title, action, target) in [
            ("Zoom Out", #selector(zoomOut), self),
            ("Zoom to Fit", #selector(BookWindowController.resetZoomToFit), book),
            ("Zoom In", #selector(zoomIn), self),
        ] as [(String, Selector, AnyObject)] { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = target }
        return MainMenu.item(menu)
    }

    private func makeExportMenu() -> NSMenu {
        let menu = NSMenu(title: "Export")
        menu.autoenablesItems = false
        for (title, action) in [
            ("Export Content PDF…", #selector(exportContent)),
            ("Export Cover PDF…", #selector(exportCover)),
            ("Export Proof…", #selector(exportProof)),
        ] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
        }
        return menu
    }

    // MARK: - Actions (toolbar & View menu)

    @objc func toggleSidebar() { book.sidebar.toggle() }
    @objc func toggleInspector() { book.inspector.toggle() }
    @objc func toggleFocusMode() { book.toggleFocusMode() }

    @objc func exportClicked() {
        if book.jobs.exporting { book.jobs.cancelExport() } else { book.jobs.export(cover: false) }
    }
    @objc func exportContent() { book.jobs.export(cover: false) }
    @objc func exportCover() { book.jobs.export(cover: true) }
    @objc func exportProof() { book.jobs.exportProof() }

    @objc func zoomActualSize() {
        if book.zoomsPresentation(.zoomFit) { return }
        book.canvas.zoomToActualSize()
        book.placeBrowser()
        refreshState()
    }

    // As Edit › Undo and Redo do, so that the button and the menu undo the same: what is being typed, if a text is, and an edit of the book otherwise.
    @objc func undoEdit() { book.bookWindow.undoBook(nil) }
    @objc func redoEdit() { book.bookWindow.redoBook(nil) }
    @objc func zoomIn() { if !book.zoomsPresentation(.zoomIn) { zoomCanvas(by: 1.2) } }
    @objc func zoomOut() { if !book.zoomsPresentation(.zoomOut) { zoomCanvas(by: 1 / 1.2) } }

    /// A presentation in front has limits of its own.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if book.bookPresentation?.window.isKeyWindow == true { return true }
        return switch item.action {
        case #selector(zoomIn), #selector(BookWindowController.zoomInAction(_:)): book.chrome.canZoomIn
        case #selector(zoomOut), #selector(BookWindowController.zoomOutAction(_:)): book.chrome.canZoomOut
        default: true
        }
    }

    private func zoomCanvas(by factor: CGFloat) {
        let clip = book.canvas.contentView
        let centre = clip.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.midY), to: nil)
        book.canvas.magnify(by: factor - 1, atWindowPoint: centre)
        book.placeBrowser()
        refreshState()
    }

    // MARK: - State

    /// `refreshHistory` is on its way.
    private var historyDue = false

    /// Undo or Redo may be about something else, or have another step. They are read once, after everything that changes with it: typing tells of itself several times a letter.
    @objc func historyChanged() {
        guard !historyDue else { return }
        historyDue = true
        DispatchQueue.main.async { [weak self, weak book] in
            guard let self, book != nil else { return }
            self.historyDue = false
            self.refreshHistory()
        }
    }
    /// As the Edit menu has them. An item of the toolbar is set only if it changes, since the toolbar is laid out again with it.
    private func refreshHistory() {
        let chrome = book.chrome, target = UndoRouting.resolve(in: book.bookWindow)
        chrome.set(\.canUndo, target.allows(.undo))
        chrome.set(\.canRedo, target.allows(.redo))
        for (item, isEnabled, tip) in [(undoToolbarItem, chrome.canUndo, chrome.undoTooltip), (redoToolbarItem, chrome.canRedo, chrome.redoTooltip)] {
            guard let item, item.isEnabled != isEnabled || item.toolTip != tip else { continue }
            (item.isEnabled, item.toolTip) = (isEnabled, tip)
        }
    }

    func refreshState() {
        let canvas = book.canvas
        let zoom = canvas.magnification
        let fitted = canvas.isFitted
        let label = fitted ? "Fit" : "\(Int((canvas.printZoom * 100).rounded()))%"
        let canOut = zoom > canvas.minMagnification + 0.001
        let canIn = zoom < canvas.maxMagnification - 0.001

        let chrome = book.chrome
        refreshHistory()
        chrome.set(\.zoomLabel, label)
        chrome.set(\.isZoomFitted, fitted)
        chrome.set(\.zoomApproximate, canvas.displayScale.approximate)
        chrome.set(\.zoomTooltip, BookChromeState.makeZoomTooltip(
            fitted: fitted,
            hasSheetWidth: canvas.sheetWidthMM != nil,
            approximate: canvas.displayScale.approximate
        ))
        chrome.set(\.canZoomOut, canOut)
        chrome.set(\.canZoomIn, canIn)
        chrome.set(\.isExporting, book.jobs.exporting)
        chrome.set(\.canExportContent, !book.jobs.exporting && book.jobs.canExport(cover: false))
        chrome.set(\.canExportCover, !book.jobs.exporting && book.jobs.canExport(cover: true))
        chrome.set(\.canExportProof, !book.jobs.exporting && book.jobs.canExport(cover: false))
        chrome.set(\.canPresent, book.offersPresentation)
        chrome.set(\.isFocusMode, book.isFocusMode)
        chrome.set(\.sidebarMode, book.sidebar.mode)
        chrome.set(\.inspectorMode, book.inspector.mode)

        placeSidebarButton()
        sidebarToolbarItem?.toolTip = chrome.sidebarTooltip
        zoomControl.update(label: label, fitted: fitted, tooltip: chrome.zoomTooltip, canOut: canOut, canIn: canIn)
        presentationToolbarItem?.isEnabled = chrome.canPresent
        presentationToolbarItem?.toolTip = chrome.presentationTooltip
        if let export = exportToolbarItem {
            export.isEnabled = chrome.canExport
            export.toolTip = chrome.exportTooltip
            export.label = chrome.isExporting ? "Cancel Export" : "Export PDF"
            export.image = NSImage(systemSymbolName: chrome.isExporting ? "xmark" : "square.and.arrow.up",
                                   accessibilityDescription: export.label)
            if export.menu.items.count == 3 {
                export.menu.items[0].isEnabled = chrome.canExportContent
                export.menu.items[1].isEnabled = chrome.canExportCover
                export.menu.items[2].isEnabled = chrome.canExportProof
            }
        }
        if let focus = focusToolbarItem {
            focus.toolTip = chrome.focusTooltip
            focus.image = NSImage(
                systemSymbolName: chrome.isFocusMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                accessibilityDescription: "Focus Mode"
            )
        }
        inspectorToolbarItem?.toolTip = chrome.inspectorTooltip
    }

    /// Over the sidebar, but for the rail, which is no wider than the window's own buttons: there it leads the rest of the toolbar.
    /// Beside a sidebar that is hidden it shows in either place, but not once it is moved into the section of one.
    private func placeSidebarButton() {
        let order = toolbar.items.map(\.itemIdentifier)
        guard let button = order.firstIndex(of: ToolbarID.sidebar), let separator = order.firstIndex(of: ToolbarID.sidebarTracking),
              sidebar.mode != .hidden, (sidebar.mode == .compact) != (button > separator) else { return }
        toolbar.removeItem(at: button)
        toolbar.insertItem(withItemIdentifier: ToolbarID.sidebar, at: separator)
    }

    #if !IMAGEFLOW_RELEASE
    // MARK: - Test control hooks

    private var openMenu: NSMenu?

    var testState: [[String: Any]] {
        let chrome = book.chrome
        let toolbarItems = toolbar.items
        func isVisible(_ id: String) -> Bool {
            toolbarItems.first(where: { $0.itemIdentifier.rawValue == "imageflow." + id })?.isVisible ?? true
        }
        func entry(_ id: String, label: String, enabled: Bool, tip: String, extra: [String: Any] = [:]) -> [String: Any] {
            var value: [String: Any] = ["id": id, "label": label, "enabled": enabled, "visible": isVisible(id), "tip": tip]
            for (key, any) in extra { value[key] = any }
            return value
        }
        return [
            entry("sidebar", label: "Sidebar", enabled: true, tip: chrome.sidebarTooltip),
            entry("undo", label: "Undo", enabled: chrome.canUndo, tip: chrome.undoTooltip),
            entry("redo", label: "Redo", enabled: chrome.canRedo, tip: chrome.redoTooltip),
            entry("zoom", label: "Zoom", enabled: true, tip: "Zoom the book", extra: [
                "value": chrome.zoomLabel,
                "fitted": chrome.isZoomFitted,
                "approximate": chrome.zoomApproximate,
                "tip1": chrome.zoomTooltip,
                "outEnabled": chrome.canZoomOut,
                "inEnabled": chrome.canZoomIn,
                "fitEnabled": true,
                "overflow": zoomToolbarItem?.menuFormRepresentation?.submenu?.items.map(\.title) ?? [],
            ]),
            entry("presentation", label: "Presentation", enabled: chrome.canPresent, tip: chrome.presentationTooltip),
            entry("export", label: "Export PDF", enabled: chrome.canExport, tip: chrome.exportTooltip, extra: [
                "exporting": chrome.isExporting,
                "arrow": true,
                "buttonEnabled": chrome.canExport,
            ]),
            entry("focus", label: "Focus Mode", enabled: true, tip: chrome.focusTooltip, extra: ["on": chrome.isFocusMode]),
            entry("inspector", label: "Inspector", enabled: true, tip: chrome.inspectorTooltip),
        ]
    }

    var zoomRect: NSRect {
        guard zoomControl.window != nil else { return .zero }
        return zoomControl.convert(zoomControl.bounds, to: nil)
    }

    func menuTitles(_ id: String) -> [String]? {
        guard let item = toolbarItem(id: "imageflow." + id) as? NSMenuToolbarItem else { return nil }
        return item.menu.items.map(\.title)
    }

    func popUpMenu(_ id: String) -> NSRect? {
        guard let item = toolbarItem(id: "imageflow." + id) as? NSMenuToolbarItem,
              let anchor = item.view ?? book.bookWindow.contentView else { return nil }
        let menu = item.menu
        openMenu = menu
        let rect = anchor.convert(anchor.bounds, to: nil)
        let closer = Timer(timeInterval: 3.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissMenu() }
        }
        RunLoop.main.add(closer, forMode: .common)
        DispatchQueue.main.async { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor) }
        return rect
    }

    func dismissMenu() {
        openMenu?.cancelTracking()
        openMenu = nil
    }

    private func toolbarItem(id: String) -> NSToolbarItem? {
        toolbar.items.first { $0.itemIdentifier.rawValue == id }
    }
    #endif
}

// MARK: - Split-view & toolbar helpers

/// `NSSplitViewController` that forwards divider resizes directly from its owned split view.
@MainActor
private final class ObservedSplitViewController: NSSplitViewController {
    var onResize: ((NSSplitView) -> Void)?

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        onResize?(splitView)
    }
}

/// Hosts one AppKit pane inside a `FileDropView` for an `NSSplitViewItem`.
@MainActor
private final class DropPaneViewController: NSViewController {
    private let content: NSView
    private let initialWidth: CGFloat
    /// The pane itself, and with it the material behind it, reaches to the top of the window; what is in it begins below the toolbar and the window's buttons.
    /// The canvas and the Inspector scroll under the toolbar, and keep their beginning clear of it themselves.
    private let isBelowToolbar: Bool
    private let setupDrop: (FileDropView) -> Void

    init(content: NSView, width: CGFloat, isBelowToolbar: Bool = false, setupDrop: @escaping (FileDropView) -> Void) {
        self.content = content
        self.isBelowToolbar = isBelowToolbar
        self.initialWidth = width
        self.setupDrop = setupDrop
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let host = FileDropView(frame: NSRect(x: 0, y: 0, width: initialWidth, height: 600))
        content.translatesAutoresizingMaskIntoConstraints = true
        content.autoresizingMask = [.width, .height]
        content.frame = host.bounds
        host.addSubview(content)
        setupDrop(host)
        view = host
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard isBelowToolbar else { return }
        var place = view.bounds
        place.size.height = max(0, place.height - view.safeAreaInsets.top)
        if view.isFlipped { place.origin.y = view.bounds.height - place.height }
        if content.frame != place { content.frame = place }
    }
}

/// Stacks the inner canvas+inspector split view above the 26pt status bar.
@MainActor
private final class DetailContainerViewController: NSViewController {
    private let contentController: NSViewController
    private let statusBar: NSView

    init(contentController: NSViewController, statusBar: NSView) {
        self.contentController = contentController
        self.statusBar = statusBar
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 600))
        addChild(contentController)
        let top = contentController.view
        top.translatesAutoresizingMaskIntoConstraints = false
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(top)
        container.addSubview(statusBar)
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: container.topAnchor),
            top.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            top.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: StatusBarView.barHeight),
        ])
        view = container
    }
}

/// Native pill-shaped zoom control (`− | Fit | +`) for the book toolbar.
@MainActor
private final class ToolbarZoomControl: NSView {
    var onOut: (() -> Void)?
    var onFit: (() -> Void)?
    var onIn: (() -> Void)?

    private let outButton = NSButton()
    private let fitButton = NSButton()
    private let inButton = NSButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous

        configureIcon(outButton, symbol: "minus", label: "Zoom Out", tip: "Zoom Out (⌘−)", action: #selector(zoomOutPressed))
        configureIcon(inButton, symbol: "plus", label: "Zoom In", tip: "Zoom In (⌘+)", action: #selector(zoomInPressed))

        fitButton.isBordered = false
        fitButton.bezelStyle = .inline
        fitButton.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        fitButton.alignment = .center
        fitButton.target = self
        fitButton.action = #selector(zoomFitPressed)
        fitButton.translatesAutoresizingMaskIntoConstraints = false

        let div1 = makeDivider(), div2 = makeDivider()
        let stack = NSStackView(views: [outButton, div1, fitButton, div2, inButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            outButton.widthAnchor.constraint(equalToConstant: 24),
            outButton.heightAnchor.constraint(equalToConstant: 22),
            fitButton.widthAnchor.constraint(equalToConstant: 58),
            fitButton.heightAnchor.constraint(equalToConstant: 22),
            inButton.widthAnchor.constraint(equalToConstant: 24),
            inButton.heightAnchor.constraint(equalToConstant: 22),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Zoom")
        updateBackground()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func configureIcon(_ button: NSButton, symbol: String, label: String, tip: String, action: Selector) {
        button.isBordered = false
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.imagePosition = .imageOnly
        button.toolTip = tip
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
    }

    private func makeDivider() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: 1),
            box.heightAnchor.constraint(equalToConstant: 14),
        ])
        return box
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor
        }
    }

    func update(label: String, fitted: Bool, tooltip: String, canOut: Bool, canIn: Bool) {
        let color: NSColor = fitted ? .labelColor : .controlAccentColor
        fitButton.attributedTitle = NSAttributedString(
            string: label,
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular), .foregroundColor: color]
        )
        fitButton.toolTip = tooltip
        fitButton.setAccessibilityLabel(label)
        outButton.isEnabled = canOut
        inButton.isEnabled = canIn
    }

    @objc private func zoomOutPressed() { onOut?() }
    @objc private func zoomFitPressed() { onFit?() }
    @objc private func zoomInPressed() { onIn?() }
}

extension BookWindowController {
    /// Everything the toolbar and the status bar show about the book, recomputed.
    func refreshChrome() {
        endFocusIfBroken()
        windowToolbar.refreshState()
        statusBar.refreshState(from: self)
        check.refresh()
        canvasShows.refresh()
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
            if self.statusBar.superview != nil { self.refreshChrome() }
        }
    }
}
