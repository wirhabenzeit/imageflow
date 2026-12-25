import AppKit
import ImageIO

/// Downsampled asset thumbnails for the asset strip, decoded off the main thread with ImageIO.
///
/// Bounded LRU keyed by file path: the strip's tiles are small, so a few hundred decoded thumbnails are
/// plenty, and a path whose file was replaced simply decodes again under a new request. Duplicate requests
/// for a decode already in flight share one read, and every completion runs on the main actor.
@MainActor
final class AssetThumbnailCache {
    static let shared = AssetThumbnailCache()

    /// Longest edge of a decoded thumbnail: the largest tile artwork at 2x, with a little headroom.
    static let maxPixelSize = 280

    private let decodeQueue = DispatchQueue(
        label: "ch.wirhabenzeit.imageflow.assets.decode",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private let maxEntries: Int
    private let maxCost = 48 * 1024 * 1024
    private var images: [String: CGImage] = [:]
    private var costs: [String: Int] = [:]
    private var recency: [String] = []
    private var totalCost = 0
    private var inFlight = Set<String>()
    private var waiters: [String: [(CGImage?) -> Void]] = [:]
    /// Paths whose decode failed, bounded so a file that appears later is retried.
    private var failed = Set<String>()

    init(maxEntries: Int = 160) {
        self.maxEntries = max(1, maxEntries)
    }

    func clear() {
        images.removeAll()
        costs.removeAll()
        recency.removeAll()
        failed.removeAll()
        totalCost = 0
    }

    func cachedImage(for path: String) -> CGImage? {
        guard let image = images[path] else { return nil }
        touch(path)
        return image
    }

    func hasFailed(_ path: String) -> Bool {
        failed.contains(path)
    }

    /// The cached image, or nil after starting a decode; `completion` then runs on the main actor, once per
    /// request, when the decode finishes (nil when the file could not be read).
    @discardableResult
    func request(path: String, completion: @escaping (CGImage?) -> Void) -> CGImage? {
        if let image = cachedImage(for: path) {
            completion(image)
            return image
        }
        guard !path.isEmpty else {
            completion(nil)
            return nil
        }
        if failed.contains(path) {
            completion(nil)
            return nil
        }
        if inFlight.contains(path) {
            waiters[path, default: []].append(completion)
            return nil
        }

        inFlight.insert(path)
        waiters[path] = [completion]
        let url = URL(fileURLWithPath: path)
        let maxPixelSize = Self.maxPixelSize
        decodeQueue.async { [weak self] in
            let image = Self.decode(url: url, maxPixelSize: maxPixelSize)
            Task { @MainActor [weak self] in
                self?.finish(path: path, image: image)
            }
        }
        return nil
    }

    private func finish(path: String, image: CGImage?) {
        inFlight.remove(path)
        let callbacks = waiters.removeValue(forKey: path) ?? []
        if let image {
            failed.remove(path)
            store(image, for: path)
        } else {
            failed.insert(path)
            if failed.count > 1024 { failed.removeAll() }
        }
        for callback in callbacks {
            callback(image)
        }
    }

    private func store(_ image: CGImage, for path: String) {
        if let oldCost = costs[path] {
            totalCost -= oldCost
        }
        images[path] = image
        let cost = max(0, image.bytesPerRow) * max(0, image.height)
        costs[path] = cost
        totalCost += cost
        touch(path)

        while (recency.count > maxEntries || totalCost > maxCost), recency.count > 1 {
            let victim = recency.removeFirst()
            images.removeValue(forKey: victim)
            if let victimCost = costs.removeValue(forKey: victim) {
                totalCost -= victimCost
            }
        }
    }

    private func touch(_ path: String) {
        if let index = recency.firstIndex(of: path) {
            recency.remove(at: index)
        }
        recency.append(path)
    }

    /// Pure ImageIO work, safe to run from any queue: reads no cache state.
    private nonisolated static func decode(url: URL, maxPixelSize: Int) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
