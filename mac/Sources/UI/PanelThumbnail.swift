import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

/// Decodes a thumbnail file or image bytes into a platform-independent `CGImage` without AppKit or UIKit,
/// with a bounded in-memory cache so scrolling tables and lists do not re-decode from disk on every row appearance.
public enum ThumbnailLoader {
    /// Which state of its file a picture is of.
    private struct Stamp: Equatable, Sendable { let changed: Date?, size: Int64? }
    private final class Entry: Sendable {
        let image: CGImage, stamp: Stamp
        init(_ image: CGImage, _ stamp: Stamp) { (self.image, self.stamp) = (image, stamp) }
    }
    /// Unsafe only to the compiler: an `NSCache` may be used from several threads at once, and what it holds here does not change.
    nonisolated(unsafe) private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 256
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private static func key(_ path: String, _ maxPixelSize: Int) -> NSString { "\(maxPixelSize)|\(path)" as NSString }

    /// Reads the file, so not on the main thread: views take `loadAsync`. `maxPixelSize`: of the longer side; a smaller picture is not enlarged.
    public static func load(contentsOfFile path: String, maxPixelSize: Int = 720) -> CGImage? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let stamp = Stamp(changed: attributes?[.modificationDate] as? Date, size: (attributes?[.size] as? NSNumber)?.int64Value)
        let key = key(path, maxPixelSize)
        if let hit = cache.object(forKey: key), hit.stamp == stamp { return hit.image }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        cache.setObject(Entry(image, stamp), forKey: key, cost: max(1, image.bytesPerRow * image.height))
        return image
    }

    /// `load` off the main thread.
    public static func loadAsync(contentsOfFile path: String, maxPixelSize: Int) async -> CGImage? {
        await Task.detached(priority: .userInitiated) { load(contentsOfFile: path, maxPixelSize: maxPixelSize) }.value
    }

    /// What was read of the file last, without a look at the disk: something to show until `loadAsync` has answered.
    static func cached(contentsOfFile path: String, maxPixelSize: Int) -> CGImage? { cache.object(forKey: key(path, maxPixelSize))?.image }

    /// Forgets every picture, as the last window closes.
    public static func clearCache() { cache.removeAllObjects() }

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

/// Hands the picture in a file to `content`, read off the main thread; nil until it is there, and where there is none.
struct ThumbnailReader<Content: View>: View {
    let path: String?
    /// In pixels, of the longer side.
    let maxPixelSize: Int
    /// With another one the file is looked at again: it may be there only now.
    var version = 0
    @ViewBuilder let content: (CGImage?) -> Content
    @State private var loaded: Loaded?

    private struct Loaded { let path: String, image: CGImage }
    private struct Source: Hashable { let path: String?, version: Int }

    var body: some View {
        content(image).task(id: Source(path: path, version: version)) {
            guard let path else { return loaded = nil }
            let image = await ThumbnailLoader.loadAsync(contentsOfFile: path, maxPixelSize: maxPixelSize)
            // Another file may be wanted by now.
            if !Task.isCancelled, let image { loaded = Loaded(path: path, image: image) }
        }
    }
    /// Never that of another file. What is in memory shows at once, that of the asset strip too.
    private var image: CGImage? {
        guard let path else { return nil }
        if let loaded, loaded.path == path { return loaded.image }
        return ThumbnailLoader.cached(contentsOfFile: path, maxPixelSize: maxPixelSize) ?? AssetThumbnailCache.shared.cachedImage(for: path)
    }
}

/// `PanelThumbnail` of a file.
struct FileThumbnail: View {
    let path: String?, symbol: String
    var isWarning = false
    var size = CGSize(width: 36, height: 27)
    var version = 0
    /// Of a thumbnail on disk. The largest of these views fills 144 pixels with the shorter side of its photo.
    static let pixels = 240

    var body: some View {
        ThumbnailReader(path: path, maxPixelSize: Self.pixels, version: version) { PanelThumbnail(image: $0, symbol: symbol, isWarning: isWarning, size: size) }
    }
}
