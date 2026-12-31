import AppKit
import ImageFlowBookCore

/// Which page of the selected sheet is meant.
public struct PageOutline: Equatable {
    public let side: PageSide
    /// Whether each page has a layout of its own: the panels are about the selected one then.
    public let isSplit: Bool
    public init(side: PageSide, isSplit: Bool) { (self.side, self.isSplit) = (side, isSplit) }
}

/// The outline of the selected page, over the live editor as well as over a preview.
public final class PageOutlineView: NSView {
    static let outset: CGFloat = 6
    /// How much of its colour the outline of a page or sheet keeps while something on it is outlined.
    static let behind: CGFloat = 0.35
    var outline: PageOutline? { didSet { if oldValue != outline { needsDisplay = true } } }
    /// Whether something on the page is outlined, which is then what the panels are about.
    var isBehind = false { didSet { if oldValue != isBehind { needsDisplay = true } } }
    /// The canvas's points to one on screen, once zoomed in: the outline stays as thick, and as close to the page.
    var unit: CGFloat = 1 { didSet { if oldValue != unit { needsDisplay = true } } }
    public override var isFlipped: Bool { true }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override func draw(_ dirtyRect: NSRect) {
        guard let outline else { return }
        let sheet = bounds.insetBy(dx: Self.outset, dy: Self.outset)
        func half(_ side: PageSide) -> NSRect { NSRect(x: side == .left ? sheet.minX : sheet.midX, y: sheet.minY, width: sheet.width / 2, height: sheet.height) }
        let page = half(outline.side), accent = NSColor.controlAccentColor.withAlphaComponent(isBehind ? Self.behind : 1)
        guard outline.isSplit else {
            // One layout has the whole spread, whose outline the canvas draws: the page is marked inside it.
            let path = NSBezierPath(rect: page.insetBy(dx: unit, dy: unit))
            path.lineWidth = 2 * unit
            accent.setStroke()
            path.stroke()
            return
        }
        let facing = NSBezierPath(roundedRect: half(outline.side.opposite).insetBy(dx: -4 * unit, dy: -4 * unit), xRadius: 8 * unit, yRadius: 8 * unit)
        facing.lineWidth = unit
        facing.setLineDash([4 * unit, 3 * unit], count: 2, phase: 0)
        accent.withAlphaComponent(isBehind ? Self.behind / 2 : 0.5).setStroke()
        // Only up to the page that is selected.
        NSGraphicsContext.saveGraphicsState()
        (outline.side == .left ? NSRect(x: sheet.midX + 6 * unit, y: bounds.minY, width: bounds.maxX, height: bounds.height) : NSRect(x: bounds.minX, y: bounds.minY, width: sheet.midX - 6 * unit - bounds.minX, height: bounds.height)).clip()
        facing.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let path = NSBezierPath(roundedRect: page.insetBy(dx: -4 * unit, dy: -4 * unit), xRadius: 8 * unit, yRadius: 8 * unit)
        path.lineWidth = 3 * unit
        accent.setStroke()
        path.stroke()
    }
}

extension SheetDocumentView {
    var outlineUnit: CGFloat { 1 / max(1, enclosingScrollView?.magnification ?? 1) }

    /// After the sheets were laid out, selected, moved or zoomed, and once a live editor came.
    public func showPageOutline() {
        guard let pageOutline, sheetFrames.indices.contains(selection), sheetFrames[selection].width > 0, !isAnimatingReorder else {
            pageOutlineView?.isHidden = true
            return orderOverlays()
        }
        let view = pageOutlineView ?? PageOutlineView()
        pageOutlineView = view
        view.isHidden = false
        view.outline = pageOutline
        view.isBehind = isEditingBox
        view.unit = outlineUnit
        let frame = sheetFrames[selection].insetBy(dx: -PageOutlineView.outset, dy: -PageOutlineView.outset)
        if view.frame != frame {
            view.frame = frame
            view.needsDisplay = true
        }
        if view.superview == nil { addSubview(view) }
        orderOverlays()
    }
}
