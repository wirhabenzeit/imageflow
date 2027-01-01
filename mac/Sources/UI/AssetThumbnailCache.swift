import CoreGraphics
import Dispatch
import Foundation

/// The pictures of the asset strip's tiles, by the paths of their files. The tiles are small, so a few hundred are plenty.
@MainActor
public final class AssetThumbnailCache {
    public static let shared = AssetThumbnailCache()
    /// Of the few tiles in sight while the panel is tall, from the photos' own files: a thumbnail on disk has 240 pixels.
    public static let large = AssetThumbnailCache(maxEntries: 40, maxPixelSize: 1200, maxCost: 128 * 1024 * 1024)

    /// Of the longer side: that of the largest tile at 2x, with a little headroom.
    private let maxPixelSize: Int
    private let images: ImageLRUCache<String>

    init(maxEntries: Int = 160, maxPixelSize: Int = 280, maxCost: Int = 48 * 1024 * 1024) {
        self.maxPixelSize = maxPixelSize
        images = ImageLRUCache(maxEntries: maxEntries, maxCost: maxCost)
    }

    func relieve(_ pressure: DispatchSource.MemoryPressureEvent) { images.relieve(pressure) }
    public func clear() { images.clear() }
    public func cachedImage(for path: String) -> CGImage? { images.cachedImage(for: path) }
    public func hasFailed(_ path: String) -> Bool { images.hasFailed(path) }

    /// `completion` gets the picture once, nil where the file cannot be read: at once if that is known, and then it is also what this returns.
    @discardableResult
    public func request(path: String, completion: @escaping (CGImage?) -> Void) -> CGImage? {
        guard !path.isEmpty else {
            completion(nil)
            return nil
        }
        let known = images.cachedImage(for: path)
        images.request(path, completion: completion) { [maxPixelSize] in CGImage.downsampled(URL(fileURLWithPath: path), maxPixelSize: maxPixelSize) }
        return known
    }
}
