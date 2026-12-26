import AppKit
import ImageFlowUI

/// The panes of a book's window. The system's sidebar has its whole height, beside the toolbar and the status bar. Those two go across
/// the rest: the canvas with the asset panel, and the system's inspector, which are between them.
@MainActor
final class WindowSplit: NSSplitViewController {
    /// The bar of the asset panel needs this much, too.
    static let minimumCanvasWidth: CGFloat = 400
    let sidebar, inspector: SidePane
    /// The canvas and the Inspector, above the status bar. This controller's own split view has the sidebar and everything beside it.
    private let inner = NSSplitViewController()
    /// The split view whose divider is that of a side pane; each has the one.
    var sidebarSplit: NSSplitView { splitView }
    var inspectorSplit: NSSplitView { inner.splitView }
    /// The divider of a side pane is being dragged, or has been let go of.
    var onDrag: (() -> Void)?

    init(sidebar list: NSView, content: NSView, statusBar: NSView, inspector pane: NSView) {
        let besideSidebar = PanelSplitView(), besideInspector = PanelSplitView()
        for split in [besideSidebar, besideInspector] { (split.isVertical, split.dividerStyle) = (true, .thin) }
        sidebar = SidePane("sidebar", NSSplitViewItem(sidebarWithViewController: PaneController(list)), in: besideSidebar, isLeading: true, widths: 180...340, usual: 220)
        inspector = SidePane("inspector", NSSplitViewItem(inspectorWithViewController: PaneController(pane)), in: besideInspector, isLeading: false, widths: 240...360, usual: 280)
        super.init(nibName: nil, bundle: nil)
        (splitView, inner.splitView) = (besideSidebar, besideInspector)
        for split in [besideSidebar, besideInspector] {
            split.onDragged = { [weak self] in
                for pane in [self?.sidebar, self?.inspector] { pane?.noteWidth() }
                self?.onDrag?()
            }
            NotificationCenter.default.addObserver(self, selector: #selector(panesResized(_:)), name: NSSplitView.didResizeSubviewsNotification, object: split)
        }
        let canvas = NSSplitViewItem(viewController: PaneController(content))
        inner.splitViewItems = [canvas, inspector.item]

        let host = NSViewController()
        host.view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        host.addChild(inner)
        for view in [inner.view, statusBar] {
            view.translatesAutoresizingMaskIntoConstraints = false
            host.view.addSubview(view)
            view.leadingAnchor.constraint(equalTo: host.view.leadingAnchor).isActive = true
            view.trailingAnchor.constraint(equalTo: host.view.trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            // The window's content reaches under its toolbar, for the sidebar.
            inner.view.topAnchor.constraint(equalTo: host.view.safeAreaLayoutGuide.topAnchor),
            inner.view.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            statusBar.bottomAnchor.constraint(equalTo: host.view.bottomAnchor),
        ])
        let rest = NSSplitViewItem(viewController: host)
        for item in [canvas, rest] {
            item.minimumThickness = Self.minimumCanvasWidth
            item.holdingPriority = .defaultLow
        }
        splitViewItems = [sidebar.item, rest]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// What a window needs to show all of it.
    var minimumWidth: CGFloat { sidebar.widths.lowerBound + Self.minimumCanvasWidth + inspector.widths.lowerBound + 2 * splitView.dividerThickness }

    @objc private func panesResized(_ note: Notification) {
        if (note.object as? PanelSplitView)?.isDragging == true { onDrag?() }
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
        split.setPosition(isLeading ? wanted : split.bounds.width - split.dividerThickness - wanted, ofDividerAt: 0)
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
    init(_ content: NSView) {
        super.init(nibName: nil, bundle: nil)
        view = PaneView(content)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// The sidebar's pane reaches under the title bar, and its content begins below that. The content is placed, not constrained: what is
/// in a pane has no say in how wide it is.
private final class PaneView: NSView {
    private let content: NSView

    init(_ content: NSView) {
        self.content = content
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        content.translatesAutoresizingMaskIntoConstraints = true
        content.autoresizingMask = []
        addSubview(content)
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
        content.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - safeAreaInsets.top))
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
