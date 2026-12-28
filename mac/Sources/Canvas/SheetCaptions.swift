import AppKit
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

extension SheetDocumentView {
    /// The same size on screen while zoomed in; smaller with the sheets once they are, within the room there is.
    private var captionSize: CGFloat { min(11 / max(enclosingScrollView?.magnification ?? 1, 0.01), 18) }

    /// Where the caption of a sheet at `frame` goes.
    func captionFrame(above frame: CGRect) -> CGRect {
        let height = (captionSize * 1.3).rounded(.up)
        return CGRect(x: frame.minX, y: frame.minY - 7 - height, width: frame.width, height: height)
    }

    func drawCaptions(_ dirtyRect: NSRect) {
        let count = min(captions.count, sheetFrames.count)
        guard count > 0 else { return }
        let size = captionSize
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
            var area = box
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
