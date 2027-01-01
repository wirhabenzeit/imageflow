import CoreGraphics
import Dispatch

/// Decoded layout preview tiles for the Inspector's Page Template picker, keyed by the spread's
/// `previewKey`. One batch holds every tile of one spread, so a spread revisited finds its decoded
/// previews at once instead of rendering again.
@MainActor
public final class LayoutPreviewCache {
    public static let shared = LayoutPreviewCache()

    /// The batches of the spreads looked at last, bounded by their number and by their decoded bytes, so that going through many spreads does not add up to hundreds of megabytes.
    private var batches: RecentlyUsed<String, [String: CGImage]>
    /// The batches that lack a picture their template draws, such as a map: shown, but drawn once more.
    private var owed: Set<String> = []
    private var memoryPressure: MemoryPressureWatch?

    init(capacity: Int = 32, maxCost: Int = 24 * 1024 * 1024) {
        batches = RecentlyUsed(maxEntries: capacity, maxCost: maxCost)
        memoryPressure = MemoryPressureWatch { [weak self] in self?.relieve($0) }
    }

    /// The picker keeps the tiles it shows.
    func relieve(_ pressure: DispatchSource.MemoryPressureEvent) { owed.subtract(batches.relieve(pressure)) }

    public func clear() {
        batches.removeAll()
        owed.removeAll()
    }

    /// The spread's decoded tiles, which are used now; nil when none are cached.
    public func cached(for previewKey: String) -> [String: CGImage]? { batches.value(for: previewKey) }

    public func isOwed(_ previewKey: String) -> Bool { owed.contains(previewKey) }

    /// Stores the tiles under `previewKey`; a batch without any is not stored, so it is rendered again rather than cached as empty.
    @discardableResult
    public func storeImages(_ images: [String: CGImage], for previewKey: String, isOwed: Bool = false) -> [String: CGImage] {
        if !images.isEmpty, !previewKey.isEmpty {
            owed.subtract(batches.store(images, for: previewKey, cost: images.values.reduce(0) { $0 + $1.decodedBytes }))
            if isOwed { owed.insert(previewKey) } else { owed.remove(previewKey) }
        }
        return images
    }
}
