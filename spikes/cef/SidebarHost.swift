import AppKit

/// The sidebar and split view stay native while the web editor is committing an edit.
/// Only one structural change may be in flight. Selection changes coalesce in CanvasApp.
@MainActor
final class SidebarHost: NSObject, NSSplitViewDelegate {
    private unowned let app: CanvasApp
    let list = ThumbnailSidebar(frame: .zero)
    let split = NSSplitView()
    private var savedWidth: CGFloat = 210
    private(set) var state: SidebarState?
    private struct Edit {
        let op: String
        let sheet: Int
        let target: Int
        let spread: String
    }
    private var edit: Edit?
    var busy: Bool { edit != nil }
    private var dirtyIDs = Set<String>()
    private var generation = 0
    private(set) var toggleButton: NSButton?

    init(_ app: CanvasApp) {
        self.app = app
        super.init()
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.frame = app.window.contentView!.bounds
        list.frame = NSRect(x: 0, y: 0, width: savedWidth, height: split.bounds.height)
        split.addArrangedSubview(list)
        split.addArrangedSubview(app.canvas)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
        app.canvas.widthAnchor.constraint(greaterThanOrEqualToConstant: 340).isActive = true
        split.setPosition(savedWidth, ofDividerAt: 0)

        list.onSelect = { [weak self] index in self?.navigate(index) }
        list.onMove = { [weak self] from, to in self?.perform("move", sheet: from, target: to) }
        list.onSwap = { [weak self] index in self?.perform("swap", sheet: index) }
        list.onHistory = { [weak self] op in
            guard let self else { return }
            self.perform(op, sheet: self.app.requested)
        }
    }

    func installControls(in content: NSView, menu: NSMenu) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Toggle sidebar")!,
                              target: self, action: #selector(toggle))
        button.bezelStyle = .texturedRounded
        button.toolTip = "Toggle sidebar (⌃⌘S)"
        content.addSubview(button)
        button.translatesAutoresizingMaskIntoConstraints = false
        let view = NSMenu(title: "View")
        let item = view.addItem(withTitle: "Toggle Sidebar", action: #selector(toggle), keyEquivalent: "s")
        item.keyEquivalentModifierMask = [.control, .command]
        item.target = self
        let focus = view.addItem(withTitle: "Focus Sidebar", action: #selector(focus), keyEquivalent: "1")
        focus.target = self
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = view
        toggleButton = button
        return button
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(150, proposedMinimumPosition)
    }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        min(340, splitView.bounds.width - 341, proposedMaximumPosition)
    }
    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
        view === app.canvas
    }

    @objc func toggle() {
        if list.isHidden {
            list.isHidden = false
            split.setPosition(min(savedWidth, split.bounds.width - 341), ofDividerAt: 0)
        } else {
            savedWidth = list.frame.width
            if hasFocus { app.window.makeFirstResponder(app.canvas) }
            list.isHidden = true
        }
        split.adjustSubviews()
        app.window.contentView?.layoutSubtreeIfNeeded()
        app.placeBrowser()
    }

    var hasFocus: Bool {
        (app.window.firstResponder as? NSView)?.isDescendant(of: list) == true
    }

    @objc func focus() {
        if list.isHidden { toggle() }
        list.focusList()
    }

    func accept(_ next: SidebarState?) {
        if let next { state = next }
        sync()
    }

    func sync() {
        guard let state, state.ids.count == app.canvas.document.sheets.count else { return }
        list.update(items: app.canvas.document.sheets, ids: state.ids, selection: app.requested,
                    movable: state.movable, swappable: state.swappable, busy: busy,
                    canUndo: state.canUndo, canRedo: state.canRedo)
    }

    func navigate(_ index: Int, animated: Bool = false) {
        guard !busy, app.canvas.document.sheetFrames.indices.contains(index) else { sync(); return }
        app.select(index)
        app.canvas.focusSheetForEditing(index, animated: animated)
        list.focusList()
    }

    func perform(_ op: String, sheet: Int, target: Int? = nil) {
        guard !busy, let state, state.ids.indices.contains(sheet), state.ids.indices.contains(target ?? sheet) else { return }
        edit = Edit(op: op, sheet: sheet, target: target ?? sheet, spread: state.ids[sheet])
        app.settling?.cancel()
        sync()
        app.advance()
    }

    func sendEdit() {
        guard let edit else { return }
        app.send("sidebar", edit.sheet, extra: ["op": edit.op, "target": edit.target, "spread": edit.spread])
    }

    func fail(_ message: String) {
        edit = nil
        sync()
        app.report(message)
        NSSound.beep()
    }

    func receive(_ reply: Reply) {
        guard let previous = state, let edit else { return }
        guard let next = reply.sidebar, let urls = reply.previews, let selected = reply.sheet,
              next.ids.indices.contains(selected), next.ids.count == urls.count,
              Set(previous.ids) == Set(next.ids), previous.ids.count == next.ids.count,
              previous.ids.count == app.canvas.document.sheets.count else {
            fail(reply.error ?? "Inconsistent sidebar response")
            app.advance()
            return
        }
        // Keep artwork attached to stable spread IDs. Page numbers and template
        // output can change when a spread changes position, so refresh that range.
        let old = Dictionary(uniqueKeysWithValues: zip(previous.ids, app.canvas.document.sheets))
        for (index, id) in next.ids.enumerated() where previous.ids[index] != id || old[id]?.isReadable != true {
            dirtyIDs.insert(id)
        }
        dirtyIDs.insert(next.ids[selected])
        if edit.op == "swap" { dirtyIDs.insert(edit.spread) }
        state = next
        self.edit = nil
        app.previewURLs = urls
        app.currentRevision = app.revision(ofPreviewURL: urls[selected])
        app.requested = selected
        app.canvas.document.selection = selected
        let before = app.canvas.document.sheets.map(\.id)
        app.showItems(next.ids.map { old[$0]! })
        // Slide the sheets to their new places and scroll, instead of jumping.
        app.canvas.document.animateReorder(from: before)
        navigate(selected, animated: true)
        refresh(urls, ids: next.ids, first: selected)
    }

    func previewReady(_ index: Int) {
        if let state, state.ids.indices.contains(index) { dirtyIDs.remove(state.ids[index]) }
        sync()
    }

    private func refresh(_ urls: [String], ids: [String], first: Int) {
        generation += 1
        let token = generation
        let previous = app.previewTask
        previous?.cancel()
        app.previewTask = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            defer { if token == self.generation { self.app.previewTask = nil } }
            let dirty = Set(ids.indices.filter { self.dirtyIDs.contains(ids[$0]) })
            guard !dirty.isEmpty else { return }
            do {
                try await self.app.generatePreviews(urls, first: first, refreshing: dirty)
            } catch is CancellationError {
            } catch { self.app.report("Preview refresh failed: \(error.localizedDescription)") }
        }
    }
}
