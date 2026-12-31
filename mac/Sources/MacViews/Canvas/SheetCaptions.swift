import AppKit
import ImageFlowPageChannel
import ImageFlowUI

/// What stands above a sheet: its pages and layout, a dot where the Book check found something, and for the selected
/// sheet how its pages are laid out.
public struct SheetCaption: Equatable {
    public var title: String
    public var mark: BookCheckRow.Level?
    /// An SF Symbol and what it says, such as two page layouts.
    public var symbol: String?
    public var symbolName: String?

    public init(title: String, mark: BookCheckRow.Level? = nil, symbol: String? = nil, symbolName: String? = nil) {
        self.title = title
        self.mark = mark
        self.symbol = symbol
        self.symbolName = symbolName
    }
}

/// The measures of a caption, in points on screen whatever the zoom: none of them is rounded in the canvas's own points, which
/// zoomed in are many on screen, or the caption would jump up and down while the zoom moves.
struct CaptionMetrics: Equatable {
    var size: CGFloat, gap: CGFloat, opacity: CGFloat
    var height: CGFloat { size * 1.3 }

    /// Zoomed out the caption shrinks with the room between two sheets, of which it keeps to the lower half: above the middle it
    /// would seem to belong to the sheet before. It fades before it is too small to read, and is gone.
    init(magnification: CGFloat) {
        size = min(11, 12 * magnification)
        gap = min(7, 7 * magnification)
        opacity = min(max((size - 8) / 1.5, 0), 1)
    }
}

extension SheetDocumentView {
    private var captionZoom: CGFloat { max(enclosingScrollView?.magnification ?? 1, 0.01) }

    /// Where the caption of a sheet at `frame` goes.
    func captionFrame(above frame: CGRect) -> CGRect {
        let zoom = captionZoom, metrics = CaptionMetrics(magnification: zoom), height = metrics.height / zoom
        return CGRect(x: frame.minX, y: frame.minY - metrics.gap / zoom - height, width: frame.width, height: height)
    }

    func drawCaptions(_ dirtyRect: NSRect) {
        let count = min(captions.count, sheetFrames.count)
        let zoom = captionZoom, metrics = CaptionMetrics(magnification: zoom), size = metrics.size
        guard count > 0, metrics.opacity > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let regularAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: style,
        ]
        var selectedAttrs: [NSAttributedString.Key: Any]?
        for index in 0..<count where sheetFrames[index].width > 0 {
            let box = captionFrame(above: displayFrame(index))
            guard box.intersects(dirtyRect) else { continue }
            let caption = captions[index], selected = index == selection
            // In points on screen, from the caption's corner: text is set in whole points, which are the same at every zoom then.
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: box.minX, y: box.minY)
            context.scaleBy(x: 1 / zoom, y: 1 / zoom)
            context.setAlpha(metrics.opacity)
            var area = CGRect(x: 0, y: 0, width: box.width * zoom, height: metrics.height)
            if let mark = caption.mark {
                let diameter = size * 0.62
                (mark == .error ? NSColor.systemRed : .systemOrange).setFill()
                NSBezierPath(ovalIn: NSRect(x: area.minX, y: area.midY - diameter / 2, width: diameter, height: diameter)).fill()
                area.origin.x += diameter + size * 0.5
                area.size.width -= diameter + size * 0.5
            }
            if selected, let name = caption.symbol, let symbol = NSImage(systemSymbolName: name, accessibilityDescription: caption.symbolName)?
                .withSymbolConfiguration(.init(pointSize: size, weight: .regular).applying(.init(paletteColors: [.secondaryLabelColor]))) {
                let target = NSRect(x: area.maxX - symbol.size.width, y: area.midY - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height)
                symbol.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                area.size.width -= symbol.size.width + size * 0.5
            }
            let attrs: [NSAttributedString.Key: Any]
            if selected {
                if selectedAttrs == nil {
                    selectedAttrs = [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium),
                        .foregroundColor: NSColor.labelColor,
                        .paragraphStyle: style,
                    ]
                }
                attrs = selectedAttrs!
            } else {
                attrs = regularAttrs
            }
            caption.title.draw(with: area, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        }
    }
}
