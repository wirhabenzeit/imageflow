import AppKit
import ImageIO

/// One sheet preview on disk. Only the header is read; pixels are decoded on demand by `SheetImageCache`.
struct SheetItem {
    /// Unique per item, so a replaced preview at the same path never reuses old decoded pixels.
    let id = UUID()
    let url: URL
    let pixelSize: CGSize
    let aspectRatio: CGFloat
    let isReadable: Bool

    init(url: URL) {
        self.url = url
        let size = Self.readPixelSize(at: url)
        if size.width > 0, size.height > 0 {
            pixelSize = size
            isReadable = true
            aspectRatio = Self.ratio(size)
        } else {
            pixelSize = .zero
            isReadable = false
            aspectRatio = 4.0 / 3.0
        }
    }

    /// A sheet whose preview does not exist yet, laid out at the size it will have.
    init(url: URL, placeholderSize: CGSize) {
        self.url = url
        if placeholderSize.width.isFinite, placeholderSize.height.isFinite,
           placeholderSize.width > 0, placeholderSize.height > 0 {
            pixelSize = placeholderSize
            aspectRatio = Self.ratio(placeholderSize)
        } else {
            pixelSize = CGSize(width: 4, height: 3)
            aspectRatio = 4.0 / 3.0
        }
        isReadable = false
    }

    private static func ratio(_ size: CGSize) -> CGFloat {
        let ratio = size.width / size.height
        return ratio.isFinite && ratio > 0 ? ratio : 4.0 / 3.0
    }

    private static func readPixelSize(at url: URL) -> CGSize {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return .zero }
        return CGSize(width: width, height: height)
    }
}

/// The next sheet to render a preview for: visible gaps first (nearest the viewport centre), then the
/// selected sheet so leaving its editor needs no blocking capture, then outwards from the viewport. Of the sheets out of
/// view, those that have no preview at all (`lacking`) come before those that have an older one: while pictures arrive, a
/// pass is replaced by the next before it ends, and the last sheets of a long book would never get their turn.
func nextPreviewIndex(excluding completed: Set<Int>, selected: Int, frames: [CGRect], visible: CGRect, lacking: Set<Int> = []) -> Int? {
    let remaining = frames.indices.filter { !completed.contains($0) }
    let gaps = remaining.filter { $0 != selected && frames[$0].intersects(visible) }
    if let closest = gaps.min(by: { abs(frames[$0].midY - visible.midY) < abs(frames[$1].midY - visible.midY) }) {
        return closest
    }
    if remaining.contains(selected) { return selected }
    func distance(_ frame: CGRect) -> CGFloat { max(visible.minY - frame.maxY, frame.minY - visible.maxY, 0) }
    let first = remaining.filter(lacking.contains)
    return (first.isEmpty ? remaining : first).min { distance(frames[$0]) < distance(frames[$1]) }
}
