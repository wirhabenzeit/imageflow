import AppKit
import ImageFlowUI
import ImageIO

/// Downsampled sheet previews, decoded off the main thread. Only the sheets the canvas retains (visible ones and
/// one neighbour each side) and the ones an animation pinned are kept, plus a few recently used ones.
/// Main-actor isolated: every dictionary read and write happens on the main actor, while the ImageIO decoding
/// itself runs on a private queue and completes on the main actor.
@MainActor
public final class SheetImageCache {
    public static let shared = SheetImageCache()

    public struct Key: Hashable, Sendable {
        let itemID: UUID
        let bucket: Int
    }

    /// Decoded widths. A sheet is decoded at the smallest one that covers its on-screen pixel width.
    public static let buckets = [256, 384, 512, 768, 1024, 1280, 1536, 2048, 2400]

    private let maxEntries: Int
    private let maxCost: Int
    private let decodeQueue = DispatchQueue(label: "ch.wirhabenzeit.imageflow.canvas.decode", qos: .userInitiated, attributes: .concurrent)
    private var images: [Key: CGImage] = [:]
    private var costs: [Key: Int] = [:]
    private var totalCost = 0
    private var pending: Set<Key> = []
    /// Completions of further requests for a decode already in flight.
    private var waiters: [Key: [@MainActor () -> Void]] = [:]
    private var lastUse: [Key: Int] = [:]
    private var clock = 0
    /// Retained sheets per canvas view (or nil for legacy callers/tests) so multiple open book windows never evict each other.
    private var retainedByOwner: [ObjectIdentifier?: Set<UUID>] = [:]
    private var retainedItemIDs: Set<UUID> = []
    /// Sheets an animation is about to show: stored when decoded and never evicted until unpinned. Ref-counted,
    /// so one animation finishing never unpins a sheet another still-running animation depends on.
    private var pinCounts: [UUID: Int] = [:]
    public var pinnedItemIDs: Set<UUID> { Set(pinCounts.keys) }
    private var memoryPressure: MemoryPressureWatch?

    public init(maxEntries: Int = 12, maxCost: Int = 96 * 1024 * 1024) {
        self.maxEntries = max(1, maxEntries)
        self.maxCost = max(1, maxCost)
        memoryPressure = MemoryPressureWatch { [weak self] in self?.relieve($0) }
    }

    /// Gives memory back: on a warning every image that no canvas and no animation holds, and all of them when it is critical. What is retained and
    /// pinned stays so, unlike after `clear`: the canvas decodes those sheets again when it next lays its tiles out, and keeps them.
    func relieve(_ pressure: DispatchSource.MemoryPressureEvent) {
        for key in Array(images.keys) where pressure.contains(.critical) || !retainedItemIDs.contains(key.itemID) && !pinCounts.keys.contains(key.itemID) {
            removeEntry(key)
        }
    }

    public static func bucket(forPixelWidth width: CGFloat) -> Int {
        buckets.first { CGFloat($0) >= max(1, width) } ?? buckets[buckets.count - 1]
    }

    private func removeEntry(_ key: Key) {
        images.removeValue(forKey: key)
        if let cost = costs.removeValue(forKey: key) { totalCost -= cost }
        lastUse.removeValue(forKey: key)
    }

    private func rebuildRetained() {
        var all = Set<UUID>()
        for ids in retainedByOwner.values { all.formUnion(ids) }
        retainedItemIDs = all
    }

    /// Evicts cached images for the given sheet IDs (e.g. when a book window closes).
    public func evict(itemIDs: Set<UUID>, owner: ObjectIdentifier? = nil) {
        if let owner { retainedByOwner.removeValue(forKey: owner) }
        guard !itemIDs.isEmpty else {
            if owner != nil { rebuildRetained() }
            return
        }
        for key in retainedByOwner.keys { retainedByOwner[key]?.subtract(itemIDs) }
        rebuildRetained()
        for key in Array(images.keys) where itemIDs.contains(key.itemID) && !pinCounts.keys.contains(key.itemID) {
            removeEntry(key)
        }
    }

    /// Drops all cached images when no book windows remain open.
    public func clear() {
        retainedByOwner.removeAll()
        retainedItemIDs.removeAll()
        images.removeAll()
        costs.removeAll()
        lastUse.removeAll()
        totalCost = 0
    }

    /// Keeps the images of these sheets (and pinned ones) and evicts every other.
    public func retain(itemIDs: Set<UUID>, owner: ObjectIdentifier? = nil) {
        retainedByOwner[owner] = itemIDs
        rebuildRetained()
        for key in Array(images.keys) where !retainedItemIDs.contains(key.itemID) && !pinCounts.keys.contains(key.itemID) {
            removeEntry(key)
        }
    }

    /// Pins these sheets for one caller at a time; every `addPins` needs a matching `removePins`.
    public func addPins(_ ids: Set<UUID>) {
        for id in ids { pinCounts[id, default: 0] += 1 }
    }

    /// Gives back the pins of one `addPins` call. A sheet stays pinned until its last holder removes it.
    public func removePins(_ ids: Set<UUID>) {
        for id in ids {
            guard let count = pinCounts[id] else { continue }
            if count > 1 {
                pinCounts[id] = count - 1
            } else {
                pinCounts.removeValue(forKey: id)
            }
        }
    }

    public func image(for key: Key) -> CGImage? {
        guard let image = images[key] else { return nil }
        touch(key)
        return image
    }

    /// The cached size of this sheet closest to `bucket`, preferring larger ones. Drawn while the exact size decodes
    /// (after a zoom or resize changes the bucket), so the sheet never falls back to a placeholder.
    public func nearestImage(for id: UUID, bucket: Int) -> CGImage? {
        let keys = images.keys.filter { $0.itemID == id }
        func cost(_ key: Key) -> Int { key.bucket >= bucket ? key.bucket - bucket : (bucket - key.bucket) * 4 }
        guard let key = keys.min(by: { cost($0) < cost($1) }) else { return nil }
        // Actively drawn fallbacks are in use: keep them fresh so the LRU does not evict them
        // while the target bucket decodes.
        touch(key)
        return images[key]
    }

    /// The cached image, or nil after starting a decode; `completion` then runs on the main actor when it is ready.
    @discardableResult
    public func request(item: SheetItem, bucket: Int, completion: @escaping @MainActor () -> Void) -> CGImage? {
        let key = Key(itemID: item.id, bucket: bucket)
        if let image = image(for: key) { return image }
        guard item.isReadable else { return nil }
        if pending.contains(key) {
            waiters[key, default: []].append(completion)
            return nil
        }
        pending.insert(key)
        let url = item.url, isExchanged = item.isExchanged
        let size = Self.decodeSize(item, bucket: bucket)
        decodeQueue.async { [weak self] in
            let decoded = Self.decode(url: url, maxPixelSize: size, isExchanged: isExchanged)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else {
                        completion()
                        return
                    }
                    self.pending.remove(key)
                    if let decoded, self.retainedItemIDs.contains(key.itemID) || self.pinnedItemIDs.contains(key.itemID) {
                        self.store(decoded, for: key)
                    }
                    completion()
                    for waiter in self.waiters.removeValue(forKey: key) ?? [] { waiter() }
                }
            }
        }
        return nil
    }

    /// Decodes a replacement preview before it is installed, so its first frame is not a placeholder. Install it with
    /// no suspension in between: the next draw evicts images of sheets the canvas does not show.
    public func prepareReplacement(_ item: SheetItem, pixelWidth: CGFloat) async {
        let bucket = Self.bucket(forPixelWidth: pixelWidth)
        let size = Self.decodeSize(item, bucket: bucket)
        let url = item.url, isExchanged = item.isExchanged
        let image: CGImage? = await withCheckedContinuation { continuation in
            decodeQueue.async { continuation.resume(returning: Self.decode(url: url, maxPixelSize: size, isExchanged: isExchanged)) }
        }
        if let image { store(image, for: Key(itemID: item.id, bucket: bucket)) }
    }

    /// Has the picture of a sheet whose pages are swapped at once, from what is there of the sheet it stands in for.
    public func exchange(_ item: SheetItem, for standIn: SheetItem) {
        guard let key = images.keys.filter({ $0.itemID == item.id }).max(by: { $0.bucket < $1.bucket }), let image = images[key].flatMap(exchangingHalves) else { return }
        store(image, for: Key(itemID: standIn.id, bucket: key.bucket))
    }

    public func store(_ image: CGImage, for key: Key) {
        // Evict any superseded zoom bucket for the same sheet now that this target bucket is ready:
        // keeping every intermediate zoom bucket for retained sheets bloats CG Raster Data across zooms.
        for existing in Array(images.keys) where existing.itemID == key.itemID && existing.bucket != key.bucket {
            removeEntry(existing)
        }
        if let old = costs[key] { totalCost -= old }
        let cost = max(0, image.bytesPerRow) * max(0, image.height)
        images[key] = image
        costs[key] = cost
        totalCost += cost
        touch(key)
        // Never evict below what the canvas retains plus what animations pinned. Dropping a visible sheet's only
        // image would make the next draw request it again, thrashing decode and eviction against each other.
        let limit = max(maxEntries, retainedItemIDs.count) + pinnedEntryCount
        guard images.count > limit || totalCost > maxCost else { return }
        let evictable = lastUse
            .filter { $0.key != key && !pinCounts.keys.contains($0.key.itemID) && !retainedItemIDs.contains($0.key.itemID) }
            .sorted { $0.value < $1.value }
        for (old, _) in evictable {
            guard images.count > limit || totalCost > maxCost else { break }
            removeEntry(old)
        }
    }

    private var pinnedEntryCount: Int {
        images.keys.filter { pinCounts.keys.contains($0.itemID) }.count
    }

    private func touch(_ key: Key) {
        clock += 1
        lastUse[key] = clock
    }

    /// The max pixel size to hand ImageIO so the decode is `bucket` pixels wide. `kCGImageSourceThumbnailMaxPixelSize`
    /// constrains the *longest* edge: for a portrait sheet that is its height, so the request is scaled by
    /// `height / width` (never past the source's longest edge) to decode portrait sheets at full target width.
    public static func decodeSize(_ item: SheetItem, bucket: Int) -> Int {
        let width = max(1, Int(item.pixelSize.width.rounded(.up)))
        let height = max(1, Int(item.pixelSize.height.rounded(.up)))
        guard item.pixelSize.height > item.pixelSize.width else {
            // Landscape or square: the width is the longest edge, so the bucket caps it directly.
            return min(bucket, width)
        }
        let scaled = Double(bucket) * Double(height) / Double(width)
        return max(1, Int(min(scaled, Double(max(width, height))).rounded(.up)))
    }

    /// Pure ImageIO work, safe to run from any queue: reads no cache state.
    private nonisolated static func decode(url: URL, maxPixelSize: Int, isExchanged: Bool) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        return isExchanged ? image.flatMap(exchangingHalves) : image
    }
}

/// Which write of each preview file came last, and who made it. The pages of a preview pass and a capture of the live sheet write at the same time, each
/// another sheet mostly: what one of them does is noted for its own file and says nothing of the others.
public struct PreviewWrites {
    public enum Source: Sendable { case pass, capture }
    public struct Token: Equatable, Sendable {
        public let file: URL
        fileprivate let number: Int
    }
    private var latest: [URL: (number: Int, source: Source)] = [:]

    public init() {}

    /// Claims the next write of `file`: every one before it is out of date from now on.
    public mutating func begin(_ file: URL, by source: Source) -> Token {
        let number = (latest[file]?.number ?? 0) + 1
        latest[file] = (number, source)
        return Token(file: file, number: number)
    }

    public func isLatest(_ token: Token) -> Bool { latest[token.file]?.number == token.number }
    /// Whether the last write of `file` was of a capture.
    public func isCaptured(_ file: URL) -> Bool { latest[file]?.source == .capture }
}
