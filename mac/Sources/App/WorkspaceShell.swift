import AppKit
import ImageFlowUI
import SwiftUI

/// Hosts a native AppKit view inside a `FileDropView` without imposing Auto Layout constraints back onto
/// SwiftUI's split-view column sizing, while accepting Finder/Photos file drops anywhere in the window.
struct HostedAppKitPane: NSViewRepresentable {
    let view: NSView
    let onSetupDrop: (FileDropView) -> Void

    func makeNSView(context: Context) -> FileDropView {
        let host = FileDropView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = [.width, .height]
        view.frame = host.bounds
        host.addSubview(view)
        onSetupDrop(host)
        return host
    }

    func updateNSView(_ nsView: FileDropView, context: Context) {
        if view.superview === nsView, view.frame != nsView.bounds {
            view.frame = nsView.bounds
        }
    }
}

/// How the sidebar, the assets and the Inspector open, close and change their mode: alike, with the time and curve that the system's
/// own Inspector takes. Nothing moves in a window that nobody sees, with Reduce Motion, or in the checks, which read the
/// layout right after a change.
@MainActor
enum PanelMotion {
    static let duration: TimeInterval = 0.25
    static var animation: Animation { .easeInOut(duration: duration) }

    static func isOn(in window: NSWindow?) -> Bool {
        window?.occlusionState.contains(.visible) == true && !BookJobs.automated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

/// One side pane ("sidebar" or "inspector") coordinated between `PanelPreferences`, `BookChromeState`,
/// and the SwiftUI `NavigationSplitView` / `.inspector` shell.
@MainActor
final class SidePane {
    let widths: ClosedRange<CGFloat>
    private let name: String
    private let isLeading: Bool
    private let chrome: BookChromeState
    private weak var contentView: NSView?

    private(set) var mode = PanelMode.expanded
    private var lastVisibleMode = PanelMode.expanded
    private(set) var savedWidth: CGFloat
    /// True while a programmatic mode/visibility change (including its animation) is in flight,
    /// so intermediate split-view resize notifications never undo the target mode.
    private(set) var isSetting = false
    private var settleWork: DispatchWorkItem?

    var willChange: ((PanelMode) -> Void)?
    var onMode: ((PanelMode) -> Void)?
    var onSettled: (() -> Void)?
    /// Moves this pane's divider so that the pane is `width` wide.
    var place: ((CGFloat) -> Void)?

    init(_ name: String, in chrome: BookChromeState, content: NSView, isLeading: Bool, widths: ClosedRange<CGFloat>, usual: CGFloat) {
        self.name = name
        self.chrome = chrome
        self.contentView = content
        self.isLeading = isLeading
        self.widths = widths
        let initialWidth = PanelPreferences.size(name).map { min(max($0, widths.lowerBound), widths.upperBound) } ?? usual
        savedWidth = initialWidth
        pushToChrome(animated: false)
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
        settleWork?.cancel()
        willChange?(next)
        isSetting = true
        let isOther = mode != next
        if next != .hidden { lastVisibleMode = next }
        mode = next
        PanelPreferences.save(name, mode: next, size: savedWidth)

        let allowAnimation = animated && PanelMotion.isOn(in: contentView?.window)
        pushToChrome(animated: allowAnimation)

        if isOther { onMode?(next) }
        onSettled?()

        // Hold `isSetting` until SwiftUI/AppKit finishes collapsing or expanding so intermediate frames
        // don't see a still-visible subview against `.hidden` and flip `mode` back.
        let delay: TimeInterval = allowAnimation ? PanelMotion.duration + 0.1 : 0.05
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // SwiftUI only holds a column within its new limits, so one that was a rail opens at its least width.
            if self.mode == .expanded, abs(self.width - self.savedWidth) > 0.5 { self.place?(self.savedWidth) }
            self.isSetting = false
            self.onSettled?()
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Follows a user-driven edge-collapse or reopen of the underlying split-view item.
    func followSystemCollapse(collapsed: Bool) {
        guard !isSetting, collapsed != (mode == .hidden) else { return }
        let next = collapsed ? PanelMode.hidden : lastVisibleMode
        willChange?(next)
        if next != .hidden { lastVisibleMode = next }
        mode = next
        PanelPreferences.save(name, mode: next, size: savedWidth)
        pushToChrome(animated: false)
        onMode?(next)
        onSettled?()
    }

    /// Persists the current expanded width after an explicit divider drag (never on window resize).
    /// `current` is the split view's own width of the column: the content's frame follows it a layout later.
    func noteWidth(_ current: CGFloat? = nil) {
        guard !isSetting, mode == .expanded else { return }
        let current = current ?? width
        guard widths.contains(current.rounded()), abs(current - savedWidth) > 0.5 else { return }
        savedWidth = current
        if isLeading { chrome.sidebarSavedWidth = current } else { chrome.inspectorSavedWidth = current }
        PanelPreferences.save(name, mode: mode, size: current)
    }

    private func pushToChrome(animated: Bool) {
        chrome.animatePanelTransitions = animated
        // The Inspector's column slides by itself, the sidebar's only within an animation, and neither one's width without it.
        withAnimation(animated ? PanelMotion.animation : nil) {
            if isLeading {
                chrome.sidebarLastVisibleMode = lastVisibleMode
                chrome.sidebarSavedWidth = savedWidth
                chrome.sidebarMode = mode
            } else {
                chrome.inspectorLastVisibleMode = lastVisibleMode
                chrome.inspectorSavedWidth = savedWidth
                chrome.inspectorMode = mode
            }
        }
    }
}

/// Thin macOS host for the cross-platform SwiftUI `BookWorkspaceView` + `BookWorkspaceToolbar`.
/// Replaces `WindowSplit` and `WindowToolbar` while preserving `BookWindowController` actions,
/// `PanelPreferences` persistence, live divider drag notifications, and `TestControl` inspection.
@MainActor
final class WorkspaceShell: NSObject, NSMenuItemValidation {
    typealias RootView = BookWorkspaceView<HostedAppKitPane, HostedAppKitPane, HostedAppKitPane, HostedAppKitPane>

    static let minimumCanvasWidth: CGFloat = BookWorkspaceView<EmptyView, EmptyView, EmptyView, EmptyView>.minimumCanvasWidth

    private unowned let book: BookWindowController
    let sidebar: SidePane
    let inspector: SidePane
    private let sidebarContent: NSView
    private let canvasContent: NSView
    private let inspectorContent: NSView
    private let statusBarContent: NSView
    private(set) var hostingController: NSHostingController<RootView>!

    var view: NSView { hostingController.view }
    var onDrag: (() -> Void)?
    private var openMenu: NSMenu?
    /// Tracks window size so split-view resizes caused by narrowing/widening the window do not
    /// overwrite the user's saved pane widths in `PanelPreferences`.
    private var lastWindowSize: NSSize = .zero
    private var isResizingWindow = false

    init(book: BookWindowController, sidebar list: NSView, content: NSView, statusBar: NSView, inspector pane: NSView) {
        self.book = book
        self.sidebarContent = list
        self.canvasContent = content
        self.inspectorContent = pane
        self.statusBarContent = statusBar

        let chrome = book.chrome
        self.sidebar = SidePane("sidebar", in: chrome, content: list, isLeading: true, widths: 180...340, usual: 220)
        self.inspector = SidePane("inspector", in: chrome, content: pane, isLeading: false, widths: 240...360, usual: 280)
        super.init()
        sidebar.place = { [weak self] width in self?.sidebarSplit?.setPosition(width, ofDividerAt: 0) }
        inspector.place = { [weak self] width in
            guard let split = self?.inspectorSplit, split.arrangedSubviews.count > 1 else { return }
            split.setPosition(split.bounds.width - width - split.dividerThickness, ofDividerAt: split.arrangedSubviews.count - 2)
        }

        let setupDrop: (FileDropView) -> Void = { [weak book] dropView in
            dropView.assets = { [weak book] in book?.assets }
            dropView.takesFiles = { [weak book] in book?.acceptsEdits == true }
            dropView.onDrop = { [weak book] files, mode in book?.importDropped(files, mode: mode) }
        }

        let root = BookWorkspaceView(
            chrome: chrome,
            onCanvasSizeChanged: { [weak self] _ in
                self?.onDrag?()
            },
            sidebar: { HostedAppKitPane(view: list, onSetupDrop: setupDrop) },
            canvasColumn: { HostedAppKitPane(view: content, onSetupDrop: setupDrop) },
            inspector: { HostedAppKitPane(view: pane, onSetupDrop: setupDrop) },
            statusBar: { HostedAppKitPane(view: statusBar, onSetupDrop: setupDrop) }
        )
        hostingController = NSHostingController(rootView: root)
        // The window has its size and its least size from AppKit (`show(menu:)`). Told by SwiftUI too, the two change each other until AppKit gives up with an exception.
        hostingController.sizingOptions = []

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(splitViewDidResize(_:)),
                           name: NSSplitView.didResizeSubviewsNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    var minimumWidth: CGFloat {
        sidebar.widths.lowerBound + Self.minimumCanvasWidth + inspector.widths.lowerBound + 2
    }

    /// Attaches the SwiftUI workspace shell and toolbar to `window`, preserving `window`'s initial content size.
    func attach(to window: NSWindow) {
        wireChromeActions()
        let preservedSize = window.contentRect(forFrameRect: window.frame).size
        window.toolbarStyle = .unifiedCompact
        window.titleVisibility = .hidden
        window.contentViewController = hostingController
        // Assigning `contentViewController` makes AppKit resize the window to the hosting view's fitting size;
        // restore the requested book window size before centering and showing.
        if preservedSize.width > 0 && preservedSize.height > 0 {
            window.setContentSize(preservedSize)
        }
        lastWindowSize = window.frame.size

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowWillStartLiveResize(_:)),
                           name: NSWindow.willStartLiveResizeNotification, object: window)
        center.addObserver(self, selector: #selector(windowDidEndLiveResize(_:)),
                           name: NSWindow.didEndLiveResizeNotification, object: window)
        center.addObserver(self, selector: #selector(windowDidResize(_:)),
                           name: NSWindow.didResizeNotification, object: window)

        window.toolbar?.displayMode = .iconOnly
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

    // MARK: - Split-view introspection (for live resize sync & TestControl)

    var sidebarSplit: NSSplitView? {
        ancestorSplitView(of: sidebarContent) ?? allSplitViews().first
    }

    var inspectorSplit: NSSplitView? {
        if let split = ancestorSplitView(of: inspectorContent), split !== sidebarSplit { return split }
        return allSplitViews().first { $0 !== sidebarSplit }
    }

    /// Full height of the sidebar column under the titlebar, for `panels.mjs`.
    var sidebarColumnHeight: CGFloat {
        guard sidebar.mode != .hidden else { return 0 }
        return sidebarSplit?.arrangedSubviews.first?.frame.height ?? sidebarContent.window?.frame.height ?? sidebarContent.frame.height
    }

    private func ancestorSplitView(of view: NSView) -> NSSplitView? {
        var current = view.superview
        while let candidate = current {
            if let split = candidate as? NSSplitView { return split }
            current = candidate.superview
        }
        return nil
    }

    private func allSplitViews() -> [NSSplitView] {
        func walk(_ view: NSView) -> [NSSplitView] {
            var found: [NSSplitView] = []
            if let split = view as? NSSplitView { found.append(split) }
            for sub in view.subviews { found += walk(sub) }
            return found
        }
        return walk(hostingController.view)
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

    @objc private func splitViewDidResize(_ notification: Notification) {
        guard let split = notification.object as? NSSplitView,
              split.isDescendant(of: hostingController.view) else { return }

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

        if split === sidebarSplit {
            if let collapsed = split.arrangedSubviews.first?.isHidden {
                sidebar.followSystemCollapse(collapsed: collapsed)
            }
            sidebar.noteWidth(split.arrangedSubviews.first?.frame.width)
        } else if split === inspectorSplit {
            if let collapsed = split.arrangedSubviews.last?.isHidden {
                inspector.followSystemCollapse(collapsed: collapsed)
            }
            inspector.noteWidth(split.arrangedSubviews.last?.frame.width)
        }
        onDrag?()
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

    @objc func undoEdit() { book.sidebar.perform("undo", sheet: book.requested) }
    @objc func redoEdit() { book.sidebar.perform("redo", sheet: book.requested) }
    @objc func zoomIn() { if !book.zoomsPresentation(.zoomIn) { zoomCanvas(by: 1.2) } }
    @objc func zoomOut() { if !book.zoomsPresentation(.zoomOut) { zoomCanvas(by: 1 / 1.2) } }

    /// A presentation in front has limits of its own.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if book.bookPresentation?.window.isKeyWindow == true { return true }
        return switch item.action {
        case #selector(zoomIn): book.chrome.canZoomIn
        case #selector(zoomOut): book.chrome.canZoomOut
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

    private var canUndo: Bool { book.acceptsEdits && book.editing.canUndo }
    private var canRedo: Bool { book.acceptsEdits && book.editing.canRedo }

    func refreshState() {
        let canvas = book.canvas
        let zoom = canvas.magnification
        let fitted = canvas.isFitted
        let label = fitted ? "Fit" : "\(Int((canvas.printZoom * 100).rounded()))%"
        let canOut = zoom > canvas.minMagnification + 0.001
        let canIn = zoom < canvas.maxMagnification - 0.001

        let chrome = book.chrome
        chrome.canUndo = canUndo
        chrome.canRedo = canRedo
        chrome.zoomLabel = label
        chrome.isZoomFitted = fitted
        chrome.zoomApproximate = canvas.displayScale.approximate
        chrome.zoomTooltip = BookChromeState.makeZoomTooltip(
            fitted: fitted,
            hasSheetWidth: canvas.sheetWidthMM != nil,
            approximate: canvas.displayScale.approximate
        )
        chrome.canZoomOut = canOut
        chrome.canZoomIn = canIn
        chrome.isExporting = book.jobs.exporting
        chrome.canExportContent = !book.jobs.exporting && book.jobs.canExport(cover: false)
        chrome.canExportCover = !book.jobs.exporting && book.jobs.canExport(cover: true)
        chrome.canExportProof = !book.jobs.exporting && book.jobs.canExport(cover: false)
        chrome.canPresent = book.offersPresentation
        chrome.isFocusMode = book.isFocusMode
        chrome.sidebarMode = book.sidebar.mode
        chrome.inspectorMode = book.inspector.mode
        book.window.toolbar?.displayMode = .iconOnly
    }

    // MARK: - Test control hooks

    var testState: [[String: Any]] {
        let chrome = book.chrome
        let toolbarItems = book.window.toolbar?.items ?? []
        func isVisible(_ id: String) -> Bool {
            toolbarItems.first(where: { ["imageflow." + id, "imageflow." + id + ".expanded"].contains($0.itemIdentifier.rawValue) })?.isVisible ?? true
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
        guard let view = toolbarView(id: "imageflow.zoom") ?? toolbarView(tipPrefix: "Zoom Out") else { return .zero }
        return view.convert(view.bounds, to: nil)
    }

    func menuTitles(_ id: String) -> [String]? {
        if let item = toolbarItem(id: "imageflow." + id) as? NSMenuToolbarItem, !item.menu.items.isEmpty {
            return item.menu.items.map(\.title)
        }
        switch id {
        case "sidebar", "inspector": return PanelMode.allCases.map(\.title)
        case "export": return ["Export Content PDF…", "Export Cover PDF…", "Export Proof…"]
        default: return nil
        }
    }

    func popUpMenu(_ id: String) -> NSRect? {
        let menu: NSMenu
        let anchor: NSView?
        if let item = toolbarItem(id: "imageflow." + id) as? NSMenuToolbarItem, !item.menu.items.isEmpty {
            menu = item.menu
            anchor = item.view ?? toolbarView(tipPrefix: id.capitalized)
        } else {
            switch id {
            case "sidebar":
                menu = PanelPreferences.modeMenu("Sidebar", target: book.sidebar, action: #selector(SidebarController.chooseMode(_:)), compactKey: "s")
                anchor = toolbarView(id: "imageflow.sidebar.expanded") ?? toolbarView(id: "imageflow.sidebar") ?? toolbarView(tipPrefix: "Sidebar")
            case "inspector":
                menu = PanelPreferences.modeMenu("Inspector", target: book.inspector, action: #selector(InspectorController.chooseMode(_:)), compactKey: "i")
                anchor = toolbarView(id: "imageflow.inspector") ?? toolbarView(tipPrefix: "Inspector")
            case "export":
                menu = NSMenu()
                menu.autoenablesItems = false
                for (index, (title, action)) in [("Export Content PDF…", #selector(exportContent)), ("Export Cover PDF…", #selector(exportCover)), ("Export Proof…", #selector(exportProof))].enumerated() {
                    let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                    item.target = self
                    item.isEnabled = !book.jobs.exporting && book.jobs.canExport(cover: index == 1)
                }
                anchor = toolbarView(id: "imageflow.export") ?? toolbarView(tipPrefix: "Export")
            default:
                return nil
            }
        }
        guard let anchor else { return nil }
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
        book.window.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == id })
    }

    private func toolbarView(id: String) -> NSView? {
        toolbarItem(id: id)?.view
    }

    private func toolbarView(tipPrefix: String) -> NSView? {
        func search(_ view: NSView) -> NSView? {
            if let tip = view.toolTip, tip.hasPrefix(tipPrefix) { return view }
            for sub in view.subviews { if let found = search(sub) { return found } }
            return nil
        }
        return book.window.contentView?.superview.flatMap(search)
    }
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
