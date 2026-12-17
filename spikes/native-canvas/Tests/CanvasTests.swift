import XCTest
import SwiftUI
@testable import NativeCanvas

final class CanvasTests: XCTestCase {
    @MainActor
    func testNavigationAndResizeDuringReload() throws {
        _ = NSApplication.shared
        let view = CanvasScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        let item = SheetItem(url: URL(fileURLWithPath: "/missing-placeholder.png"))
        let sheets = Array(repeating: item, count: 12)
        let coordinator = SheetCanvas(sheets: sheets, selection: .constant(0), revision: 1).makeCoordinator()
        coordinator.scrollView = view
        coordinator.sync(sheets: sheets, revision: 1, selection: 0)
        coordinator.sync(sheets: sheets, revision: 1, selection: 6)
        XCTAssertTrue(view.documentVisibleRect.intersects(view.document.sheetFrames[6]))
        let before = try XCTUnwrap(view.document.viewportAnchor(in: view))
        view.setFrameSize(NSSize(width: 640, height: 500))
        coordinator.sync(sheets: sheets, revision: 2, selection: 6)
        let after = try XCTUnwrap(view.document.viewportAnchor(in: view))
        XCTAssertEqual(before.sheetIndex, after.sheetIndex)
        XCTAssertEqual(before.v, after.v, accuracy: 0.005)
        XCTAssertEqual(view.document.selection, 6)
    }
}

extension CanvasTests {
    @MainActor
    func testStarterArtwork() async throws {
        guard let path = ProcessInfo.processInfo.environment["CANVAS_FIXTURE"] else {
            throw XCTSkip("Set CANVAS_FIXTURE to a starter capture directory")
        }
        _ = NSApplication.shared
        let rect = NSRect(x: 0, y: 0, width: 800, height: 500)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let view = CanvasScrollView(frame: rect)
        window.contentView = view
        let sheets = (1...17).map { index in
            SheetItem(url: URL(fileURLWithPath: path).appendingPathComponent(String(format: "sheet-%03d.png", index)))
        }
        XCTAssertTrue(sheets.allSatisfy { $0.image != nil })
        view.document.sheets = sheets
        view.updateDocumentLayout(preservingViewport: false)
        for (index, frame) in view.document.sheetFrames.enumerated() {
            view.document.scroll(frame.origin)
            let bitmap = try XCTUnwrap(view.document.bitmapImageRepForCachingDisplay(in: frame))
            // The first draw queues an asynchronous decode. Give the main actor
            // time to install the thumbnail before sampling the actual artwork.
            view.document.cacheDisplay(in: frame, to: bitmap)
            let width = frame.width * window.backingScaleFactor * view.magnification
            let key = SheetImageCache.Key(itemID: sheets[index].id, bucket: SheetImageCache.bucket(forPixelWidth: width))
            let deadline = ContinuousClock.now + .seconds(3)
            while SheetImageCache.shared.image(for: key) == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNotNil(SheetImageCache.shared.image(for: key))
            view.document.cacheDisplay(in: frame, to: bitmap)
            var colors = Set<NSColor>()
            for row in 1...19 {
                for column in 1...19 {
                    if let color = bitmap.colorAt(x: bitmap.pixelsWide * column / 20, y: bitmap.pixelsHigh * row / 20) {
                        colors.insert(color)
                    }
                }
            }
            XCTAssertGreaterThan(colors.count, 1, "Blank sheet at \(frame)")
        }
    }
}

extension CanvasTests {
    @MainActor
    func testFitAndScrollAway() throws {
        _ = NSApplication.shared
        let rect = NSRect(x: 100, y: 200, width: 800, height: 350)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let view = CanvasScrollView(frame: rect)
        window.contentView = view
        let sheets = Array(repeating: SheetItem(url: URL(fileURLWithPath: "/missing.png")), count: 6)
        var opened: CGRect?
        var finishes = 0
        let coordinator = SheetCanvas(sheets: sheets, selection: .constant(2), revision: 1,
            onEdit: { _, bounds in opened = bounds },
            onMove: { if $0 == nil { finishes += 1 } }, editRequest: 1).makeCoordinator()
        coordinator.attach(to: view)
        coordinator.sync(sheets: sheets, revision: 1, selection: 2)
        XCTAssertTrue(view.sheetFitsInViewport(2))
        XCTAssertLessThanOrEqual(try XCTUnwrap(opened).height, rect.height + 1)
        coordinator.parent.liveSheet = 2
        coordinator.sync(sheets: sheets, revision: 1, selection: 2)
        XCTAssertEqual(finishes, 0)
        view.contentView.scroll(to: .zero)
        coordinator.sync(sheets: sheets, revision: 1, selection: 2)
        coordinator.sync(sheets: sheets, revision: 1, selection: 2)
        XCTAssertEqual(finishes, 1)
    }
}

extension CanvasTests {
    func testPlaceholderSheetItemLayout() throws {
        let url = URL(fileURLWithPath: "/non-readable.psd")
        let item = SheetItem(url: url, placeholderSize: CGSize(width: 1600, height: 1000))
        XCTAssertEqual(item.url, url)
        XCTAssertFalse(item.isReadable)
        XCTAssertNil(item.image)
        XCTAssertEqual(item.pixelSize, CGSize(width: 1600, height: 1000))
        XCTAssertEqual(item.aspectRatio, 1.6, accuracy: 0.0001)

        let fallback = SheetItem(url: url, placeholderSize: .zero)
        XCTAssertFalse(fallback.isReadable)
        XCTAssertEqual(fallback.aspectRatio, 4.0 / 3.0, accuracy: 0.0001)
        XCTAssertGreaterThan(fallback.pixelSize.width, 0)
        XCTAssertGreaterThan(fallback.pixelSize.height, 0)

        let normal = SheetItem(url: URL(fileURLWithPath: "/missing-placeholder.png"))
        XCTAssertFalse(normal.isReadable)
        XCTAssertEqual(normal.aspectRatio, 4.0 / 3.0, accuracy: 0.0001)
    }

    func testNextPreviewIndexPrefersVisibleUnrenderedExcludingSelected() {
        let visible = CGRect(x: 0, y: 100, width: 400, height: 200)
        let frames = [
            CGRect(x: 0, y: -300, width: 400, height: 100),
            CGRect(x: 0, y: 10, width: 400, height: 100),
            CGRect(x: 0, y: 120, width: 400, height: 100),
            CGRect(x: 0, y: 320, width: 400, height: 100)
        ]
        // Sheet 2 is selected and visible, but sheet 1 is also visible and unrendered.
        XCTAssertEqual(nextPreviewIndex(excluding: [], selected: 2, frames: frames, visible: visible), 1)
        // Nearest visible centre wins when two visible sheets are unrendered.
        XCTAssertEqual(nextPreviewIndex(excluding: [], selected: 0, frames: frames, visible: visible), 2)
        // Back the editor before prefetching distant sheets, then follow a viewport jump.
        XCTAssertEqual(nextPreviewIndex(excluding: [1], selected: 2, frames: frames, visible: visible), 2)
        XCTAssertEqual(nextPreviewIndex(excluding: [1, 2], selected: 2, frames: frames, visible: visible), 3)
        XCTAssertEqual(nextPreviewIndex(excluding: [1, 2], selected: 2, frames: frames, visible: frames[0]), 0)
        XCTAssertEqual(nextPreviewIndex(excluding: [0, 1, 3], selected: 2, frames: frames, visible: visible), 2)
        XCTAssertEqual(nextPreviewIndex(excluding: [0, 1, 2, 3], selected: 2, frames: frames, visible: visible), nil)
    }
}

extension CanvasTests {
    @MainActor
    func testEnteringVisibleSpreadPreservesPosition() throws {
        _ = NSApplication.shared
        let rect = NSRect(x: 100, y: 200, width: 700, height: 900)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let view = CanvasScrollView(frame: rect)
        window.contentView = view
        view.document.sheets = Array(repeating: SheetItem(url: URL(fileURLWithPath: "/missing.png")), count: 6)
        view.updateDocumentLayout(preservingViewport: false)
        let frame = view.document.sheetFrames[2]
        view.contentView.scroll(to: CGPoint(x: 0, y: frame.minY - 40))
        XCTAssertTrue(view.sheetFitsInViewport(2))
        let before = try XCTUnwrap(view.electronBounds(forSheet: 2))
        view.focusSheetForEditing(2)
        XCTAssertEqual(view.electronBounds(forSheet: 2), before)
    }
}
