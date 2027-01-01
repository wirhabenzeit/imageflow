import CoreGraphics
import Dispatch
import Foundation
import ImageFlowConcurrency
import ImageIO

/// Tells a cache on the main actor that the system runs short of memory, as long as it is kept.
public final class MemoryPressureWatch {
    private let source: any DispatchSourceMemoryPressure

    /// `relieve` gets `.warning` or `.critical`.
    @MainActor
    public init(_ relieve: @escaping @MainActor (DispatchSource.MemoryPressureEvent) -> Void) {
        source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak source] in
            MainActor.assumeIsolated {
                guard let source else { return }
                relieve(source.data.contains(.critical) ? .critical : .warning)
            }
        }
        source.activate()
    }

    deinit { source.cancel() }
}

extension CGImage {
    /// The bytes it takes decoded.
    var decodedBytes: Int { max(0, bytesPerRow) * max(0, height) }

    /// The picture in a file, turned as its file says and with no more than `maxPixelSize` on its longer side; a smaller one is not enlarged. It reads and decodes, so not on the main thread.
    /// The whole picture is never kept, nor a preview in the file that could be smaller than what is wanted.
    public static func downsampled(_ file: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
}

/// Values of which the least recently used go first once there are too many, or they take too much.
struct RecentlyUsed<Key: Hashable, Value> {
    let maxEntries: Int, maxCost: Int
    private var values: [Key: (value: Value, cost: Int)] = [:]
    /// The one used last at the end.
    private var order: [Key] = []
    private var totalCost = 0

    init(maxEntries: Int, maxCost: Int) { (self.maxEntries, self.maxCost) = (max(1, maxEntries), max(1, maxCost)) }

    /// Used now.
    mutating func value(for key: Key) -> Value? {
        guard let found = values[key] else { return nil }
        touch(key)
        return found.value
    }
    /// The keys whose values had to go for it.
    @discardableResult
    mutating func store(_ value: Value, for key: Key, cost: Int) -> [Key] {
        totalCost += cost - (values[key]?.cost ?? 0)
        values[key] = (value, cost)
        touch(key)
        return trim(entries: maxEntries, cost: maxCost)
    }
    mutating func remove(_ keys: Set<Key>) {
        for key in keys { if let old = values.removeValue(forKey: key) { totalCost -= old.cost } }
        order.removeAll(where: keys.contains)
    }
    mutating func removeAll() {
        values.removeAll()
        order.removeAll()
        totalCost = 0
    }
    /// Gives memory back: the older half of what there may be on a warning, and everything when it is critical.
    @discardableResult
    mutating func relieve(_ pressure: DispatchSource.MemoryPressureEvent) -> [Key] {
        guard pressure.contains(.critical) else { return trim(entries: maxEntries / 2, cost: maxCost / 2) }
        defer { removeAll() }
        return order
    }

    /// Drops the least recently used until no more than this is left, but never the last one.
    private mutating func trim(entries: Int, cost: Int) -> [Key] {
        var gone: [Key] = []
        while order.count > entries || totalCost > cost, order.count > 1 {
            let oldest = order.removeFirst()
            if let old = values.removeValue(forKey: oldest) { totalCost -= old.cost }
            gone.append(oldest)
        }
        return gone
    }
    private mutating func touch(_ key: Key) {
        if let index = order.lastIndex(of: key) { order.remove(at: index) }
        order.append(key)
    }
}

/// Decoded pictures, read off the main thread. The least recently used go first, and with memory pressure the older half or all: a view keeps the picture it shows. Those who ask for a picture
/// that is being read share the one read.
@MainActor
public final class ImageLRUCache<Key: Hashable & Sendable> {
    private var images: RecentlyUsed<Key, CGImage>
    private var waiting: [Key: [(CGImage?) -> Void]] = [:]
    /// What could not be read. So many are remembered at the most, and a file that appears later is then tried again.
    private var failed = Set<Key>()
    private var memoryPressure: MemoryPressureWatch?

    init(maxEntries: Int, maxCost: Int) {
        images = RecentlyUsed(maxEntries: maxEntries, maxCost: maxCost)
        memoryPressure = MemoryPressureWatch { [weak self] in self?.relieve($0) }
    }

    func relieve(_ pressure: DispatchSource.MemoryPressureEvent) {
        images.relieve(pressure)
        if pressure.contains(.critical) { failed.removeAll() }
    }
    func clear() {
        images.removeAll()
        failed.removeAll()
    }
    func evict(_ keys: Set<Key>) {
        guard !keys.isEmpty else { return }
        images.remove(keys)
        failed.subtract(keys)
    }

    func cachedImage(for key: Key) -> CGImage? { images.value(for: key) }
    func hasFailed(_ key: Key) -> Bool { failed.contains(key) }
    func store(_ image: CGImage, for key: Key) { images.store(image, for: key, cost: image.decodedBytes) }

    /// `completion` gets the picture on the main actor, once: at once where it is known that there is one or none, and otherwise when `read` has ended.
    func request(_ key: Key, completion: @escaping (CGImage?) -> Void, read: @escaping @Sendable () -> CGImage?) {
        if let image = cachedImage(for: key) { return completion(image) }
        if failed.contains(key) { return completion(nil) }
        if waiting[key] != nil { waiting[key]?.append(completion); return }
        waiting[key] = [completion]
        Task { [weak self] in
            let image = await offMain(read)
            self?.finish(key, image)
        }
    }

    private func finish(_ key: Key, _ image: CGImage?) {
        let asked = waiting.removeValue(forKey: key) ?? []
        if let image {
            failed.remove(key)
            store(image, for: key)
        } else {
            if failed.count >= 1024 { failed.removeAll() }
            failed.insert(key)
        }
        for completion in asked { completion(image) }
    }
}
