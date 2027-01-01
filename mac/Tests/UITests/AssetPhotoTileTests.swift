import ImageFlowBookCore
import CoreGraphics
import ImageIO
@testable import ImageFlowUI
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@MainActor
final class AssetPhotoTileTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "tiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try FileManager.default.removeItem(at: folder) }

    private func photo(_ id: String, thumbnail: String? = nil, original: String? = nil, rating: Int? = nil, flag: PhotoFlag? = nil, usage: String = "Page 3", unused: Bool = false) -> AssetItem {
        AssetItem(.photo(.init(aspectRatio: 1.5, rating: rating, flag: flag)), source: id, name: "Harbour", fileName: "\(id).jpg", provider: .package, usage: usage, isUnused: unused, thumbnailPath: thumbnail, path: original)
    }
    /// A picture as wide as said, by which the tests tell them apart.
    private func file(_ name: String, width: Int) throws -> String {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: 10, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let url = folder.appending(path: name)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url.path
    }
    private func model() -> AssetPhotoTileModel { AssetPhotoTileModel(thumbnails: AssetThumbnailCache(), large: AssetThumbnailCache(maxPixelSize: 1200)) }
    private func wait(_ what: String, until isSo: () -> Bool) async throws {
        for _ in 0..<500 where !isSo() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isSo(), what)
    }

    func testBadgesFollowThePhotoAndTheViewSettings() {
        let one = AssetItem(.photo(.init(rating: 4, flag: .pick, color: .red, isFavorite: true, captured: "2025-08-02T09:05:00", isEstimated: true)), source: "a", name: "Harbour", fileName: "a.jpg",
                            provider: .linked, usage: "Page 3", places: [.init("Page 3", sheet: "coast"), .init("Book settings", sheet: nil)], isUnused: false)
        let bare = AssetPhotoBadges(one, detail: AssetTileDetail())
        XCTAssertEqual([bare.count, bare.time, bare.state, bare.mark], ["✓", nil, nil, "flag.fill"])
        XCTAssertNil(bare.source)
        XCTAssertEqual(bare.color, .red)
        XCTAssertEqual(bare.label, "Harbour, Page 3")
        XCTAssertEqual(bare.help, "Harbour\na.jpg\nPage 3")

        let full = AssetPhotoBadges(one, detail: AssetTileDetail(showSourceBadge: true, showCaptureTime: true, timeOnly: true))
        XCTAssertEqual(full.source, .linked)
        XCTAssertEqual(full.time, "~09:05")

        // The mark that is hidden leaves its place to the next one.
        XCTAssertEqual(AssetPhotoBadges(one, detail: AssetTileDetail(hiddenMarks: [.flag])).mark, "heart.fill")
        XCTAssertEqual(AssetPhotoBadges(one, detail: AssetTileDetail(hiddenMarks: [.flag, .heart])).mark, "4.circle.fill")
        XCTAssertNil(AssetPhotoBadges(one, detail: AssetTileDetail(hiddenMarks: [.flag, .heart, .stars])).mark)
        XCTAssertNil(AssetPhotoBadges(one, detail: AssetTileDetail(hiddenMarks: [.color])).color)
        XCTAssertEqual(AssetPhotoBadges(photo("five", rating: 5), detail: AssetTileDetail()).mark, "star.fill")
    }

    /// A mark in one colour with what it lies on is a blank dot: then these look alike.
    func testEveryMarkLooksDifferent() throws {
        var seen: [String: Data] = [:]
        let photos = (1...5).map { (stars: Int) in photo("\(stars)", rating: stars) } + [photo("pick", flag: .pick), photo("reject", flag: .reject)]
        for photo in photos {
            let renderer = ImageRenderer(content: AssetMarkChip(symbol: try XCTUnwrap(AssetPhotoBadges(photo, detail: AssetTileDetail()).mark), color: nil).frame(width: 30, height: 20))
            renderer.scale = 2
            let pixels = try XCTUnwrap(renderer.cgImage?.dataProvider?.data as Data?)
            for (other, theirs) in seen { XCTAssertNotEqual(pixels, theirs, "\(photo.source) and \(other)") }
            seen[photo.source] = pixels
        }
    }

    func testARejectedPhotoIsDimmedWhileItsFlagShows() {
        XCTAssertTrue(AssetPhotoBadges(photo("a", flag: .reject), detail: AssetTileDetail()).isDimmed)
        XCTAssertFalse(AssetPhotoBadges(photo("a", flag: .reject), detail: AssetTileDetail(hiddenMarks: [.flag])).isDimmed)
    }

    func testTheTooltipHasTheWholeReason() {
        var gone = photo("a", usage: "", unused: true)
        (gone.state, gone.problem) = (.missing, "The file is not there")
        let badges = AssetPhotoBadges(gone, detail: AssetTileDetail())
        XCTAssertEqual(badges.state, "Missing")
        XCTAssertEqual(badges.label, "Harbour, not placed, Missing")
        XCTAssertEqual(badges.help, "Harbour\na.jpg\nNot placed\nThe file is not there")
    }

    func testAPhotoKeepsItsPictureUntilTheNextOneIsRead() async throws {
        let tile = model(), first = try file("first.png", width: 20), second = try file("second.png", width: 30)
        tile.show(photo("a", thumbnail: first), isSelected: false, detail: AssetTileDetail())
        XCTAssertEqual(tile.loadState, .loading)
        try await wait("the first") { tile.image?.width == 20 }
        XCTAssertEqual(tile.loadState, .loaded)

        // A new preview of the same photo.
        tile.show(photo("a", thumbnail: second), isSelected: false, detail: AssetTileDetail())
        XCTAssertEqual(tile.image?.width, 20)
        try await wait("the second") { tile.image?.width == 30 }

        // Another photo in the same tile never shows the one before.
        tile.show(photo("b", thumbnail: try file("other.png", width: 40)), isSelected: false, detail: AssetTileDetail())
        XCTAssertNil(tile.image)
        // The tile is used again before the picture is there: that one is dropped.
        tile.show(photo("a", thumbnail: first), isSelected: true, detail: AssetTileDetail())
        XCTAssertEqual(tile.image?.width, 20, "read before")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(tile.image?.width, 20)
        XCTAssertTrue(tile.isSelected)
    }

    func testAPhotoWithoutAPicture() async throws {
        let tile = model()
        tile.show(photo("a"), isSelected: false, detail: AssetTileDetail())
        XCTAssertEqual(tile.loadState, .failed)
        var pending = photo("b")
        pending.state = .pending
        tile.show(pending, isSelected: false, detail: AssetTileDetail())
        XCTAssertEqual(tile.loadState, .loading)
        tile.show(photo("c", thumbnail: folder.appending(path: "none.png").path), isSelected: false, detail: AssetTileDetail())
        XCTAssertEqual(tile.loadState, .loading)
        try await wait("no such file") { tile.loadState == .failed }
    }

    func testATallTileTakesThePhotosOwnFile() async throws {
        let tile = model(), photo = photo("a", thumbnail: try file("small.png", width: 20), original: try file("own.png", width: 600))
        tile.show(photo, isSelected: false, detail: AssetTileDetail(isLarge: true))
        try await wait("its own file") { tile.image?.width == 600 }
        // A refresh of the strip does not fall back to the thumbnail, a lower panel does.
        tile.show(photo, isSelected: false, detail: AssetTileDetail(showCaptureTime: true, isLarge: true))
        XCTAssertEqual(tile.image?.width, 600)
        tile.show(photo, isSelected: false, detail: AssetTileDetail())
        try await wait("the thumbnail") { tile.image?.width == 20 }
    }
}
