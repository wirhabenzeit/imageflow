import AppKit
import ImageFlowMacViews
import ImageFlowUI

/// The place of the asset strip below the canvas: its height, its mode, and how it slides and is dragged from one to another. The side panes have theirs in `SidePane`.
/// What is in the strip, and what is done with it, is the window's (`BookWindowController.connectAssetStrip`).
@MainActor
final class AssetStripController: NSObject, NSMenuItemValidation {
    let strip: AssetStripView
    /// The strip's top edge, dragged to pass the strip through its modes like a split view divider.
    let edge = PanelEdgeView()
    private let column: NSView, canvas: NSView
    private let workspace: BookWorkspace

    /// The compact or hidden strip's height, and the one an expanded strip is dragged to: less than a window's own size, so that a
    /// small window shortens the strip and not the strip the window.
    private let height: NSLayoutConstraint, wanted: NSLayoutConstraint
    /// Zero, or how far the strip is below the column's bottom while it slides in or out.
    private let bottom: NSLayoutConstraint
    private let glide = PanelGlide()
    /// How much of its full form the strip has, from 0 as the compact row. Between the two only while it turns from one into the other.
    private var opening: CGFloat = 1
    private var isTurning = false
    private(set) var isDragged = false
    /// While the strip's edge is dragged: the height that the window gave it before, nil for the usual one.
    private var heightBeforeDrag: CGFloat?
    /// The mode the status bar's toggle and ⌥⌘3 bring a hidden strip back to.
    private var lastVisibleMode = PanelMode.expanded

    /// The strip has another mode, or was set to the one it has.
    var onMode: (() -> Void)?
    /// The user has arranged the window anew.
    var onLayout: (() -> Void)?
    /// The canvas has another height.
    var onResized: (() -> Void)?

    /// Whether it may move as it opens and closes.
    var slides: Bool

    /// Both are in the column: the canvas takes whatever the strip leaves, and the strip keeps its height while open.
    init(strip: AssetStripView, below canvas: NSView, in column: NSView, workspace: BookWorkspace, slides: Bool) {
        (self.strip, self.canvas, self.column, self.workspace, self.slides) = (strip, canvas, column, workspace, slides)
        height = strip.heightAnchor.constraint(equalToConstant: AssetStripView.stripHeight)
        wanted = strip.heightAnchor.constraint(equalToConstant: AssetStripView.stripHeight)
        wanted.priority = NSLayoutConstraint.Priority(480)
        bottom = strip.bottomAnchor.constraint(equalTo: column.bottomAnchor)
        super.init()
        edge.translatesAutoresizingMaskIntoConstraints = false
        column.addSubview(edge, positioned: .above, relativeTo: nil)
        edge.onDrag = { [weak self] extent, ended in self?.dragged(to: extent, ended: ended) }
        edge.extentOrigin = { [weak column] in column?.convert(NSPoint.zero, to: nil).y ?? 0 }
        edge.onStep = { [weak self] up in
            guard let self else { return }
            move(to: PanelMode.stepped(from: shownHeight, up: up, by: PanelEdgeView.step, minimum: AssetStripView.minimumHeight, compact: AssetStripView.compactHeight))
        }
        edge.onPlace = { [weak self] in self?.move(to: $0 ?? AssetStripView.stripHeight) }
        edge.place = { [weak self] in
            guard let self else { return (0, 0, "") }
            let height = shownHeight
            return (height, min(AssetStripView.maximumHeight, column.bounds.height / 2), mode == .expanded ? "\(Int(height.rounded())) points high" : mode.title)
        }
        NSLayoutConstraint.activate([
            canvas.bottomAnchor.constraint(equalTo: strip.topAnchor),
            strip.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            bottom,
            wanted,
            strip.heightAnchor.constraint(lessThanOrEqualTo: column.heightAnchor, multiplier: 0.5),

            // A few points either side of the strip's top edge; along the column's bottom while hidden.
            edge.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            edge.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            edge.centerYAnchor.constraint(equalTo: strip.topAnchor),
            edge.heightAnchor.constraint(equalToConstant: 8),
        ])
    }

    /// How the strip shows: expanded (the control bar and the tiles), compact (one row of small tiles) or
    /// hidden. Expanded by default, so the book's assets are visible at once. The workspace has it, for all that show or ask for it.
    private(set) var mode: PanelMode {
        get { workspace.assetsMode }
        set { if workspace.assetsMode != newValue { workspace.assetsMode = newValue } }
    }

    /// Hides the strip, or brings a hidden one back in its last visible mode.
    func toggle() { set(mode == .hidden ? lastVisibleMode : .hidden, animated: true) }

    // The commands of the menu bar.
    @objc func toggleAssetStrip(_ sender: Any?) { toggle() }
    @objc func chooseAssetsMode(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? PanelMode else { return }
        set(mode, animated: true)
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(chooseAssetsMode(_:)): item.state = item.representedObject as? PanelMode == mode ? .on : .off
        case #selector(toggleAssetStrip(_:)): item.title = mode == .hidden ? "Show Assets" : "Hide Assets"
        default: break
        }
        return true
    }

    var isSliding: Bool { glide.isRunning }
    private var canSlide: Bool { slides && PanelMotion.isOn(in: column.window) }

    /// Shows the strip in `next`: its full height with the control bar, one row of small tiles, or nothing.
    /// Only the canvas gives up the room for it. `animated` slides it as the side panels do (`PanelMotion`).
    func set(_ next: PanelMode, animated: Bool = false) {
        let shown = strip.isHidden ? 0 : max(0, strip.frame.height - bottom.constant)
        let isSliding = animated && next != mode && canSlide
        if isSliding, next != .hidden, !strip.isHidden, (next == .compact) != strip.compact {
            isTurning = true
            strip.turns(opening, to: strip.frame.height)
        }
        if next != .hidden { lastVisibleMode = next }
        mode = next
        if next != .hidden || !isSliding { strip.isHidden = next == .hidden }
        // One that slides out keeps its look until it is gone.
        if next != .hidden || !isSliding { strip.compact = next == .compact }
        // The strip's tiles may hold keyboard focus; collapsing hands it back to the canvas.
        if next == .hidden, let window = column.window, let responder = window.firstResponder as? NSView, responder.isDescendant(of: strip) {
            _ = window.makeFirstResponder(canvas)
        }
        onLayout?()
        if isSliding { slide(from: shown) } else { settle() }
        onMode?()
    }

    /// As a layout has it. `height`: of the expanded strip, nil for the usual one.
    func show(_ mode: PanelMode, height: Double?) {
        workspace.assetsHeight = height.flatMap { $0.isFinite ? AssetStripView.bounded($0) : nil }
        set(mode)
    }
    /// The height that a beta of 1.2 kept with the book, for a window without one of its own. It is no choice that the user makes now, so the next new window does not get it.
    func adopt(_ earlier: Double?) {
        guard let earlier, earlier.isFinite, workspace.assetsHeight == nil else { return }
        expand(to: earlier)
    }

    /// The height of the strip in this mode: an expanded one has that which the window gives it.
    private func points(in mode: PanelMode) -> CGFloat {
        switch mode { case .expanded: AssetStripView.bounded(workspace.assetsHeight); case .compact: AssetStripView.compactHeight; case .hidden: 0 }
    }
    /// Where it slides to, if it does: the next step goes on from there.
    private var shownHeight: CGFloat { mode == .hidden ? 0 : glide.isRunning ? target : strip.frame.height }
    private var target: CGFloat { min(points(in: mode), (column.bounds.height / 2).rounded(.down)) }

    /// The expanded strip gets another height: its tiles follow, and the canvas takes the difference, by the same resize as a window's (C-14).
    private func expand(to height: CGFloat) {
        let height = AssetStripView.bounded(height)
        guard workspace.assetsHeight != height else { return }
        strip.tiles.holdCentre()
        workspace.assetsHeight = height
        // One that slides asks for the height with every frame.
        guard mode == .expanded, !glide.isRunning else { return }
        place()
        onResized?()
    }
    private func place() {
        let points = points(in: mode)
        (height.constant, wanted.constant) = (points, points)
        // In this order when both change: never two at once.
        if mode == .expanded { height.isActive = false; wanted.isActive = true }
        else { wanted.isActive = false; height.isActive = true }
        bottom.constant = 0
        edge.moved()
    }

    private func settle() {
        glide.stop()
        opening = strip.compact ? 0 : 1
        if isTurning {
            isTurning = false
            strip.turns(nil)
        }
        column.clipsToBounds = false
        place()
        onResized?()
    }

    /// Slides the strip from `shown` points above the column's bottom to its place in the new mode. One that opens or closes moves as a whole, out of the column's bottom or into it; any other
    /// gets higher or lower, and turns into the compact row or back on the way (`AssetStripView.turns`). The canvas follows each step as it follows a resize of the window.
    private func slide(from shown: CGFloat) {
        let isLeaving = mode == .hidden, full = max(shown, strip.frame.height)
        let below = shown > 0 ? bottom.constant : target, start = opening, end: CGFloat = strip.compact ? 0 : 1
        column.clipsToBounds = true
        wanted.isActive = false
        let place: (CGFloat, CGFloat) -> Void = { [weak self] points, part in
            guard let self else { return }
            bottom.constant = below + ((isLeaving ? full : 0) - below) * part
            height.constant = points + bottom.constant
            // One that was turning leaves as far as it came.
            guard isTurning, !isLeaving else { return }
            opening = start + (end - start) * part
            strip.turns(opening, to: target)
        }
        place(shown, 0)
        height.isActive = true
        column.window?.contentView?.layoutSubtreeIfNeeded()
        glide.run(in: column, from: shown, to: { [weak self] in self?.target ?? shown }, place: place) { [weak self] in
            guard let self else { return }
            strip.isHidden = mode == .hidden
            strip.compact = mode == .compact
            settle()
        }
    }

    /// A drag of the strip's top edge to `extent` above the column's bottom: the strip follows it down to its least height, and
    /// then slides to the compact row and to nothing (`PanelMode.dragged`). One that ends there leaves the height as it was, for
    /// when the strip is expanded again.
    private func dragged(to extent: CGFloat, ended: Bool) {
        let (next, points) = PanelMode.dragged(extent: extent, minimum: AssetStripView.minimumHeight, compact: AssetStripView.compactHeight)
        if !isDragged { (isDragged, heightBeforeDrag) = (true, workspace.assetsHeight) }
        defer { if ended { (isDragged, heightBeforeDrag) = (false, nil) } }
        if next == .expanded { expand(to: min(points, column.bounds.height / 2)) } else { workspace.assetsHeight = heightBeforeDrag }
        if next != mode { set(next, animated: true) }
        if ended { onLayout?() }
    }
    /// The edge is put somewhere by its keys, by VoiceOver or by a double click: the strip slides there, also from one height to another.
    private func move(to extent: CGFloat) {
        let shown = strip.isHidden ? 0 : strip.frame.height - bottom.constant, before = mode
        dragged(to: extent, ended: true)
        if mode == .expanded, before == .expanded, canSlide, !glide.isRunning { slide(from: shown) }
        column.window?.contentView?.layoutSubtreeIfNeeded()
    }
}

/// A thin horizontal edge that resizes like a split view divider: the up-down cursor over it, and a drag that
/// reports the pointer's height above `extentOrigin` (a window y) until mouse up. For VoiceOver it is the splitter that a divider of a split view is, which can be moved by steps; with the
/// keyboard it is reached where macOS lets Tab go to every control, and moved by the up and down arrows. Home and a double click give the panel its usual height.
final class PanelEdgeView: NSView {
    /// How far the arrow keys and VoiceOver move it at a time.
    static let step: CGFloat = 20

    var onDrag: ((CGFloat, Bool) -> Void)?
    var extentOrigin: (() -> CGFloat)?
    var onStep: ((_ up: Bool) -> Void)?
    /// nil: where it is in a new window.
    var onPlace: ((CGFloat?) -> Void)?
    /// How high the panel is and can be, and that in words.
    var place: () -> (extent: CGFloat, most: CGFloat, words: String) = { (0, 0, "") }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        // That of the line, as a split view has it.
        setAccessibilityOrientation(.horizontal)
        setAccessibilityLabel("Height of the assets")
        setAccessibilityHelp("Moves the edge between the canvas and the assets.")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }

    // MARK: Without a pointer

    override func accessibilityValue() -> Any? { NSNumber(value: Double(place().extent.rounded())) }
    override func accessibilityValueDescription() -> String? { place().words }
    override func accessibilityMinValue() -> Any? { NSNumber(value: 0) }
    override func accessibilityMaxValue() -> Any? { NSNumber(value: Double(place().most.rounded())) }
    override func setAccessibilityValue(_ value: Any?) { if let value = value as? NSNumber { onPlace?(CGFloat(value.doubleValue)) } }
    override func accessibilityPerformIncrement() -> Bool { step(up: true) }
    override func accessibilityPerformDecrement() -> Bool { step(up: false) }
    private func step(up: Bool) -> Bool {
        onStep?(up)
        return onStep != nil
    }
    /// It is somewhere else, whoever moved it.
    func moved() { NSAccessibility.post(element: self, notification: .valueChanged) }

    /// A click leaves the keys where they are.
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled && NSApp.currentEvent?.type != .leftMouseDown }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { bounds.fill() }
    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .upArrow: onStep?(true)
        case .downArrow: onStep?(false)
        case .home: onPlace?(nil)
        default: super.keyDown(with: event)
        }
    }

    // MARK: The pointer

    /// How far from the edge itself the pointer took hold of it: a press alone moves nothing.
    private var hold: CGFloat = 0
    private var isDragged = false

    override func mouseDown(with event: NSEvent) {
        (hold, isDragged) = (event.locationInWindow.y - convert(NSPoint(x: 0, y: bounds.midY), to: nil).y, false)
    }

    override func mouseDragged(with event: NSEvent) {
        isDragged = true
        report(event, ended: false)
    }

    override func mouseUp(with event: NSEvent) {
        if isDragged { report(event, ended: true) } else if event.clickCount == 2 { onPlace?(nil) }
        (hold, isDragged) = (0, false)
    }

    private func report(_ event: NSEvent, ended: Bool) {
        guard let origin = extentOrigin?() else { return }
        onDrag?(event.locationInWindow.y - hold - origin, ended)
    }
}
