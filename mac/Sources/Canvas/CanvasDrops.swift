import AppKit

extension AssetKind {
    /// What a tile of the strip has on the pasteboard while it is dragged: its kind and its ID. A type of its own, so that no text field takes it.
    static let pasteboardType = NSPasteboard.PasteboardType("ch.wirhabenzeit.imageflow.asset")
    func pasteboardText(_ id: String) -> String { rawValue + ":" + id }

    static func dragged(_ pasteboard: NSPasteboard) -> (kind: AssetKind, id: String)? {
        guard let parts = pasteboard.string(forType: pasteboardType)?.split(separator: ":", maxSplits: 1), parts.count == 2,
              let kind = AssetKind(rawValue: String(parts[0])) else { return nil }
        return (kind, String(parts[1]))
    }
}

/// Who places what is dragged from the strip onto the canvas. Points are of the window.
@MainActor
protocol CanvasDropTarget: AnyObject {
    /// Asked again and again while the pointer is there: whether a drop would be taken.
    func canvasDragged(_ kind: AssetKind, _ id: String, at point: NSPoint) -> Bool
    func canvasDragLeft()
    func canvasDropped(_ kind: AssetKind, _ id: String, at point: NSPoint) -> Bool
}

/// The canvas takes the drags of the strip for all that lies in it: the live editor's view, which draws off screen, registers for none.
extension SheetDocumentView {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let asset = AssetKind.dragged(sender.draggingPasteboard) else { return [] }
        scrollAtEdge(sender.draggingLocation)
        return dropTarget?.canvasDragged(asset.kind, asset.id, at: sender.draggingLocation) == true ? .copy : []
    }

    /// Also while the pointer rests: the live editor answers a moment later, and the canvas scrolls on at its edges.
    override func wantsPeriodicDraggingUpdates() -> Bool { true }

    override func draggingExited(_ sender: NSDraggingInfo?) { dragLeft() }
    override func draggingEnded(_ sender: NSDraggingInfo) { dragLeft() }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let asset = AssetKind.dragged(sender.draggingPasteboard) else { return false }
        return dropTarget?.canvasDropped(asset.kind, asset.id, at: sender.draggingLocation) ?? false
    }

    private func dragLeft() {
        edgeScroll = nil
        dropTarget?.canvasDragLeft()
    }

    /// Near the top or bottom the canvas scrolls, so that another sheet can be reached. Not at once: a drag from the strip comes in over the lower edge.
    private func scrollAtEdge(_ point: NSPoint) {
        guard let scrollView = enclosingScrollView else { return }
        let clip = scrollView.contentView, y = scrollView.convert(point, from: nil).y, height = scrollView.bounds.height, reach: CGFloat = 48
        let depth = scrollView.isFlipped ? y : height - y
        let direction: CGFloat = depth < reach ? -1 : depth > height - reach ? 1 : 0
        guard direction != 0 else { return edgeScroll = nil }
        let now = ProcessInfo.processInfo.systemUptime
        guard let since = edgeScroll, since.direction == direction else { return edgeScroll = (direction, now, now) }
        edgeScroll?.last = now
        guard now - since.entered > 0.35 else { return }
        let step = direction * 700 * CGFloat(min(0.1, now - since.last))
        let origin = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: step)).origin
        guard origin != clip.bounds.origin else { return }
        clip.scroll(to: origin)
        scrollView.reflectScrolledClipView(clip)
    }
}
