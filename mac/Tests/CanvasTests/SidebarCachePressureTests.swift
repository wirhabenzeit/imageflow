import AppKit
import ImageFlowBookCore
@testable import ImageFlowMacViews
import ImageFlowUI
import SwiftUI
import XCTest

/// What the sidebar's tiles and the previews of the layout picker give back when the system runs short of memory.
@MainActor
final class SidebarCachePressureTests: XCTestCase {
    private func image() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    private func sheets(_ count: Int) throws -> [SheetItem] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image()).representation(using: .png, properties: [:]))
        return try (0..<count).map {
            let file = folder.appendingPathComponent("\($0).png")
            try png.write(to: file)
            return SheetItem(url: file)
        }
    }

    func testTheTilesUsedLastStayOnAWarningAndNoneWhenItIsCritical() async throws {
        let store = SidebarThumbnailStore(maxEntries: 4), sheets = try sheets(4)
        for sheet in sheets { await store.prepare(sheet) }
        XCTAssertNotNil(store.cachedImage(for: sheets[0].id), "used last")
        store.relieve(.warning)
        XCTAssertEqual(sheets.indices.filter { store.cachedImage(for: sheets[$0].id) != nil }, [0, 3])
        store.relieve(.critical)
        XCTAssertEqual(sheets.indices.filter { store.cachedImage(for: sheets[$0].id) != nil }, [])
        // A tile that comes into view later is read again.
        await store.prepare(sheets[1])
        XCTAssertNotNil(store.cachedImage(for: sheets[1].id))
    }

    func testAWarningAlsoCountsTheBytesOfTheTiles() async throws {
        let sheets = try sheets(4), first = SidebarThumbnailStore()
        await first.prepare(sheets[0])
        let decoded = try XCTUnwrap(first.cachedImage(for: sheets[0].id))
        let store = SidebarThumbnailStore(maxCost: 4 * decoded.bytesPerRow * decoded.height)
        for sheet in sheets { await store.prepare(sheet) }
        XCTAssertEqual(sheets.filter { store.cachedImage(for: $0.id) != nil }.count, 4)
        store.relieve(.warning)
        XCTAssertEqual(sheets.indices.filter { store.cachedImage(for: sheets[$0].id) != nil }, [2, 3])
    }

    func testTheLayoutPreviewsOfTheSpreadsUsedLastStayOnAWarningAndNoneWhenItIsCritical() throws {
        let cache = LayoutPreviewCache(capacity: 4), keys = ["a", "b", "c", "d"]
        for key in keys { cache.storeImages(["layout": try image()], for: key, isOwed: true) }
        XCTAssertNotNil(cache.cached(for: "a"), "used last")
        cache.relieve(.warning)
        XCTAssertEqual(keys.filter { cache.cached(for: $0) != nil }, ["a", "d"])
        XCTAssertEqual(keys.filter(cache.isOwed), ["a", "d"], "what is gone is drawn anew anyway")
        cache.relieve(.critical)
        XCTAssertEqual(keys.filter { cache.cached(for: $0) != nil }, [])
        XCTAssertEqual(keys.filter(cache.isOwed), [])
        cache.storeImages(["layout": try image()], for: "b")
        XCTAssertNotNil(cache.cached(for: "b"))
    }
}

/// The header of the sidebar in a hosting view of its own, and the list below it straight in the sidebar.
@MainActor
final class SidebarStackTests: XCTestCase {
    private func table(in view: NSView) -> NSTableView? { view as? NSTableView ?? view.subviews.lazy.compactMap { self.table(in: $0) }.first }

    private func makeSidebar() throws -> (window: NSWindow, sidebar: ThumbnailSidebar, scroll: NSScrollView) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let sidebar = ThumbnailSidebar(frame: NSRect(x: 0, y: 0, width: 220, height: 600))
        window.contentView = sidebar
        let items = (0..<6).map { SheetItem(url: URL(fileURLWithPath: "/sheet-\($0).png"), placeholderSize: CGSize(width: 1500, height: 1000)) }
        sidebar.header.canRename = true
        sidebar.update(items: items, state: SidebarState(ids: items.indices.map { "spread-\($0)" }, movable: Array(repeating: true, count: 6),
                                                         swappable: Array(repeating: true, count: 6), canUndo: false, canRedo: false), selection: 0)
        sidebar.layoutSubtreeIfNeeded()
        return (window, sidebar, try XCTUnwrap(table(in: sidebar)?.enclosingScrollView))
    }
    /// How much of the sidebar is above the list.
    private func above(_ scroll: NSScrollView, _ sidebar: ThumbnailSidebar) -> CGFloat { sidebar.bounds.maxY - scroll.convert(scroll.bounds, to: sidebar).maxY }
    private func wait(_ what: String, until isSo: () -> Bool) {
        let limit = Date() + 5
        while !isSo(), Date() < limit { RunLoop.main.run(until: Date() + 0.01) }
        XCTAssertTrue(isSo(), what)
    }

    func testNoHostingViewIsAroundTheList() throws {
        let (_, sidebar, scroll) = try makeSidebar()
        var view: NSView? = scroll.superview
        while let one = view, one !== sidebar {
            XCTAssertFalse(String(describing: type(of: one)).contains("Hosting"), "\(type(of: one))")
            view = one.superview
        }
        XCTAssertTrue(view === sidebar)
    }

    func testTheListFillsWhatTheHeaderLeavesAtOnce() throws {
        let (window, sidebar, scroll) = try makeSidebar()
        let header = above(scroll, sidebar)
        XCTAssertGreaterThan(header, 60, "in the first pass")
        XCTAssertEqual(scroll.convert(scroll.bounds, to: sidebar).minY, 0)
        window.setContentSize(NSSize(width: 300, height: 500))
        sidebar.layoutSubtreeIfNeeded()
        XCTAssertEqual(above(scroll, sidebar), header)
        XCTAssertEqual(scroll.bounds.width, 300)
    }

    func testARailIsAllListAndTheHeaderComesBack() throws {
        let (_, sidebar, scroll) = try makeSidebar()
        let header = above(scroll, sidebar)
        sidebar.compact = true
        XCTAssertEqual(above(scroll, sidebar), 0)
        sidebar.compact = false
        XCTAssertEqual(above(scroll, sidebar), header)
    }

    func testTheListMakesRoomForAHeaderThatGrows() throws {
        let (_, sidebar, scroll) = try makeSidebar()
        let header = above(scroll, sidebar)
        sidebar.header.beginRenaming()
        wait("the field for the title is taller than the title") { sidebar.layoutSubtreeIfNeeded(); return above(scroll, sidebar) > header }
        sidebar.header.draft = nil
        wait("and gone again") { sidebar.layoutSubtreeIfNeeded(); return above(scroll, sidebar) == header }
        let wasOpen = sidebar.bookSettings.isOpen
        defer { sidebar.bookSettings.isOpen = wasOpen }
        sidebar.bookSettings.isOpen.toggle()
        wait("the settings") { sidebar.layoutSubtreeIfNeeded(); return above(scroll, sidebar) != header }
    }

    func testTheListSlidesAsTheSettingsUnfoldInAWindowOnShow() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "Reduce Motion is on")
        let (window, sidebar, scroll) = try makeSidebar(), wasOpen = sidebar.bookSettings.isOpen
        defer { sidebar.bookSettings.isOpen = wasOpen; window.close() }
        window.orderBack(nil)
        RunLoop.main.run(until: Date() + 0.1)
        let before = above(scroll, sidebar)
        var seen: Set<CGFloat> = []
        withAnimation(.easeOut(duration: 0.18)) { sidebar.bookSettings.isOpen.toggle() }
        let limit = Date() + 0.6
        while Date() < limit { RunLoop.main.run(until: Date() + 0.01); seen.insert(above(scroll, sidebar)) }
        let after = above(scroll, sidebar)
        XCTAssertNotEqual(after, before)
        XCTAssertTrue(seen.contains { $0 > min(before, after) + 1 && $0 < max(before, after) - 1 }, "on its way: \(seen.sorted())")
        // The window changes its size while the list is on its way.
        withAnimation(.easeOut(duration: 0.18)) { sidebar.bookSettings.isOpen.toggle() }
        RunLoop.main.run(until: Date() + 0.05)
        window.setContentSize(NSSize(width: 260, height: 500))
        RunLoop.main.run(until: Date() + 0.4)
        XCTAssertEqual(above(scroll, sidebar), before)
        XCTAssertEqual(scroll.convert(scroll.bounds, to: sidebar), NSRect(x: 0, y: 0, width: 260, height: 500 - before))
    }
}
