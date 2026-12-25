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
    /// The picture is drawn with its left and its right half in each other's place.
    var isExchanged: Bool { exchanged?.isExchanged == true }
    private let exchanged: Exchanged?

    /// The file of an exchanged picture, under a name of its own: the new picture of the sheet takes the place of the old one's file while
    /// this may still have to be decoded from it. It goes with the last item that shows it.
    private final class Exchanged: Sendable {
        let url: URL, isExchanged: Bool
        init?(_ original: URL, isExchanged: Bool) {
            url = original.deletingLastPathComponent().appendingPathComponent("exchanged-\(UUID().uuidString).png")
            self.isExchanged = isExchanged
            guard (try? FileManager.default.linkItem(at: original, to: url)) != nil || (try? FileManager.default.copyItem(at: original, to: url)) != nil else { return nil }
        }
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    /// The sheet of `other` as it looks once its pages are swapped, until it is drawn: what there is of it, cut at the gutter. nil for one without a preview.
    init?(swappingPagesOf other: SheetItem) {
        guard other.isReadable, let file = Exchanged(other.url, isExchanged: !other.isExchanged) else { return nil }
        (url, pixelSize, aspectRatio, isReadable, exchanged) = (file.url, other.pixelSize, other.aspectRatio, true, file)
    }

    init(url: URL) {
        exchanged = nil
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
        exchanged = nil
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

/// A picture of a sheet with its two halves in each other's place.
func exchangingHalves(of image: CGImage) -> CGImage? {
    let width = image.width, height = image.height, half = width / 2
    let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
    guard half > 0, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: -half, y: 0, width: width, height: height))
    context.draw(image, in: CGRect(x: width - half, y: 0, width: width, height: height))
    return context.makeImage()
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
