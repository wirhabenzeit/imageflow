import AppKit

/// What is dragged from the strip onto the canvas. Over the live editor its page finds the box, shows it and places what is dropped, as Electron's canvas does.
/// Another sheet is only a picture here: dropped there, the sheet is selected, as in Electron, and gets the drop once it is live.
extension BookWindowController: CanvasDropTarget {
    struct QueuedDrop {
        let kind: AssetKind
        let id: String
        let sheet: Int
        /// As parts of the sheet's size.
        let place: CGPoint
    }

    func canvasDragged(_ kind: AssetKind, _ id: String, at point: NSPoint) -> Bool {
        guard acceptsEdits, kind != .file else { return false }
        if let inPage = pointInEditor(point) {
            dropHighlight(nil)
            return dragBridge.moved(kind: kind, id: id, to: inPage)
        }
        dragBridge.left()
        let sheet = sheetPlace(point)?.sheet
        dropHighlight(sheet)
        return sheet != nil
    }

    func canvasDragLeft() {
        dropHighlight(nil)
        dragBridge.left()
    }

    func canvasDropped(_ kind: AssetKind, _ id: String, at point: NSPoint) -> Bool {
        dropHighlight(nil)
        guard acceptsEdits, kind != .file else { return false }
        if let inPage = pointInEditor(point) {
            dragBridge.drop(kind: kind, id: id, at: inPage) { _ in }
            return true
        }
        guard let (sheet, place) = sheetPlace(point) else { return false }
        select(sheet)
        guard coordinator.requested == sheet else {
            NSSound.beep()
            return false
        }
        queuedDrop = QueuedDrop(kind: kind, id: id, sheet: sheet, place: place)
        deliverDropIfReady()
        return true
    }

    func deliverDropIfReady() {
        guard let drop = queuedDrop, editorShowsSheet, pending == nil, requested == drop.sheet, let browser else { return }
        queuedDrop = nil
        let point = NSPoint(x: drop.place.x * browser.bounds.width, y: drop.place.y * browser.bounds.height)
        dragBridge.drop(kind: drop.kind, id: drop.id, at: point) { _ in }
    }

    /// The sheet that a click or a drop waits for does not become live, or another one is wanted.
    func forgetQueued() {
        queuedClick = nil
        guard queuedDrop != nil else { return }
        queuedDrop = nil
        report("What you dropped was not placed.")
        NSSound.beep()
    }

    private func sheetPlace(_ point: NSPoint) -> (sheet: Int, place: CGPoint)? {
        let document = canvas.document, inside = document.convert(point, from: nil)
        guard let sheet = document.sheetFrames.firstIndex(where: { $0.contains(inside) }) else { return nil }
        let frame = document.sheetFrames[sheet]
        return (sheet, CGPoint(x: (inside.x - frame.minX) / frame.width, y: (inside.y - frame.minY) / frame.height))
    }

    private func dropHighlight(_ sheet: Int?) {
        if canvas.document.dropSheet != sheet { canvas.document.dropSheet = sheet }
    }
}
