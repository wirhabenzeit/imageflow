import AppKit

/// A guide over a sheet, in parts of it, as the page works them out (mac/web/sheet/canvasGuides.ts).
public struct SheetGuide: Equatable {
    public enum Kind: String { case trim, safe, fold, avoid }
    public let kind: Kind, rect: CGRect

    public init(kind: Kind, rect: CGRect) {
        self.kind = kind
        self.rect = rect
    }
}

/// The guides of one sheet, over its picture and over the live editor alike.
public final class SheetGuidesView: NSView {
    public var guides: [SheetGuide] = [] { didSet { if oldValue != guides { needsDisplay = true } } }
    /// How much the canvas is magnified: the lines keep their width on screen.
    var magnification: CGFloat = 1 { didSet { if oldValue != magnification { needsDisplay = true } } }
    public override var isFlipped: Bool { true }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// As `.trim-guide`, `.safe-guide` and `.cover-fold-avoidance` of src/styles.css.
    private static let trim = NSColor(srgbRed: 0xe3 / 255, green: 0x55 / 255, blue: 0x63 / 255, alpha: 1)
    private static let safe = NSColor(srgbRed: 0x1d / 255, green: 0x98 / 255, blue: 0x7d / 255, alpha: 1)
    private static let avoid = NSColor(srgbRed: 0xd9 / 255, green: 0xae / 255, blue: 0x19 / 255, alpha: 0.17)

    /// Increase Contrast of System Settings.
    var increasesContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast { didSet { if oldValue != increasesContrast { needsDisplay = true } } }
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NSWorkspace.shared.notificationCenter, name = NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        center.removeObserver(self, name: name, object: nil)
        if window != nil { center.addObserver(self, selector: #selector(displayOptionsChanged), name: name, object: nil) }
    }
    @objc private func displayOptionsChanged() { increasesContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }

    public override func draw(_ dirtyRect: NSRect) {
        // Their colours are those of print, and may be those of a photo too: with Increase Contrast they are wider, on white.
        let line = (increasesContrast ? 2 : 1) / max(magnification, 0.01)
        func stroke(_ path: NSBezierPath, _ color: NSColor, isDashed: Bool = false) {
            if increasesContrast {
                path.lineWidth = 2 * line
                NSColor.white.setStroke()
                path.stroke()
            }
            path.lineWidth = line
            if isDashed { path.setLineDash([4 * line, 3 * line], count: 2, phase: 0) }
            color.setStroke()
            path.stroke()
        }
        for guide in guides {
            let rect = NSRect(x: guide.rect.minX * bounds.width, y: guide.rect.minY * bounds.height, width: guide.rect.width * bounds.width, height: guide.rect.height * bounds.height)
            switch guide.kind {
            case .avoid:
                Self.avoid.setFill()
                rect.fill(using: .sourceOver)
            case .fold:
                let path = NSBezierPath()
                path.move(to: NSPoint(x: rect.minX, y: rect.minY))
                path.line(to: NSPoint(x: rect.minX, y: rect.maxY))
                stroke(path, Self.trim)
            case .trim, .safe:
                stroke(NSBezierPath(rect: rect), guide.kind == .safe ? Self.safe : Self.trim, isDashed: guide.kind == .safe)
            }
        }
    }
}

/// What the pointer is over on a sheet that is not being edited: the sheet or its page, and the box.
public final class SheetHoverView: NSView {
    public struct Hover: Equatable {
        /// In the document's coordinates.
        public var sheet: CGRect
        public var box: CGRect?

        public init(sheet: CGRect, box: CGRect?) {
            self.sheet = sheet
            self.box = box
        }
    }
    static let outset: CGFloat = 6
    /// As that of the selected sheet's outline, which this one becomes with a click.
    var unit: CGFloat = 1 { didSet { if oldValue != unit { needsDisplay = true } } }
    public var hover: Hover? {
        didSet {
            guard oldValue != hover else { return }
            isHidden = hover == nil
            guard let hover else { return }
            frame = hover.sheet.insetBy(dx: -Self.outset, dy: -Self.outset)
            needsDisplay = true
        }
    }
    public override var isFlipped: Bool { true }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override func draw(_ dirtyRect: NSRect) {
        guard let hover else { return }
        let accent = NSColor.controlAccentColor
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: Self.outset - 4 * unit, dy: Self.outset - 4 * unit), xRadius: 8 * unit, yRadius: 8 * unit)
        outline.lineWidth = 1.5 * unit
        accent.withAlphaComponent(0.45).setStroke()
        outline.stroke()
        if let box = hover.box {
            let path = NSBezierPath(rect: box.offsetBy(dx: -frame.minX, dy: -frame.minY))
            path.lineWidth = 1.5 * unit
            accent.withAlphaComponent(0.7).setStroke()
            path.stroke()
        }
    }
}

extension SheetDocumentView {
    /// Gives each sheet that is in or near view its guides. Views come and go only as sheets do, so a scroll draws nothing.
    public func placeGuides() {
        let magnification = enclosingScrollView?.magnification ?? 1
        showEdited()
        pageOutlineView?.unit = outlineUnit
        hoverView?.unit = outlineUnit
        var wanted: [Int: [SheetGuide]] = [:]
        if showsGuides, !sheetFrames.isEmpty, !isAnimatingReorder {
            let near = visibleRect.insetBy(dx: 0, dy: -visibleRect.height / 2)
            for index in sheetFrames.indices where sheetFrames[index].width > 0 && sheetFrames[index].intersects(near) {
                let guides = index == coverIndex ? coverGuides : spreadGuides
                if !guides.isEmpty { wanted[index] = guides }
            }
        }
        for (index, view) in guideViews where wanted[index] == nil {
            view.removeFromSuperview()
            guideViews[index] = nil
        }
        for (index, guides) in wanted {
            let view = guideViews[index] ?? SheetGuidesView()
            guideViews[index] = view
            view.guides = guides
            view.magnification = magnification
            if view.frame != sheetFrames[index] {
                view.frame = sheetFrames[index]
                view.needsDisplay = true
            }
        }
        orderOverlays()
    }

    /// Over the live editor, which may have come since: the guides, the hover, the selected page, what is edited, a drop.
    func orderOverlays() {
        let overlays: [NSView] = guideViews.keys.sorted().compactMap { guideViews[$0] } + [hoverView, pageOutlineView, editedOutline, dropOutline].compactMap { $0 }
        guard !overlays.isEmpty, subviews.suffix(overlays.count).map(ObjectIdentifier.init) != overlays.map(ObjectIdentifier.init) else { return }
        for view in overlays { addSubview(view, positioned: .above, relativeTo: nil) }
    }

    /// The sheet under a point, or none.
    func sheetIndex(at point: CGPoint) -> Int? {
        sheetFrames.firstIndex { $0.contains(point) }.flatMap { $0 < sheets.count ? $0 : nil }
    }

    /// The outline follows the pointer over the sheets other than the selected one, which its editor marks itself.
    public func hover(at point: CGPoint?) {
        guard let point, let index = sheetIndex(at: point), index != selection else {
            hoverView?.hover = nil
            return
        }
        var sheet = sheetFrames[index]
        let at = CGPoint(x: (point.x - sheet.minX) / sheet.width, y: (point.y - sheet.minY) / sheet.height)
        let box = boxUnder?(index, at).map { CGRect(x: sheet.minX + $0.minX * sheet.width, y: sheet.minY + $0.minY * sheet.height, width: $0.width * sheet.width, height: $0.height * sheet.height) }
        // Each page with a layout of its own is what a click selects.
        if isSplit?(index) == true {
            sheet.size.width /= 2
            if at.x >= 0.5 { sheet.origin.x += sheet.width }
        }
        let view = hoverView ?? SheetHoverView()
        view.unit = outlineUnit
        if hoverView == nil {
            hoverView = view
            addSubview(view)
        }
        view.hover = .init(sheet: sheet, box: box)
        orderOverlays()
    }
}
