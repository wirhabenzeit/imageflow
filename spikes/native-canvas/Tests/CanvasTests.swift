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
    func testStarterArtwork() throws {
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
        for frame in view.document.sheetFrames {
            view.document.scrollToVisible(frame)
            let bitmap = try XCTUnwrap(view.document.bitmapImageRepForCachingDisplay(in: frame))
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
