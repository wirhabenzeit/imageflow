import CoreGraphics
import Dispatch
import Foundation

/// The pictures of the sidebar's tiles, by `SheetItem.id`. Another preview of a sheet has an identity of its own, so it never shows the picture of the one before.
@MainActor
public final class SidebarThumbnailStore {
    /// Tiles configured without decoded artwork, cumulative (tests check it does not grow when previews are replaced).
    public var blankedTiles = 0
    public static let shared = SidebarThumbnailStore()
    /// Of the longer side.
    private nonisolated static let maxPixelSize = 560

    private let images: ImageLRUCache<UUID>

    init(maxEntries: Int = 128, maxCost: Int = 48 * 1024 * 1024) { images = ImageLRUCache(maxEntries: maxEntries, maxCost: maxCost) }

    func relieve(_ pressure: DispatchSource.MemoryPressureEvent) { images.relieve(pressure) }
    public func evict(itemIDs: Set<UUID>) { images.evict(itemIDs) }
    public func clear() { images.clear() }
    public func cachedImage(for id: UUID) -> CGImage? { images.cachedImage(for: id) }
    func hasFailed(_ id: UUID) -> Bool { images.hasFailed(id) }

    /// Decodes a replacement before it is shown, so a tile never drops its old artwork for a loading state.
    public func prepare(_ item: SheetItem) async {
        guard cachedImage(for: item.id) == nil, item.isReadable else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            request(item: item) { _ in done.resume() }
        }
    }

    /// `completion` gets the picture once, and at once where it is known that there is one or none.
    func request(item: SheetItem, completion: @escaping (CGImage?) -> Void) {
        // A placeholder has no file yet: there is nothing to read, and nothing to remember as unreadable, as the file appears once the preview is drawn.
        if cachedImage(for: item.id) == nil, !item.isReadable { return completion(nil) }
        let url = item.url, isExchanged = item.isExchanged
        images.request(item.id, completion: completion) {
            let image = CGImage.downsampled(url, maxPixelSize: Self.maxPixelSize)
            return isExchanged ? image.flatMap(exchangingHalves) : image
        }
    }

    /// Has the tile of a sheet whose pages are swapped at once, from that of the sheet it stands in for.
    public func exchange(_ item: SheetItem, for standIn: SheetItem) {
        if let image = cachedImage(for: item.id).flatMap(exchangingHalves) { images.store(image, for: standIn.id) }
    }
}
