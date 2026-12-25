import AppKit
import ImageIO

/// Decoded layout preview tiles for the Inspector's Page Template picker, keyed by the spread's
/// `previewKey`. One batch holds every tile of one spread, so a spread revisited finds its decoded
/// previews at once instead of rendering again. Bounded LRU: the capacity counts spreads.
///
/// Main-actor isolated: every dictionary read and write happens on the main actor, while the ImageIO
/// decoding itself runs on a private queue and the results are stored when it completes.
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
    private let decodeQueue = DispatchQueue(
        label: "ch.wirhabenzeit.imageflow.inspector.decode",
        qos: .userInitiated,
        attributes: .concurrent
    )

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

    /// Stores already-decoded tiles directly under `previewKey` without an intermediate PNG round-trip.
    @discardableResult
    func storeImages(_ images: [String: CGImage], for previewKey: String, isOwed: Bool = false) -> [String: CGImage] {
        if !images.isEmpty, !previewKey.isEmpty {
            store(images, for: previewKey)
            if isOwed { owed.insert(previewKey) } else { owed.remove(previewKey) }
        }
        return images
    }

    /// Decodes the captured PNGs off the main thread, stores the batch under `previewKey`, and returns
    /// the decoded tiles keyed like the PNGs. Tiles that fail to decode are dropped; a batch in which
    /// nothing decoded is not stored, so it is rendered again rather than cached as empty.
    func decodeAndStore(_ pngs: [String: Data], for previewKey: String, isOwed: Bool = false) async -> [String: CGImage] {
        let images: [String: CGImage] = await withCheckedContinuation { continuation in
            decodeQueue.async {
                continuation.resume(returning: pngs.compactMapValues { Self.decode($0) })
            }
        }
        return storeImages(images, for: previewKey, isOwed: isOwed)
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

    /// Pure ImageIO work, safe to run from any queue: reads no cache state.
    private nonisolated static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
