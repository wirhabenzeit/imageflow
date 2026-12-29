import AppKit
import XCTest
@testable import ImageFlowMacViews
@testable import ImageFlowUI

/// What the caches of decoded pictures give back when the system runs short of memory.
@MainActor
final class MemoryPressureTests: XCTestCase {
    private func image() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    private func files(_ count: Int) throws -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image()).representation(using: .png, properties: [:]))
        return try (0..<count).map {
            let file = folder.appendingPathComponent("\($0).png")
            try png.write(to: file)
            return file
        }
    }

    private func key(_ id: UUID) -> SheetImageCache.Key { .init(itemID: id, bucket: 256) }

    func testAWarningLeavesTheSheetsThatACanvasOrAnAnimationHolds() throws {
        let cache = SheetImageCache(), shown = UUID(), pinned = UUID(), other = UUID()
        cache.retain(itemIDs: [shown], owner: ObjectIdentifier(self))
        cache.addPins([pinned])
        for id in [shown, pinned, other] { cache.store(try image(), for: key(id)) }
        cache.relieve(.warning)
        XCTAssertNotNil(cache.image(for: key(shown)))
        XCTAssertNotNil(cache.image(for: key(pinned)))
        XCTAssertNil(cache.image(for: key(other)))
    }

    /// The canvas does not say again which sheets it shows before it asks for them: they have to be kept once they are decoded.
    func testCriticalPressureEmptiesTheSheetsAndThoseOnShowComeBack() async throws {
        let cache = SheetImageCache(), item = SheetItem(url: try files(1)[0]), pinned = UUID()
        cache.retain(itemIDs: [item.id], owner: ObjectIdentifier(self))
        cache.addPins([pinned])
        for id in [item.id, pinned] { cache.store(try image(), for: key(id)) }
        cache.relieve(.critical)
        XCTAssertNil(cache.image(for: key(item.id)))
        XCTAssertNil(cache.image(for: key(pinned)))
        XCTAssertEqual(cache.pinnedItemIDs, [pinned])
        await withCheckedContinuation { done in
            XCTAssertNil(cache.request(item: item, bucket: 256) { done.resume() })
        }
        XCTAssertNotNil(cache.image(for: key(item.id)))
    }

    func testThumbnailsGoByAgeOnAWarningAndAllOfThemWhenItIsCritical() async throws {
        let cache = AssetThumbnailCache(maxEntries: 4), paths = try files(4).map(\.path)
        for path in paths { await withCheckedContinuation { done in _ = cache.request(path: path) { _ in done.resume() } } }
        XCTAssertNotNil(cache.cachedImage(for: paths[0]), "used last")
        cache.relieve(.warning)
        XCTAssertEqual(paths.filter { cache.cachedImage(for: $0) != nil }, [paths[0], paths[3]])
        cache.relieve(.critical)
        XCTAssertEqual(paths.filter { cache.cachedImage(for: $0) != nil }, [])
    }
}

/// Two pages of a preview pass and a capture of the live sheet write previews at the same time.
final class PreviewWritesTests: XCTestCase {
    private let live = URL(fileURLWithPath: "/previews/live.png"), other = URL(fileURLWithPath: "/previews/other.png")

    func testAWriteOfAnotherSheetLeavesACaptureTheLatest() {
        var writes = PreviewWrites()
        let drawn = writes.begin(live, by: .pass), captured = writes.begin(live, by: .capture)
        // The other page of the pass comes to its next sheet before the first one is back from the disk.
        let next = writes.begin(other, by: .pass)
        XCTAssertFalse(writes.isLatest(drawn), "the capture replaced it")
        XCTAssertTrue(writes.isCaptured(live))
        XCTAssertTrue(writes.isLatest(captured))
        XCTAssertTrue(writes.isLatest(next))
        XCTAssertFalse(writes.isCaptured(other))
    }

    func testALaterPreviewOfTheSameSheetReplacesTheCapture() {
        var writes = PreviewWrites()
        let captured = writes.begin(live, by: .capture), drawn = writes.begin(live, by: .pass)
        XCTAssertFalse(writes.isLatest(captured))
        XCTAssertTrue(writes.isLatest(drawn))
        XCTAssertFalse(writes.isCaptured(live))
    }
}

/// Focus Mode in one window hides its panels, and the other windows go on remembering theirs.
@MainActor
final class PanelPersistenceTests: XCTestCase {
    func testOnlyAWindowThatPersistsIsRemembered() {
        let panel = "test-" + UUID().uuidString
        defer { for key in ["mode", "size"] { UserDefaults.standard.removeObject(forKey: "panels.\(panel).\(key)") } }
        PanelPreferences.save(panel, mode: .compact, size: 200, persists: true)
        PanelPreferences.save(panel, mode: .hidden, size: 300, persists: false)
        XCTAssertEqual(PanelPreferences.mode(panel), .compact)
        XCTAssertEqual(PanelPreferences.size(panel), 200)
        PanelPreferences.save(panel, mode: .expanded, persists: true)
        XCTAssertEqual(PanelPreferences.mode(panel), .expanded, "nothing one window does holds for the next")
    }
}
