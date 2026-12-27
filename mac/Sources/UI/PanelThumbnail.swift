import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

/// Decodes a thumbnail file or image bytes into a platform-independent `CGImage` without AppKit or UIKit,
/// with a bounded in-memory cache so scrolling tables and lists do not re-decode from disk on every row appearance.
public enum ThumbnailLoader {
    private final class Entry { let image: CGImage; init(_ image: CGImage) { self.image = image } }
    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 256
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    public static func load(contentsOfFile path: String) -> CGImage? {
        load(contentsOfFile: path, maxPixelSize: nil)
    }

    public static func load(contentsOfFile path: String, maxPixelSize: Int?) -> CGImage? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let mtime = (attributes?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let key = "\(path)|\(mtime)|\(size)|\(maxPixelSize ?? 0)" as NSString
        if let hit = cache.object(forKey: key) { return hit.image }
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let image: CGImage?
        if let maxPixelSize {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        } else {
            image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        if let image {
            let cost = max(1, image.bytesPerRow * image.height)
            cache.setObject(Entry(image), forKey: key, cost: cost)
        }
        return image
    }

    public static func load(data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

/// A photo, or a sign for what is not one.
public struct PanelThumbnail: View {
    public let image: CGImage?
    public let symbol: String
    public var isWarning: Bool
    public var size: CGSize

    public init(image: CGImage?, symbol: String, isWarning: Bool = false, size: CGSize = CGSize(width: 36, height: 27)) {
        self.image = image
        self.symbol = symbol
        self.isWarning = isWarning
        self.size = size
    }

    public var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary.opacity(0.6))
                Image(systemName: symbol).foregroundStyle(isWarning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 4))
        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.separator, lineWidth: 0.5) }
        .accessibilityHidden(true)
    }
}
