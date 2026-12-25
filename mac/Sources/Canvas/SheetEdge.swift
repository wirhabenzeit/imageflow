import AppKit

/// Where a page ends: every sheet of the canvas has Electron's shadow (`box-shadow: 0 6px 28px #0004` of `.canvas-sheet-frame`) and a
/// hairline, which Electron has not, for a white page on the light canvas and a dark one on the dark canvas. The shadow is a picture
/// made once and put together from its corners and sides, so a scroll blurs nothing. It lies outside of the sheet only.
@MainActor
enum SheetEdge {
    private static let blur: CGFloat = 28, drop: CGFloat = 6
    /// How far the shadow reaches out of the sheet, and how far along a side a corner still changes it.
    private static let reach: CGFloat = 36
    /// The four corners and the four sides, by column and row from the top left; nothing in the middle.
    private static let pieces: [(column: Int, row: Int, image: CGImage)] = {
        let scale: CGFloat = 2, middle: CGFloat = 4, side = 4 * reach + middle, pixels = Int(side * scale)
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        let sheet = CGRect(x: reach, y: reach, width: side - 2 * reach, height: side - 2 * reach)
        context.scaleBy(x: scale, y: scale)
        // A shadow is measured in pixels of the bitmap, whatever its scale.
        context.setShadow(offset: CGSize(width: 0, height: -drop * scale), blur: blur * scale, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0x44 / 255))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(sheet)
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.clear(sheet)
        guard let whole = context.makeImage() else { return [] }
        let starts = [0, 2 * reach, 2 * reach + middle], lengths = [2 * reach, middle, 2 * reach]
        return (0..<9).compactMap { place in
            let (column, row) = (place % 3, place / 3)
            guard place != 4, let image = whole.cropping(to: CGRect(x: starts[column] * scale, y: starts[row] * scale, width: lengths[column] * scale, height: lengths[row] * scale)) else { return nil }
            return (column, row, image)
        }
    }()

    /// `view` is flipped. Zoomed in the edge keeps its size on the screen; zoomed out it shrinks with the space between the sheets.
    static func draw(around frame: NSRect, magnification: CGFloat, dirty: NSRect, of view: NSView) {
        let size = 1 / max(1, magnification), out = reach * size, whole = frame.insetBy(dx: -out, dy: -out)
        guard whole.intersects(dirty), let context = NSGraphicsContext.current?.cgContext else { return }
        let corner = 2 * out
        if whole.width > 2 * corner, whole.height > 2 * corner {
            let xs = [whole.minX, whole.minX + corner, whole.maxX - corner], widths = [corner, whole.width - 2 * corner, corner]
            let ys = [whole.minY, whole.minY + corner, whole.maxY - corner], heights = [corner, whole.height - 2 * corner, corner]
            for (column, row, image) in pieces {
                let wanted = context.convertToDeviceSpace(CGRect(x: xs[column], y: ys[row], width: widths[column], height: heights[row]))
                // Whole pixels: two pieces that meet inside of one would show a seam.
                let (left, right, top, bottom) = (wanted.minX.rounded(), wanted.maxX.rounded(), wanted.minY.rounded(), wanted.maxY.rounded())
                let place = context.convertToUserSpace(CGRect(x: left, y: top, width: right - left, height: bottom - top))
                guard place.intersects(dirty) else { continue }
                context.saveGState()
                // A side is a few pixels made long: interpolated it would fade out towards its ends.
                context.interpolationQuality = .none
                context.translateBy(x: place.minX, y: place.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(image, in: CGRect(origin: .zero, size: place.size))
                context.restoreGState()
            }
        }
        // One pixel of the display, just outside of the sheet.
        let line = 1 / (magnification * (view.window?.backingScaleFactor ?? 2))
        let isDark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (isDark ? NSColor(white: 1, alpha: 0.22) : NSColor(white: 0, alpha: 0.22)).setFill()
        let around = frame.insetBy(dx: -line, dy: -line)
        for side in [NSRect(x: around.minX, y: around.minY, width: around.width, height: line), NSRect(x: around.minX, y: frame.maxY, width: around.width, height: line),
                     NSRect(x: around.minX, y: frame.minY, width: line, height: frame.height), NSRect(x: frame.maxX, y: frame.minY, width: line, height: frame.height)] {
            side.fill(using: .sourceOver)
        }
    }
}
