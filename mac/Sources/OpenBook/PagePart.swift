import CoreGraphics
import Foundation

/// A part of a sheet that a hidden page paints, larger than it is laid out, and how a frame is told to show it. The size of a frame does not tell: the
/// first ones after a change of the scale may still be stretched from the old one. So the page marks two corners of the part in a color of its own, and the
/// first frame with both in place is the one. It is a little larger than what was asked for, so that the marks are cut off with its edge. Only at the edge of the
/// sheet, where the page has nothing more to show, they lie in the picture, and the pixels beside them are put in their place.
public struct PagePart: Equatable, Sendable {
    /// Where the frame begins in the page, in CSS pixels.
    public let origin: CGPoint
    /// How many of the frame's pixels a device pixel of the layout is wide.
    public let scale: Double
    /// The frame, in pixels.
    public let width: Int, height: Int
    /// What of the frame was asked for, in pixels.
    let wanted: CGRect
    /// The same in parts of the sheet: whole pixels of it, up to its edge.
    public let part: CGRect
    /// The marks in the page, in CSS pixels, and in the frame, in its own.
    let marks: [CGRect], painted: [CGRect]

    /// `part`, in parts of the `sheet`, which lies in the page as given in CSS pixels, as sharp as in a picture of the whole sheet `pixelWidth` wide.
    /// Nil where there is no room for the marks, or the part is far larger than any screen.
    public init?(_ part: CGRect, of sheet: CGRect, pixelWidth: CGFloat, deviceScale: Double) {
        guard sheet.width > 0, sheet.height > 0, pixelWidth > 0, deviceScale > 0 else { return nil }
        let density = pixelWidth / sheet.width, scale = density / deviceScale
        let whole = CGRect(x: 0, y: 0, width: (sheet.width * density + 0.01).rounded(.down), height: (sheet.height * density + 0.01).rounded(.down))
        let asked = CGRect(x: part.minX * pixelWidth, y: part.minY * sheet.height * density, width: part.width * pixelWidth, height: part.height * sheet.height * density)
            .insetBy(dx: 0.001, dy: 0.001).integral.intersection(whole)
        // Chromium lays a mark on whole device pixels. It has at least four of the frame's: its middle is not blurred.
        let side = max(1, (4 / scale).rounded(.up)), room = ((side + 1) * scale).rounded(.up)
        guard !asked.isEmpty else { return nil }
        let frame = asked.insetBy(dx: -room, dy: -room).intersection(whole)
        guard frame.width > 3 * room, frame.height > 3 * room, frame.width * frame.height <= Self.maxPixels else { return nil }
        let origin = CGPoint(x: sheet.minX + frame.minX / density, y: sheet.minY + frame.minY / density)
        let first = CGPoint(x: (origin.x * deviceScale - 1e-6).rounded(.up), y: (origin.y * deviceScale - 1e-6).rounded(.up))
        let last = CGPoint(x: ((origin.x + frame.width / density) * deviceScale + 1e-6).rounded(.down) - side, y: ((origin.y + frame.height / density) * deviceScale + 1e-6).rounded(.down) - side)
        marks = [first, last].map { CGRect(x: $0.x / deviceScale, y: $0.y / deviceScale, width: side / deviceScale, height: side / deviceScale) }
        painted = marks.map { CGRect(x: ($0.minX - origin.x) * density, y: ($0.minY - origin.y) * density, width: $0.width * density, height: $0.height * density) }
        // The frame is a whole number of points wide.
        (width, height) = (Int((frame.width / deviceScale).rounded(.up) * deviceScale), Int((frame.height / deviceScale).rounded(.up) * deviceScale))
        wanted = asked.offsetBy(dx: -frame.minX, dy: -frame.minY)
        // The last pixels end where the sheet does, of which they may lack a fraction: a part that did not reach the edge would never be enough there.
        let right = asked.maxX >= whole.maxX ? 1 : asked.maxX / pixelWidth, bottom = asked.maxY >= whole.maxY ? 1 : asked.maxY / (sheet.height * density)
        self.part = CGRect(x: asked.minX / pixelWidth, y: asked.minY / (sheet.height * density), width: right - asked.minX / pixelWidth, height: bottom - asked.minY / (sheet.height * density))
        (self.origin, self.scale) = (origin, scale)
    }

    private static let maxPixels = 64e6

    /// Red, green and blue: another one for each part in a row, so that the marks of the one before are not taken for its own.
    public static func color(_ number: Int) -> [Int] { [40 + 24 * (number % 8), 230 - 24 * (number % 8), 50 + 48 * (number % 4)] }

    /// Marks the part in the page. The marks are popovers, which lie above everything else.
    public func script(color: [Int]) -> String {
        let places = marks.map { "[\($0.minX),\($0.minY),\($0.width)]" }.joined(separator: ",")
        return """
        (() => {
          const marks = window.__imageflowPartMarks ||= [0, 1].map(() => document.createElement('div'));
          [\(places)].forEach(([x, y, side], index) => {
            const mark = marks[index];
            mark.setAttribute('aria-hidden', 'true');
            mark.style.cssText = `all:initial!important;position:fixed!important;inset:auto!important;left:${x}px!important;top:${y}px!important;width:${side}px!important;` +
              `height:${side}px!important;margin:0!important;pointer-events:none!important;background:rgb(\(color.map(String.init).joined(separator: " ")))!important`;
            mark.popover = 'manual';
            if (!mark.isConnected) document.documentElement.append(mark);
            if (!mark.matches(':popover-open')) mark.showPopover();
          });
          return 'marked';
        })()
        """
    }
    /// Takes the marks out of the page.
    public static let unmark = "(() => { for (const mark of window.__imageflowPartMarks ?? []) mark.remove(); return 'gone'; })()"

    /// Whether a frame, as BGRA without gaps between its rows, shows the part.
    public func isShown(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int, color: [Int]) -> Bool {
        guard width == self.width, height == self.height else { return false }
        return painted.allSatisfy { mark in
            let pixel = pixels + (min(height - 1, Int(mark.midY)) * width + min(width - 1, Int(mark.midX))) * 4
            return (0..<3).allSatisfy { abs(Int(pixel[2 - $0]) - color[$0]) < 8 }
        }
    }

    /// What was asked for, out of such a frame.
    public func image(_ pixels: UnsafePointer<UInt8>) -> CGImage? {
        let left = Int(wanted.minX), top = Int(wanted.minY), wide = Int(wanted.width), high = Int(wanted.height)
        var data = Data(count: wide * high * 4)
        data.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            for y in 0..<high { memcpy(base + y * wide * 4, pixels + ((top + y) * width + left) * 4, wide * 4) }
            let all = base.assumingMemoryBound(to: UInt32.self)
            for (index, mark) in painted.enumerated() {
                let gap = mark.insetBy(dx: -1, dy: -1).integral.offsetBy(dx: -wanted.minX, dy: -wanted.minY).intersection(CGRect(x: 0, y: 0, width: wide, height: high))
                guard !gap.isEmpty else { continue }
                let beside = index == 0 ? min(wide - 1, Int(gap.maxX)) : max(0, Int(gap.minX) - 1)
                for y in Int(gap.minY)..<Int(gap.maxY) { for x in Int(gap.minX)..<Int(gap.maxX) { all[y * wide + x] = all[y * wide + beside] } }
            }
        }
        guard let provider = CGDataProvider(data: data as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: wide, height: high, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: wide * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
