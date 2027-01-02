import AppKit
import ImageFlowConcurrency
import ImageFlowMacViews
import ImageFlowUI
import QuartzCore

/// One side pane, the sidebar or the Inspector, backed directly by an AppKit `NSSplitViewItem`. The window's `BookWorkspace` has its mode and its width.
@MainActor
final class SidePane {
    let widths: ClosedRange<CGFloat>
    private let isLeading: Bool
    private let workspace: BookWorkspace
    /// Whether it may move as it opens and closes.
    var slides: Bool
    private let usual: CGFloat
    private weak var contentView: NSView?
    weak var splitItem: NSSplitViewItem?
    weak var splitView: NSSplitView?

    /// The workspace has it, for all that show or ask for it.
    private(set) var mode: PanelMode {
        get { workspace[keyPath: modeOfPane] }
        set { if mode != newValue { workspace[keyPath: modeOfPane] = newValue } }
    }
    private var modeOfPane: ReferenceWritableKeyPath<BookWorkspace, PanelMode> { isLeading ? \.sidebarMode : \.inspectorMode }
    private var lastVisibleMode: PanelMode { isLeading ? workspace.lastSidebarMode : workspace.lastInspectorMode }
    /// The width of the expanded pane, also while it is not.
    private(set) var savedWidth: CGFloat {
        get { workspace[keyPath: widthOfPane] ?? usual }
        set { workspace[keyPath: widthOfPane] = min(max(newValue, widths.lowerBound), widths.upperBound) }
    }
    private var widthOfPane: ReferenceWritableKeyPath<BookWorkspace, CGFloat?> { isLeading ? \.sidebarWidth : \.inspectorWidth }
    /// True while a programmatic mode/visibility change (including its animation) is in flight,
    /// so intermediate split-view resize notifications never overwrite the target mode or saved width.
    private(set) var isSetting = false
    private var transitionGeneration = 0
    /// The width of the column while it slides from one mode to another.
    private var slide: NSLayoutConstraint?
    private let glide = PanelGlide()
    /// How much of its full form the pane has, from 0 as a rail, and as wide as what it is laid out. Between the two only while it turns from one into the other.
    private var form = PanelSlide(opening: 1, width: 0)
    private var isTurning = false
    /// While the divider is dragged: the width that the window gave the pane before, nil for the usual one.
    private var widthBeforeDrag: CGFloat?
    private(set) var isDragged = false
    private var widthAtDrag: CGFloat = 0
    /// The most that the canvas can leave the pane.
    var room: () -> CGFloat = { .infinity }

    var willChange: ((PanelMode) -> Void)?
    var onMode: ((PanelMode) -> Void)?
    /// The pane has another mode or another width to keep.
    var onLayout: (() -> Void)?
    var onSettled: (() -> Void)?
    /// How far the pane has turned into its rail or back; nil once it is there.
    var onTurn: ((PanelSlide?) -> Void)?

    init(in workspace: BookWorkspace, slides: Bool, content: NSView, isLeading: Bool, widths: ClosedRange<CGFloat>, usual: CGFloat) {
        self.workspace = workspace
        self.slides = slides
        self.contentView = content
        self.isLeading = isLeading
        self.widths = widths
        self.usual = usual
    }

    /// The content has its own while the pane slides.
    var width: CGFloat { splitItem?.viewController.view.frame.width ?? (mode == .compact ? PanelMode.compactExtent : savedWidth) }
    var occupiedWidth: CGFloat { mode == .hidden ? 0 : width }
    var isShown: Bool { mode != .hidden }
    var isRail: Bool { lastVisibleMode == .compact }
    private var stage: DropPaneViewController? { splitItem?.viewController as? DropPaneViewController }

    /// As a layout has it. `width`: nil for the usual one.
    func show(_ mode: PanelMode, width: Double?) {
        if let width, width.isFinite { savedWidth = CGFloat(width) } else { workspace[keyPath: widthOfPane] = nil }
        set(mode, animated: false)
    }

    func toggle() {
        set(mode == .hidden ? lastVisibleMode : .hidden, animated: true)
    }

    func set(_ next: PanelMode, animated: Bool = false) {
        transitionGeneration &+= 1
        let generation = transitionGeneration
        willChange?(next)
        isSetting = true
        let isOther = mode != next, allowAnimation = animated && slides && PanelMotion.isOn(in: contentView?.window)
        mode = next
        onLayout?()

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
        endSlide()

        let settle: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.endSlide()
            self.endTurn()
            if next == .hidden { return item.isCollapsed = true }
            let limits = next == .compact ? PanelMode.compactExtent...PanelMode.compactExtent : self.widths
            (item.minimumThickness, item.maximumThickness) = (limits.lowerBound, limits.upperBound)
            if item.isCollapsed { item.isCollapsed = false }
            self.placeDivider(width: next == .compact ? PanelMode.compactExtent : self.savedWidth)
        }
        guard animated else { return settle() }
        let end: @MainActor () -> Void = { [weak self] in
            guard let self, self.transitionGeneration == generation else { return }
            settle()
            self.isSetting = false
            self.onSettled?()
        }

        if next != .hidden, !item.isCollapsed {
            // The limits of the new mode would hold at once, and the pane jump to them: until it is there it may have every width between.
            (item.minimumThickness, item.maximumThickness) = (min(from, PanelMode.compactExtent), max(from, widths.upperBound))
            let width = column.widthAnchor.constraint(equalToConstant: from)
            width.priority = NSLayoutConstraint.Priority(999)
            width.isActive = true
            slide = width
            let target = { [weak self] in next == .compact ? PanelMode.compactExtent : self?.savedWidth ?? from }
            // As a rail it has no full width yet; one that turns round on its way keeps what it has until it is there.
            if !isTurning { form.width = (next == .compact ? from : target()).rounded() }
            let start = form, opening: CGFloat = next == .compact ? 0 : 1
            isTurning = isTurning || start.opening != opening
            // In whole points: AppKit aligns the frame of a pane to pixels, and a content of any other width would be placed again and again, without end.
            let turn = { [weak self] (part: CGFloat) in
                guard let self, self.isTurning else { return }
                self.form = PanelSlide(opening: start.opening + (opening - start.opening) * part,
                                       width: next == .compact ? start.width : (start.width + (target() - start.width) * part).rounded())
                self.onTurn?(self.form)
                self.stage?.hold(width: self.form.width)
            }
            turn(0)
            return glide.run(in: column, from: from, to: target, place: { size, part in
                width.constant = size
                turn(part)
            }, end: end)
        }

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = PanelMotion.duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            if next == .hidden {
                // One that was turning leaves as far as it came.
                item.animator().isCollapsed = true
            } else {
                endTurn()
                // Its width is that of the new mode from the start, and AppKit slides it in as a whole.
                let width = next == .compact ? PanelMode.compactExtent : savedWidth
                (item.minimumThickness, item.maximumThickness) = (width, width)
                item.animator().isCollapsed = false
            }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.transitionGeneration == generation else { return }
                // The pointer went on meanwhile.
                if next == .expanded, abs(column.frame.width - self.savedWidth) > 1 { self.applyToSplitView(next, animated: true, generation: generation) } else { end() }
            }
        })
    }
    private func endTurn() {
        form.opening = isRail ? 0 : 1
        stage?.release()
        guard isTurning else { return }
        isTurning = false
        onTurn?(nil)
    }
    private func endSlide() {
        glide.stop()
        slide?.isActive = false
        slide = nil
    }

    /// The divider is dragged, and is `distance` to the right of where the drag began.
    func drag(by distance: CGFloat, ended: Bool) {
        if !isDragged { widthAtDrag = occupiedWidth }
        drag(to: widthAtDrag + (isLeading ? distance : -distance), ended: ended)
    }
    /// A drag of the divider to where the pane would be `extent` wide: the pane follows it down to its least width, and then slides to the rail and to nothing
    /// (`PanelMode.dragged`), as the assets do. One that ends there leaves the width as it was, for when the pane is expanded again.
    func drag(to extent: CGFloat, ended: Bool) {
        if !isDragged { (isDragged, widthBeforeDrag) = (true, workspace[keyPath: widthOfPane]) }
        let (next, points) = PanelMode.dragged(extent: extent, minimum: widths.lowerBound, compact: PanelMode.compactExtent)
        if next == .expanded { savedWidth = min(points, room()).rounded(.down) } else { workspace[keyPath: widthOfPane] = widthBeforeDrag }
        // One that slides asks for the width with every frame.
        if next != mode { set(next, animated: true) } else if next == .expanded, !isSetting { placeDivider(width: savedWidth) }
        guard ended else { return }
        (isDragged, widthBeforeDrag) = (false, nil)
        onLayout?()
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
        mode = next
        onLayout?()
        onMode?(next)
        onSettled?()
    }

    /// Persists the current expanded width after an explicit divider drag (never on window resize).
    func noteWidth(_ current: CGFloat? = nil) {
        guard !isSetting, mode == .expanded else { return }
        let current = current ?? width
        guard widths.contains(current.rounded()), abs(current - savedWidth) > 0.5 else { return }
        savedWidth = current
        onLayout?()
    }
}

/// Native macOS AppKit workspace shell: full-height sidebar `NSSplitViewController` paired with an inner
/// canvas + trailing inspector `NSSplitViewController` above the status bar, plus a native `NSToolbar` with
/// a separator that follows the sidebar's divider.
@MainActor
final class WorkspaceShell: NSObject, NSToolbarDelegate {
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
    /// Keeps the items of the toolbar as `BookChromeState` has them.
    private var items: Follower?
    /// What Undo and Redo would do is shown.
    private var history: Follower?
    /// Tracks window size so split-view resizes caused by narrowing/widening the window do not
    /// overwrite the pane widths that the user chose.
    private var lastWindowSize: NSSize = .zero
    private var isResizingWindow = false
    private var isAttaching = false

    init(book: BookWindowController, sidebar list: NSView, content: NSView, statusBar: NSView, inspector pane: NSView) {
        self.book = book
        self.sidebarContent = list
        self.canvasContent = content
        self.inspectorContent = pane
        self.statusBarContent = statusBar

        self.sidebar = SidePane(in: book.workspace, slides: book.ports.isAttended, content: list, isLeading: true, widths: 180...340, usual: 220)
        self.inspector = SidePane(in: book.workspace, slides: book.ports.isAttended, content: pane, isLeading: false, widths: 200...360, usual: 280)

        let setupDrop: (FileDropView) -> Void = { [weak book] dropView in
            dropView.assets = { [weak book] in book?.assets }
            dropView.takesFiles = { [weak book] in book?.acceptsEdits == true }
            dropView.onDrop = { [weak book] files, mode in book?.importDropped(files, mode: mode) }
        }

        let sidebarVC = DropPaneViewController(content: list, width: self.sidebar.savedWidth, isBelowToolbar: true, setupDrop: setupDrop)
        let canvasVC = DropPaneViewController(content: content, width: Self.minimumCanvasWidth, setupDrop: setupDrop)
        let inspectorVC = DropPaneViewController(content: pane, width: self.inspector.savedWidth, isTrailing: true, setupDrop: setupDrop)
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

        for pane in [self.sidebar, self.inspector] { pane.onLayout = { [weak book] in book?.layoutChanged() } }
        self.sidebar.splitItem = sidebarItem
        self.sidebar.splitView = outerSplit.splitView
        self.inspector.splitItem = inspectorItem
        self.inspector.splitView = innerSplit.splitView

        for (pane, split) in [(self.sidebar, outerSplit), (self.inspector, innerSplit)] {
            pane.room = { [weak pane, weak content] in (pane?.occupiedWidth ?? 0) + (content?.frame.width ?? .infinity) - Self.minimumCanvasWidth }
            split.divider.onDrag = { [weak pane] distance, ended in pane?.drag(by: distance, ended: ended) }
        }
        outerSplit.onResize = { [weak self] split in self?.handleSplitResize(split) }
        innerSplit.onResize = { [weak self] split in self?.handleSplitResize(split) }

        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        // Its separator stands over the divider of the sidebar, and what is before it in the sidebar: see "The bars of the window" in docs/development/native/documents-and-window.md.
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false

        zoomControl.onOut = { [weak book] in book?.canvasShows.zoomOutAction(nil) }
        zoomControl.onFit = { [weak book] in book?.canvasShows.zoomToFitAction(nil) }
        zoomControl.onIn = { [weak book] in book?.canvasShows.zoomInAction(nil) }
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

        // A button that is moved is a new one, which has no tooltip yet.
        placeSidebarButton()
        items = Follower { [weak self] in self?.showItems() }
        history = Follower { [weak self] in self?.refreshHistory() }
    }

    /// The window goes.
    func end() {
        items?.end()
        history?.end()
    }

    // MARK: - Resize handling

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
            item.target = book.sidebar
            item.action = #selector(SidebarController.toggleSidebarAction(_:))
            // Before the title, where it is not over the sidebar.
            item.isNavigational = sidebar.mode == .compact
            item.menu = PanelPreferences.modeMenu("Sidebar", target: book.sidebar, action: #selector(SidebarController.chooseSidebarModeAction(_:)), compactKey: "s")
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
            item.target = book.bookWindow
            item.action = #selector(BookDocumentWindow.undoBook(_:))
            item.autovalidates = false
            undoToolbarItem = item
            return item

        case ToolbarID.redo:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Redo"
            item.paletteLabel = "Redo"
            item.image = NSImage(systemSymbolName: "arrow.uturn.forward", accessibilityDescription: "Redo")
            item.isBordered = true
            item.target = book.bookWindow
            item.action = #selector(BookDocumentWindow.redoBook(_:))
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
            item.target = book.jobs
            item.action = #selector(BookJobs.exportOrCancel(_:))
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
            item.target = book
            item.action = #selector(BookWindowController.toggleFocusMode)
            focusToolbarItem = item
            return item

        case ToolbarID.inspector:
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Inspector"
            item.paletteLabel = "Inspector"
            item.image = NSImage(systemSymbolName: "sidebar.trailing", accessibilityDescription: "Inspector")
            item.showsIndicator = false
            item.isBordered = true
            item.target = book.inspector
            item.action = #selector(InspectorController.toggleInspectorAction(_:))
            item.menu = PanelPreferences.modeMenu("Inspector", target: book.inspector, action: #selector(InspectorController.chooseInspectorModeAction(_:)), compactKey: "i")
            inspectorToolbarItem = item
            return item

        default:
            return nil
        }
    }

    /// The zoom in the overflow menu of a narrow window.
    private func makeZoomMenuItem() -> NSMenuItem {
        let menu = NSMenu(title: "Zoom")
        for (title, action) in [
            ("Zoom Out", #selector(CanvasController.zoomOutAction(_:))),
            ("Zoom to Fit", #selector(CanvasController.zoomToFitAction(_:))),
            ("Zoom In", #selector(CanvasController.zoomInAction(_:))),
        ] { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = book.canvasShows }
        return MainMenu.item(menu)
    }

    private func makeExportMenu() -> NSMenu {
        let menu = NSMenu(title: "Export")
        for (title, action) in [
            ("Export Content PDF…", #selector(BookJobs.exportContentPDF(_:))),
            ("Export Cover PDF…", #selector(BookJobs.exportCoverPDF(_:))),
            ("Export Proof…", #selector(BookJobs.exportProofPDF(_:))),
        ] { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = book.jobs }
        return menu
    }

    // MARK: - State

    /// Undo or Redo may be about something else than before, a text or another window, which only AppKit tells (`UndoRouting.changes`). What they are of the book is followed.
    @objc func historyChanged() { history?.again() }
    /// As the Edit menu has them.
    private func refreshHistory() {
        let chrome = book.chrome, target = UndoRouting.resolve(in: book.bookWindow)
        chrome.set(\.canUndo, target.allows(.undo))
        chrome.set(\.canRedo, target.allows(.redo))
    }

    /// An item is set only if it changes, since the toolbar is laid out again with it.
    private func showItems() {
        let chrome = book.chrome
        func show(_ item: NSToolbarItem?, _ tip: String, isEnabled: Bool? = nil) {
            guard let item else { return }
            if item.toolTip != tip { item.toolTip = tip }
            if let isEnabled, item.isEnabled != isEnabled { item.isEnabled = isEnabled }
        }
        show(undoToolbarItem, chrome.undoTooltip, isEnabled: chrome.canUndo)
        show(redoToolbarItem, chrome.redoTooltip, isEnabled: chrome.canRedo)
        show(presentationToolbarItem, chrome.presentationTooltip, isEnabled: chrome.canPresent)
        show(sidebarToolbarItem, chrome.sidebarTooltip)
        show(inspectorToolbarItem, chrome.inspectorTooltip)
        show(focusToolbarItem, chrome.focusTooltip)
        show(exportToolbarItem, chrome.exportTooltip, isEnabled: chrome.canExport)
        focusToolbarItem.map { setSymbol(chrome.isFocusMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", "Focus Mode", of: $0) }
        zoomControl.update(label: chrome.zoomLabel, fitted: chrome.isZoomFitted, tooltip: chrome.zoomTooltip, canOut: chrome.canZoomOut, canIn: chrome.canZoomIn)
        if let export = exportToolbarItem {
            let label = chrome.isExporting ? "Cancel Export" : "Export PDF"
            if export.label != label { export.label = label }
            setSymbol(chrome.isExporting ? "xmark" : "square.and.arrow.up", label, of: export)
        }
    }
    /// Which symbol an item has: its image does not say.
    private var symbols: [NSToolbarItem.Identifier: String] = [:]
    private func setSymbol(_ name: String, _ description: String, of item: NSToolbarItem) {
        guard symbols[item.itemIdentifier] != name else { return }
        symbols[item.itemIdentifier] = name
        item.image = NSImage(systemSymbolName: name, accessibilityDescription: description)
    }

    /// Over the sidebar, but for the rail, which is no wider than the window's own buttons: there it leads the rest of the toolbar.
    /// Beside a sidebar that is hidden it shows in either place, but not once it is moved into the section of one.
    func placeSidebarButton() {
        let order = toolbar.items.map(\.itemIdentifier)
        guard let button = order.firstIndex(of: ToolbarID.sidebar), let separator = order.firstIndex(of: ToolbarID.sidebarTracking),
              sidebar.mode != .hidden, (sidebar.mode == .compact) != (button > separator) else { return }
        toolbar.removeItem(at: button)
        toolbar.insertItem(withItemIdentifier: ToolbarID.sidebar, at: separator)
    }
}

// MARK: - Split-view & toolbar helpers

/// `NSSplitViewController` that forwards divider resizes directly from its owned split view.
@MainActor
private final class ObservedSplitViewController: NSSplitViewController {
    var onResize: ((NSSplitView) -> Void)?
    let divider = DraggedSplitView()

    /// In place from the start: whoever asks for the split view before it is loaded would get one of AppKit's.
    init() {
        super.init(nibName: nil, bundle: nil)
        divider.isVertical = true
        divider.dividerStyle = .thin
        splitView = divider
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        onResize?(splitView)
    }
}

/// A split view of two that hands on where its divider is dragged to: AppKit's own drag stops at a pane's least width and says no more of the pointer, so the pane could not snap to its rail.
final class DraggedSplitView: NSSplitView {
    /// How far to the right of where it took hold of the divider the pointer is, and whether it let go there.
    var onDrag: ((CGFloat, Bool) -> Void)?
    /// Where the pointer took hold of the divider, nil if it did not: a press alone moves nothing.
    private var hold: CGFloat?
    private var isDragged = false
    /// How far beside a thin divider it can be taken hold of.
    private static let reach: CGFloat = 8

    /// AppKit's cursor goes by the limits that the pane has now, and would say of a rail that it cannot get wider.
    override func addCursorRect(_ rect: NSRect, cursor: NSCursor) { super.addCursorRect(rect, cursor: .resizeLeftRight) }

    override func mouseDown(with event: NSEvent) {
        let place = convert(event.locationInWindow, from: nil)
        // What nothing in a pane took comes here as well.
        guard hitTest(superview?.convert(event.locationInWindow, from: nil) ?? place) === self, arrangedSubviews.count == 2,
              abs(place.x - arrangedSubviews[0].frame.maxX) <= Self.reach else { return super.mouseDown(with: event) }
        (hold, isDragged) = (event.locationInWindow.x, false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard hold != nil else { return super.mouseDragged(with: event) }
        isDragged = true
        report(event, ended: false)
    }

    override func mouseUp(with event: NSEvent) {
        guard hold != nil else { return super.mouseUp(with: event) }
        if isDragged { report(event, ended: true) }
        (hold, isDragged) = (nil, false)
    }

    private func report(_ event: NSEvent, ended: Bool) {
        guard let hold else { return }
        onDrag?(event.locationInWindow.x - hold, ended)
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
    /// The outer edge, where the content stays while the pane slides.
    private let isTrailing: Bool
    /// The width of the content while the pane turns into a rail or back: that of the full form. The edge of the pane uncovers it.
    private var heldWidth: CGFloat?

    init(content: NSView, width: CGFloat, isBelowToolbar: Bool = false, isTrailing: Bool = false, setupDrop: @escaping (FileDropView) -> Void) {
        self.content = content
        self.isBelowToolbar = isBelowToolbar
        self.isTrailing = isTrailing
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
        place()
    }
    private func place() {
        var place = view.bounds
        if isBelowToolbar {
            place.size.height = max(0, place.height - view.safeAreaInsets.top)
            if view.isFlipped { place.origin.y = view.bounds.height - place.height }
        }
        if let heldWidth {
            if isTrailing { place.origin.x = place.maxX - heldWidth }
            place.size.width = heldWidth
        }
        if content.frame != place { content.frame = place }
    }

    // MARK: While it slides

    private var outerEdge: NSView.AutoresizingMask { isTrailing ? .minXMargin : .maxXMargin }

    func hold(width: CGFloat) {
        guard heldWidth != width else { return }
        heldWidth = width
        content.autoresizingMask = [.height, outerEdge]
        view.clipsToBounds = true
        place()
    }
    /// The pane is at rest.
    func release() {
        guard heldWidth != nil else { return }
        heldWidth = nil
        content.autoresizingMask = [.width, .height]
        view.clipsToBounds = false
        place()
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
