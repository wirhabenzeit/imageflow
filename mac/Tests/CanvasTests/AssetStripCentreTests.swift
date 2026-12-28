import AppKit
@testable import ImageFlowCanvas
@testable import ImageFlowUI
import XCTest

/// What is in the middle of the asset strip stays there, whatever size and form the strip gets.
@MainActor
final class AssetStripCentreTests: XCTestCase {
    func testTheMiddleIsAPlaceInATile() throws {
        let tiles: [(id: String, span: ClosedRange<CGFloat>)] = [("a", 0...100), ("b", 110...210), ("c", 220...320)]
        let inside = try XCTUnwrap(AssetStripCentre(at: 135, of: tiles))
        XCTAssertEqual(inside.id, "b")
        XCTAssertEqual(inside.fraction, 0.25)
        XCTAssertEqual(inside.beyond, 0)
        // Its tile is twice as wide and elsewhere.
        XCTAssertEqual(inside.offset(tile: 1000...1200, viewport: 300, content: 5000), 1050 - 150)
        // In a gap: as far from the tile, however wide that is.
        let between = try XCTUnwrap(AssetStripCentre(at: 213, of: tiles))
        XCTAssertEqual(between.id, "b")
        XCTAssertEqual(between.offset(tile: 1000...1200, viewport: 300, content: 5000), 1203 - 150)
        // Not past the ends, nor in a list that is narrower than the strip.
        XCTAssertEqual(inside.offset(tile: 10...20, viewport: 300, content: 5000), 0)
        XCTAssertEqual(inside.offset(tile: 4900...5000, viewport: 300, content: 5000), 4700)
        XCTAssertEqual(inside.offset(tile: 110...210, viewport: 900, content: 400), 0)
        XCTAssertNil(AssetStripCentre(at: 10, of: []))
    }

    /// 60 photos of five days, with other shapes.
    private func strip() -> (window: NSWindow, strip: AssetStripView) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let strip = AssetStripView(frame: NSRect(x: 0, y: 0, width: 900, height: AssetStripView.stripHeight))
        window.contentView?.addSubview(strip)
        strip.apply(AssetState(photos: (0..<60).map { n in
            var photo = PhotoAsset(id: "p\(n)", title: "p\(n)", fileName: "p\(n).jpg", thumbnailPath: nil, originalPath: nil, rating: nil, flag: nil, usage: "", unused: true,
                                   aspectRatio: [1.5, 0.67, 1.78, 1][n % 4])
            photo.captured = String(format: "2024-07-%02dT10:%02d:00", 8 + n / 12, n % 60)
            return photo
        }, texts: []))
        var options = strip.viewOptions
        options.grouping = .day
        strip.setViewOptions(options)
        strip.layoutSubtreeIfNeeded()
        return (window, strip)
    }
    private func resize(_ strip: AssetStripView, width: CGFloat = 900, height: CGFloat) {
        strip.setFrameSize(NSSize(width: width, height: height))
        strip.layoutSubtreeIfNeeded()
    }

    func testResizingAndTheCompactRowKeepTheMiddle() throws {
        let (window, strip) = strip()
        defer { window.close() }
        strip.select(ids: ["p30"])
        strip.layoutSubtreeIfNeeded()
        let middle = try XCTUnwrap(strip.centreID), offset = strip.scrolledBy
        XCTAssertGreaterThan(offset, 500)
        for height in [200, 260, 420, 126, 300, AssetStripView.stripHeight] {
            resize(strip, height: height)
            XCTAssertEqual(strip.centreID, middle, "at \(height)")
        }
        XCTAssertEqual(strip.scrolledBy, offset, accuracy: 1, "there and back")
        for _ in 0..<2 {
            strip.compact = true
            XCTAssertEqual(strip.centreID, middle, "compact, not yet lower")
            resize(strip, height: AssetStripView.compactHeight)
            XCTAssertEqual(strip.centreID, middle, "compact")
            strip.compact = false
            resize(strip, height: AssetStripView.stripHeight)
            XCTAssertEqual(strip.centreID, middle, "in full again")
            XCTAssertEqual(strip.scrolledBy, offset, accuracy: 1)
        }
        for width in [600, 1200, 900] {
            resize(strip, width: CGFloat(width), height: AssetStripView.stripHeight)
            XCTAssertEqual(strip.centreID, middle, "\(width) wide")
        }
        XCTAssertEqual(strip.scrolledBy, offset, accuracy: 1)
    }

    func testAnEndOfTheListDoesNotLoseTheMiddle() throws {
        let (window, strip) = strip()
        defer { window.close() }
        // Near the end the compact row cannot show it in the middle; the full one then can again.
        strip.select(ids: ["p59"])
        strip.layoutSubtreeIfNeeded()
        let middle = try XCTUnwrap(strip.centreID), offset = strip.scrolledBy
        strip.compact = true
        resize(strip, height: AssetStripView.compactHeight)
        strip.compact = false
        resize(strip, height: AssetStripView.stripHeight)
        XCTAssertEqual(strip.centreID, middle)
        XCTAssertEqual(strip.scrolledBy, offset, accuracy: 1)
    }

    func testABookOpensAtTheBeginningOfItsList() {
        let (window, strip) = strip()
        defer { window.close() }
        // Its own height and the window's width come after its assets.
        resize(strip, width: 700, height: 300)
        XCTAssertEqual(strip.scrolledBy, 0)
    }

    private final class UsedWindow: NSWindow {
        var isUsed = true
        override var isMainWindow: Bool { isUsed }
    }

    func testTheRingOfASelectedTile() throws {
        _ = NSApplication.shared
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            let window = UsedWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 90), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: look)
            let item = AssetPhotoItem()
            item.view.frame = NSRect(x: 0, y: 0, width: 120, height: 90)
            window.contentView = item.view
            item.configure(photo: PhotoAsset(id: "p", title: "p", fileName: "p.jpg", thumbnailPath: nil, originalPath: nil, rating: nil, flag: nil, usage: "", unused: true, aspectRatio: nil), at: 0, selected: true, detail: AssetTileDetail())
            // Both captured alike, as a capture has the colour space of the display.
            func edge(of view: NSView) throws -> NSColor {
                view.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds)), scale = bitmap.pixelsWide / 120
                view.cacheDisplay(in: view.bounds, to: bitmap)
                return try XCTUnwrap(bitmap.colorAt(x: scale, y: 45 * scale))
            }
            func assertEdge(_ wanted: NSColor, _ what: String) throws {
                let plain = NSBox(frame: item.view.bounds)
                (plain.boxType, plain.borderWidth, plain.fillColor, plain.appearance) = (.custom, 0, wanted, window.appearance)
                item.view.superview?.addSubview(plain)
                defer { plain.removeFromSuperview() }
                let drawn = try edge(of: item.view), reference = try edge(of: plain)
                XCTAssertEqual(drawn.redComponent, reference.redComponent, accuracy: 0.03, what)
                XCTAssertEqual(drawn.greenComponent, reference.greenComponent, accuracy: 0.03, what)
                XCTAssertEqual(drawn.blueComponent, reference.blueComponent, accuracy: 0.03, what)
            }
            try assertEdge(.controlAccentColor, "\(look.rawValue) in use")
            window.isUsed = false
            NotificationCenter.default.post(name: NSWindow.didResignMainNotification, object: window)
            try assertEdge(.systemGray, "\(look.rawValue) not in use")
        }
    }
}
