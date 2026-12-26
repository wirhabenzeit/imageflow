import AppKit

/// The panes of a book's window: the system's sidebar, the canvas with the asset panel and the status bar below it, and the system's
/// inspector. Both side panes reach from the top of the window to its bottom; the toolbar's separators follow their dividers.
@MainActor
final class WindowSplit: NSSplitViewController {
    /// The bar of the asset panel needs this much, too.
    static let minimumCanvasWidth: CGFloat = 400
    let sidebar, inspector: SidePane
    /// The divider of a side pane is being dragged, or has been let go of.
    var onDrag: (() -> Void)?

    init(sidebar list: NSView, content: NSView, statusBar: NSView, inspector pane: NSView) {
        let panes = PanelSplitView()
        panes.isVertical = true
        panes.dividerStyle = .thin
        sidebar = SidePane("sidebar", NSSplitViewItem(sidebarWithViewController: PaneController(list)), in: panes, isLeading: true, widths: 180...340, usual: 220)
        inspector = SidePane("inspector", NSSplitViewItem(inspectorWithViewController: PaneController(pane)), in: panes, isLeading: false, widths: 240...360, usual: 280)
        super.init(nibName: nil, bundle: nil)
        splitView = panes
        panes.onDragged = { [weak self] in
            for pane in [self?.sidebar, self?.inspector] { pane?.noteWidth() }
            self?.onDrag?()
        }
        let middle = NSSplitViewItem(viewController: PaneController(content, above: statusBar))
        middle.minimumThickness = Self.minimumCanvasWidth
        middle.holdingPriority = .defaultLow
        splitViewItems = [sidebar.item, middle, inspector.item]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// What a window needs to show all of it.
    var minimumWidth: CGFloat { sidebar.widths.lowerBound + Self.minimumCanvasWidth + inspector.widths.lowerBound + 2 * splitView.dividerThickness }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        if (splitView as? PanelSplitView)?.isDragging == true { onDrag?() }
    }
}

/// A side pane of the window: how it shows and how wide it was, which later windows take over (`PanelPreferences`).
@MainActor
final class SidePane {
    let item: NSSplitViewItem
    let widths: ClosedRange<CGFloat>
    private let name: String, isLeading: Bool
    private unowned let split: NSSplitView
    /// Expanded, the narrow rail or hidden.
    private(set) var mode = PanelMode.expanded
    /// What the toggle brings a hidden pane back to.
    private var lastVisibleMode = PanelMode.expanded
    /// The expanded width, also while the pane is a rail or hidden.
    private(set) var savedWidth: CGFloat
    /// It is about to show in another mode, or to hide.
    var willChange: ((PanelMode) -> Void)?
    /// The mode is another one; the pane may still be on its way.
    var onMode: ((PanelMode) -> Void)?
    /// The pane has its width.
    var onSettled: (() -> Void)?
    private var isSetting = false
    private var following: NSKeyValueObservation?

    init(_ name: String, _ item: NSSplitViewItem, in split: NSSplitView, isLeading: Bool, widths: ClosedRange<CGFloat>, usual: CGFloat) {
        (self.name, self.item, self.split, self.isLeading, self.widths) = (name, item, split, isLeading, widths)
        savedWidth = PanelPreferences.size(name).map { min(max($0, widths.lowerBound), widths.upperBound) } ?? usual
        item.canCollapse = true
        item.canCollapseFromWindowResize = false
        // Above the canvas, which takes the resize of the window, and below the drag of a divider.
        item.holdingPriority = .defaultLow + 10
        limit(to: widths)
        // The split view begins with the width its panes have.
        item.viewController.view.setFrameSize(NSSize(width: savedWidth, height: 600))
        // The system collapses a pane that is dragged to the edge, and brings it back.
        following = item.observe(\.isCollapsed) { [weak self] _, _ in MainActor.assumeIsolated { self?.followSystem() } }
    }
    private func limit(to widths: ClosedRange<CGFloat>) {
        // Never a minimum above the maximum.
        item.maximumThickness = NSSplitViewItem.unspecifiedDimension
        item.minimumThickness = widths.lowerBound
        item.maximumThickness = widths.upperBound
    }

    var width: CGFloat { item.viewController.view.frame.width }
    /// What the pane takes of the window.
    var occupiedWidth: CGFloat { item.isCollapsed ? 0 : width }
    var isShown: Bool { mode != .hidden }
    /// A rail, or hidden and a rail once it is back.
    var isRail: Bool { (isShown ? mode : lastVisibleMode) == .compact }

    /// The mode and the width of the last window, once this one has its size.
    func restore() { set(PanelPreferences.mode(name) ?? mode) }

    /// Hidden goes back to the last visible mode; any visible mode hides.
    func toggle() { set(mode == .hidden ? lastVisibleMode : .hidden, animated: true) }

    func set(_ next: PanelMode, animated: Bool = false) {
        willChange?(next)
        isSetting = true
        take(next)
        let wanted = next == .compact ? PanelMode.compactExtent : savedWidth
        if next != .hidden { limit(to: next == .compact ? wanted...wanted : widths) }
        // Behind other windows, or a locked screen, no frame of an animation comes.
        let moves = animated && item.isCollapsed != (next == .hidden) && split.window?.occlusionState.contains(.visible) == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let settle = { [weak self] in
            guard let self else { return }
            self.isSetting = false
            // Another change may have come while the pane was moving.
            if self.mode == next, next != .hidden { self.place(wanted) }
            self.onSettled?()
        }
        guard moves else {
            item.isCollapsed = next == .hidden
            return settle()
        }
        NSAnimationContext.runAnimationGroup { _ in item.animator().isCollapsed = next == .hidden } completionHandler: { MainActor.assumeIsolated(settle) }
        onSettled?()
    }
    private func place(_ wanted: CGFloat) {
        guard abs(width - wanted) > 0.5 else { return }
        split.layoutSubtreeIfNeeded()
        if isLeading { split.setPosition(wanted, ofDividerAt: 0) } else { split.setPosition(split.bounds.width - split.dividerThickness - wanted, ofDividerAt: 1) }
    }
    private func take(_ next: PanelMode) {
        if next != .hidden { lastVisibleMode = next }
        let isOther = mode != next
        mode = next
        PanelPreferences.save(name, mode: next, size: savedWidth)
        if isOther { onMode?(next) }
    }
    private func followSystem() {
        guard !isSetting, item.isCollapsed != (mode == .hidden) else { return }
        let next = item.isCollapsed ? PanelMode.hidden : lastVisibleMode
        willChange?(next)
        take(next)
    }

    /// The divider was let go of. A drag that hid the pane leaves the width as it was.
    func noteWidth() {
        guard mode == .expanded, !item.isCollapsed, widths.contains(width.rounded()), abs(width - savedWidth) > 0.5 else { return }
        savedWidth = width
        PanelPreferences.save(name, mode: mode, size: width)
    }
}

private final class PaneController: NSViewController {
    init(_ content: NSView, above bar: NSView? = nil) {
        super.init(nibName: nil, bundle: nil)
        view = PaneView(content, bar)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// A pane reaches under the toolbar, and its content begins below that. The content is placed, not constrained: what is in a pane
/// has no say in how wide it is.
private final class PaneView: NSView {
    private let content: NSView, bar: NSView?

    init(_ content: NSView, _ bar: NSView?) {
        (self.content, self.bar) = (content, bar)
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        for view in [content, bar].compactMap({ $0 }) {
            view.translatesAutoresizingMaskIntoConstraints = true
            view.autoresizingMask = []
            addSubview(view)
        }
        place()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        place()
    }
    override func layout() {
        super.layout()
        place()
    }
    private func place() {
        let below = bar == nil ? 0 : StatusBarView.barHeight
        bar?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: below)
        content.frame = NSRect(x: 0, y: below, width: bounds.width, height: max(0, bounds.height - safeAreaInsets.top - below))
    }
}

/// Tells when its divider is dragged: `NSSplitView` tracks a drag inside `mouseDown`, which returns when the button is let go of.
final class PanelSplitView: NSSplitView {
    var onDragged: (() -> Void)?
    private(set) var isDragging = false

    override func mouseDown(with event: NSEvent) {
        isDragging = true
        super.mouseDown(with: event)
        isDragging = false
        onDragged?()
    }
}
