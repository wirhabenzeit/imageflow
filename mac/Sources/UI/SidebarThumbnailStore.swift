import CoreGraphics
import Foundation
import ImageIO

private let sidebarThumbnailMaxPixelSize = 560

/// ImageIO downsample used by the sidebar. This stays off the main thread and does not
/// retain the full-size sheet or an embedded preview that could be smaller than the tile.
private func sidebarDecodeThumbnail(url: URL, maxPixelSize: Int) -> CGImage? {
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

/// Bounded LRU keyed by `SheetItem.id`. Revisions create new identities, so a replaced
/// sheet can never pick up the previous revision's image. Duplicate requests are coalesced.
@MainActor
public final class SidebarThumbnailStore {
    /// Tiles configured without decoded artwork, cumulative (tests check it does not grow when previews are replaced).
    public var blankedTiles = 0
    public static let shared = SidebarThumbnailStore()

    private let decodeQueue = DispatchQueue(
        label: "ch.wirhabenzeit.imageflow.sidebar.thumbnails",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let maxEntries: Int
    private let maxCost: Int

    private var images: [UUID: CGImage] = [:]
    private var costs: [UUID: Int] = [:]
    private var recency: [UUID] = []
    private var totalCost = 0
    private var inFlight = Set<UUID>()
    private var waiters: [UUID: [(CGImage?) -> Void]] = [:]
    private var failed = Set<UUID>()
    private var memoryPressure: MemoryPressureWatch?

    init(maxEntries: Int = 128, maxCost: Int = 48 * 1024 * 1024) {
        (self.maxEntries, self.maxCost) = (max(1, maxEntries), maxCost)
        memoryPressure = MemoryPressureWatch { [weak self] in self?.relieve($0) }
    }

    /// Gives memory back: the older half of what the store may hold on a warning, and everything when it is critical. A tile keeps the picture it shows.
    func relieve(_ pressure: DispatchSource.MemoryPressureEvent) {
        if pressure.contains(.critical) { clear() } else { trim(entries: maxEntries / 2, cost: maxCost / 2) }
    }

    public func evict(itemIDs: Set<UUID>) {
        guard !itemIDs.isEmpty else { return }
        for id in itemIDs {
            images.removeValue(forKey: id)
            if let cost = costs.removeValue(forKey: id) { totalCost -= cost }
            failed.remove(id)
        }
        recency.removeAll { itemIDs.contains($0) }
    }

    public func clear() {
        images.removeAll()
        costs.removeAll()
        recency.removeAll()
        failed.removeAll()
        totalCost = 0
    }

    public func cachedImage(for id: UUID) -> CGImage? {
        guard let image = images[id] else { return nil }
        touch(id)
        return image
    }

    func hasFailed(_ id: UUID) -> Bool {
        failed.contains(id)
    }

    /// Decodes a replacement before it is shown, so a tile never drops its old artwork for a loading state.
    public func prepare(_ item: SheetItem) async {
        guard cachedImage(for: item.id) == nil, item.isReadable else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            request(item: item) { _ in done.resume() }
        }
    }

    /// Returns immediately for cached, failed or unreadable items. Otherwise calls `completion`
    /// on the main actor, once per request, when the decode finishes.
    func request(item: SheetItem, completion: @escaping (CGImage?) -> Void) {
        let id = item.id
        if let image = cachedImage(for: id) {
            completion(image)
            return
        }
        // An unreadable placeholder has no pixels to decode: answer at once instead of dispatching a doomed
        // background read, and do not remember it in `failed` (its file appears once the preview renders).
        guard item.isReadable else {
            completion(nil)
            return
        }
        if failed.contains(id) {
            completion(nil)
            return
        }
        if inFlight.contains(id) {
            waiters[id, default: []].append(completion)
            return
        }

        inFlight.insert(id)
        waiters[id] = [completion]
        let url = item.url, isExchanged = item.isExchanged
        let maxPixelSize = sidebarThumbnailMaxPixelSize
        decodeQueue.async { [weak self] in
            let decoded = sidebarDecodeThumbnail(url: url, maxPixelSize: maxPixelSize)
            let image = isExchanged ? decoded.flatMap(exchangingHalves) : decoded
            Task { @MainActor [weak self] in
                self?.finish(id: id, image: image)
            }
        }
    }

    private func finish(id: UUID, image: CGImage?) {
        inFlight.remove(id)
        let callbacks = waiters.removeValue(forKey: id) ?? []
        if let image {
            failed.remove(id)
            store(image, for: id)
        } else {
            failed.insert(id)
            if failed.count > 1024 { failed.removeAll() }
        }
        for callback in callbacks {
            callback(image)
        }
    }

    /// Has the tile of a sheet whose pages are swapped at once, from that of the sheet it stands in for.
    public func exchange(_ item: SheetItem, for standIn: SheetItem) {
        if let image = cachedImage(for: item.id).flatMap(exchangingHalves) { store(image, for: standIn.id) }
    }

    private func store(_ image: CGImage, for id: UUID) {
        if let oldCost = costs[id] {
            totalCost -= oldCost
        }
        images[id] = image
        let cost = max(0, image.bytesPerRow) * max(0, image.height)
        costs[id] = cost
        totalCost += cost
        touch(id)
        trim(entries: maxEntries, cost: maxCost)
    }

    /// Drops the least recently used until no more than this is left, but never the last one.
    private func trim(entries: Int, cost: Int) {
        while (recency.count > entries || totalCost > cost), recency.count > 1 {
            let victim = recency.removeFirst()
            images.removeValue(forKey: victim)
            if let victimCost = costs.removeValue(forKey: victim) {
                totalCost -= victimCost
            }
        }
    }

    private func touch(_ id: UUID) {
        if let index = recency.firstIndex(of: id) {
            recency.remove(at: index)
        }
        recency.append(id)
    }
}
