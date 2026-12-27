import CoreGraphics

/// Decoded layout preview tiles for the Inspector's Page Template picker, keyed by the spread's
/// `previewKey`. One batch holds every tile of one spread, so a spread revisited finds its decoded
/// previews at once instead of rendering again. Bounded LRU: the capacity counts spreads.
@MainActor
final class LayoutPreviewCache {
    static let shared = LayoutPreviewCache()

    /// Spreads whose tiles are kept. The picker shows one spread at a time; these cover going back and forth in a part
    /// of the book. A tile stays compressed, some tens of kilobytes, so this is a few megabytes.
    private let capacity: Int
    /// The batches that lack a picture their template draws, such as a map: shown, but drawn once more.
    private var owed: Set<String> = []
    private var batches: [String: [String: CGImage]] = [:]
    /// Least-recently-used order of the cached `previewKey`s.
    private var order: [String] = []

    init(capacity: Int = 32) {
        self.capacity = max(1, capacity)
    }

    func clear() {
        batches.removeAll()
        order.removeAll()
        owed.removeAll()
    }

    /// The spread's decoded tiles, marked recently used; nil when none are cached.
    func cached(for previewKey: String) -> [String: CGImage]? {
        guard let images = batches[previewKey] else { return nil }
        touch(previewKey)
        return images
    }

    func isOwed(_ previewKey: String) -> Bool { owed.contains(previewKey) }

    /// Stores the tiles under `previewKey`; a batch without any is not stored, so it is rendered again rather than cached as empty.
    @discardableResult
    func storeImages(_ images: [String: CGImage], for previewKey: String, isOwed: Bool = false) -> [String: CGImage] {
        if !images.isEmpty, !previewKey.isEmpty {
            store(images, for: previewKey)
            if isOwed { owed.insert(previewKey) } else { owed.remove(previewKey) }
        }
        return images
    }

    private func store(_ images: [String: CGImage], for previewKey: String) {
        batches[previewKey] = images
        touch(previewKey)
        while order.count > capacity {
            let victim = order.removeFirst()
            batches.removeValue(forKey: victim)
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
