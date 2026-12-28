import AppKit
import ImageFlowUI

extension AssetKind {
    /// What a tile of the strip has on the pasteboard while it is dragged: its kind and its ID. A type of its own, so that no text field takes it.
    static let pasteboardType = NSPasteboard.PasteboardType("ch.wirhabenzeit.imageflow.asset")
    func pasteboardText(_ id: String) -> String { rawValue + ":" + id }
}

public struct DraggedAsset: Equatable {
    public let kind: AssetKind, id: String

    public init(kind: AssetKind, id: String) {
        self.kind = kind
        self.id = id
    }

    static func all(_ pasteboard: NSPasteboard) -> [DraggedAsset] {
        (pasteboard.pasteboardItems ?? []).compactMap { item in
            guard let parts = item.string(forType: AssetKind.pasteboardType)?.split(separator: ":", maxSplits: 1), parts.count == 2,
                  let kind = AssetKind(rawValue: String(parts[0])) else { return nil }
            return DraggedAsset(kind: kind, id: String(parts[1]))
        }
    }
}

/// The photo or text in a box of the live sheet, dragged out of it.
public struct DraggedContent: Codable, Equatable {
    static let pasteboardType = NSPasteboard.PasteboardType("ch.wirhabenzeit.imageflow.box")
    public let isPhoto: Bool, source: String, spread: String, page: String?, box: String

    public init(isPhoto: Bool, source: String, spread: String, page: String?, box: String) {
        self.isPhoto = isPhoto
        self.source = source
        self.spread = spread
        self.page = page
        self.box = box
    }

    public var pasteboardItem: NSPasteboardItem {
        let item = NSPasteboardItem()
        if let data = try? JSONEncoder().encode(self) { item.setData(data, forType: Self.pasteboardType) }
        return item
    }
}

/// What is dragged over the canvas.
public enum CanvasDrag {
    /// Tiles of the strip.
    case assets([DraggedAsset])
    case content(DraggedContent)
    case files(DroppedFiles)

    /// `accept`: the extensions that the template's file parameters take.
    init?(_ pasteboard: NSPasteboard, accept: [String]) {
        let assets = DraggedAsset.all(pasteboard)
        if !assets.isEmpty { self = .assets(assets) }
        else if let data = pasteboard.data(forType: DraggedContent.pasteboardType), let content = try? JSONDecoder().decode(DraggedContent.self, from: data) { self = .content(content) }
        else if let files = DroppedFiles(pasteboard, accept: accept) { self = .files(files) }
        else { return nil }
    }
}

/// Who places what is dragged onto the canvas. Points are of the window.
@MainActor
public protocol CanvasDropTarget: AnyObject {
    /// The extensions of the files that the book takes besides photos and texts.
    var acceptedFileTypes: [String] { get }
    /// Asked again and again while the pointer is there: what a drop would do, and with how many items.
    func canvasDragged(_ drag: CanvasDrag, at point: NSPoint, _ info: NSDraggingInfo) -> (operation: NSDragOperation, count: Int)
    func canvasDragLeft()
    func canvasDropped(_ drag: CanvasDrag, at point: NSPoint) -> Bool
}

/// The canvas takes the drags for all that lies in it, and beside its sheets: the live editor's view, which draws off screen, registers for none.
extension CanvasScrollView {
    /// Of the view, in points, that a drag scrolls at.
    static let dropEdge: CGFloat = 48

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        drops.forget()
        return draggingUpdated(sender)
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let drag = drag(sender), let dropTarget else { return [] }
        scrollAtEdge(sender.draggingLocation)
        let answer = dropTarget.canvasDragged(drag, at: sender.draggingLocation, sender)
        if !answer.operation.isEmpty { sender.numberOfValidItemsForDrop = answer.count }
        return answer.operation
    }

    /// Also while the pointer rests: the canvas scrolls on at its edges.
    public override func wantsPeriodicDraggingUpdates() -> Bool { true }

    public override func draggingExited(_ sender: NSDraggingInfo?) { dragLeft() }
    public override func draggingEnded(_ sender: NSDraggingInfo) { dragLeft() }

    public override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let drag = drag(sender) else { return false }
        return dropTarget?.canvasDropped(drag, at: sender.draggingLocation) ?? false
    }

    private func drag(_ info: NSDraggingInfo) -> CanvasDrag? { drops.read(info) { CanvasDrag($0, accept: dropTarget?.acceptedFileTypes ?? []) } }

    private func dragLeft() {
        edgeScroll = nil
        dropTarget?.canvasDragLeft()
    }

    /// Whether a point of the window is where a drag scrolls the canvas: -1 at the top, 1 at the bottom, 0 elsewhere.
    public func dropEdge(at point: NSPoint) -> CGFloat {
        let y = convert(point, from: nil).y, depth = isFlipped ? y : bounds.height - y
        return depth < Self.dropEdge ? -1 : depth > bounds.height - Self.dropEdge ? 1 : 0
    }

    /// Near the top or bottom the canvas scrolls, so that another sheet can be reached. Not at once: a drag from the strip comes in over the lower edge.
    private func scrollAtEdge(_ point: NSPoint) {
        let clip = contentView, direction = dropEdge(at: point)
        guard direction != 0 else { return edgeScroll = nil }
        let now = ProcessInfo.processInfo.systemUptime
        guard let since = edgeScroll, since.direction == direction else { return edgeScroll = (direction, now, now) }
        edgeScroll?.last = now
        guard now - since.entered > 0.35 else { return }
        let step = direction * 700 * CGFloat(min(0.1, now - since.last))
        let origin = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: step)).origin
        guard origin != clip.bounds.origin else { return }
        clip.scroll(to: origin)
        reflectScrolledClipView(clip)
    }
}

/// What is dragged out of a box begins here once it leaves its sheet.
extension CanvasScrollView: NSDraggingSource {
    public func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { context == .withinApplication ? .move : [] }
    public func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { onContentDragEnded?() }
}

/// The outline of what would get a drop (a box, or the whole sheet), and of what the open editor edits. It lies over the live editor as well as over a preview.
public final class BoxOutlineView: NSView {
    /// What is edited has its outline around it, so that it covers none of it; a white line beside it shows it on a photo as well.
    var isEdited = false
    /// How far that outline reaches out of the box, on the screen.
    public static let editedOutset: CGFloat = 3
    public override var isFlipped: Bool { true }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    public override func draw(_ dirtyRect: NSRect) {
        // As thick at every zoom.
        let point = 1 / max(0.05, enclosingScrollView?.magnification ?? 1)
        if isEdited {
            for (color, width, inset) in [(NSColor.white.withAlphaComponent(0.9), 1, 0.5), (.controlAccentColor, 2, 2)] as [(NSColor, CGFloat, CGFloat)] {
                let path = NSBezierPath(rect: bounds.insetBy(dx: inset * point, dy: inset * point))
                path.lineWidth = width * point
                color.setStroke()
                path.stroke()
            }
            return
        }
        let width = 3 * point, path = NSBezierPath(rect: bounds.insetBy(dx: width / 2, dy: width / 2))
        NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
        path.fill()
        path.lineWidth = width
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }
}

extension SheetDocumentView {
    /// The sheet that would get what is dragged over it, and the box of it, in parts of the sheet's size.
    public struct DropHighlight: Equatable {
        public let sheet: Int, box: CGRect?

        public init(sheet: Int, box: CGRect?) {
            self.sheet = sheet
            self.box = box
        }
    }

    func showDrop() {
        guard let drop, sheetFrames.indices.contains(drop.sheet) else {
            dropOutline?.removeFromSuperview()
            dropOutline = nil
            return
        }
        let frame = sheetFrames[drop.sheet], outline = dropOutline ?? BoxOutlineView()
        dropOutline = outline
        outline.frame = drop.box.map { Self.place($0, in: frame) } ?? frame
        outline.needsDisplay = true
        // On top, also of a live editor that came meanwhile.
        if subviews.last !== outline { addSubview(outline, positioned: .above, relativeTo: nil) }
    }

    private static func place(_ box: CGRect, in frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + box.minX * frame.width, y: frame.minY + box.minY * frame.height, width: box.width * frame.width, height: box.height * frame.height)
    }

    /// The outline of what the open editor edits, after it, the sheets or the zoom changed.
    func showEdited() {
        guard let edited, let box = edited.box, edited.sheet == selection, sheetFrames.indices.contains(edited.sheet), sheetFrames[edited.sheet].width > 0, !isAnimatingReorder else {
            editedOutline?.isHidden = true
            return
        }
        let outline = editedOutline ?? BoxOutlineView()
        editedOutline = outline
        outline.isEdited = true
        outline.isHidden = false
        let outset = BoxOutlineView.editedOutset / max(0.05, enclosingScrollView?.magnification ?? 1)
        let frame = Self.place(box, in: sheetFrames[edited.sheet]).insetBy(dx: -outset, dy: -outset)
        if outline.frame != frame {
            outline.frame = frame
            outline.needsDisplay = true
        }
        if outline.superview == nil { addSubview(outline) }
    }
}
