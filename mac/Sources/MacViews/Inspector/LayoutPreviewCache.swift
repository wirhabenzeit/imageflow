import CoreGraphics
import Dispatch
import ImageFlowUI

/// Decoded layout preview tiles for the Inspector's Page Template picker, keyed by the spread's
/// `previewKey`. One batch holds every tile of one spread, so a spread revisited finds its decoded
/// previews at once instead of rendering again. Bounded LRU by both spread count and total decoded bytes.
@MainActor
public final class LayoutPreviewCache {
    public static let shared = LayoutPreviewCache()

    /// Spreads whose tiles are kept, bounded by both count and decoded pixel bytes so switching across
    /// many spreads cannot accumulate hundreds of megabytes of uncompressed CG Raster Data.
    private let capacity: Int
    private let maxCost: Int
    /// The batches that lack a picture their template draws, such as a map: shown, but drawn once more.
    private var owed: Set<String> = []
    private var batches: [String: [String: CGImage]] = [:]
    private var costs: [String: Int] = [:]
    private var totalCost = 0
    /// Least-recently-used order of the cached `previewKey`s.
    private var order: [String] = []
    private var memoryPressure: MemoryPressureWatch?

    init(capacity: Int = 32, maxCost: Int = 24 * 1024 * 1024) {
        self.capacity = max(1, capacity)
        self.maxCost = max(1, maxCost)
        memoryPressure = MemoryPressureWatch { [weak self] in self?.relieve($0) }
    }

    /// Gives memory back: the older half of what the cache may hold on a warning, and everything when it is critical. The picker keeps the tiles it shows.
    func relieve(_ pressure: DispatchSource.MemoryPressureEvent) {
        if pressure.contains(.critical) { clear() } else { trim(spreads: capacity / 2, cost: maxCost / 2) }
    }

    public func clear() {
        batches.removeAll()
        costs.removeAll()
        order.removeAll()
        owed.removeAll()
        totalCost = 0
    }

    /// The spread's decoded tiles, marked recently used; nil when none are cached.
    public func cached(for previewKey: String) -> [String: CGImage]? {
        guard let images = batches[previewKey] else { return nil }
        touch(previewKey)
        return images
    }

    public func isOwed(_ previewKey: String) -> Bool { owed.contains(previewKey) }

    /// Stores the tiles under `previewKey`; a batch without any is not stored, so it is rendered again rather than cached as empty.
    @discardableResult
    public func storeImages(_ images: [String: CGImage], for previewKey: String, isOwed: Bool = false) -> [String: CGImage] {
        if !images.isEmpty, !previewKey.isEmpty {
            store(images, for: previewKey)
            if isOwed { owed.insert(previewKey) } else { owed.remove(previewKey) }
        }
        return images
    }

    private func store(_ images: [String: CGImage], for previewKey: String) {
        if let old = costs.removeValue(forKey: previewKey) { totalCost -= old }
        let cost = images.values.reduce(0) { $0 + max(0, $1.bytesPerRow) * max(0, $1.height) }
        batches[previewKey] = images
        costs[previewKey] = cost
        totalCost += cost
        touch(previewKey)
        trim(spreads: capacity, cost: maxCost)
    }

    /// Drops the least recently used until no more than this is left, but never the last one.
    private func trim(spreads: Int, cost: Int) {
        while (order.count > spreads || totalCost > cost), order.count > 1 {
            let victim = order.removeFirst()
            batches.removeValue(forKey: victim)
            if let victimCost = costs.removeValue(forKey: victim) { totalCost -= victimCost }
            owed.remove(victim)
        }
    }

    private func touch(_ previewKey: String) {
        if let index = order.firstIndex(of: previewKey) {
            order.remove(at: index)
        }
        order.append(previewKey)
    }
}
