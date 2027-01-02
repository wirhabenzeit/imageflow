#if os(macOS)
import AppKit
import ImageFlowBook
import ImageFlowBookCore
@testable import ImageFlowUI
import SwiftUI
import XCTest

/// The lists of the window beside the system's own, on a book of 300 sheets and 1,500 photos (#817). The system's are prototypes for this comparison and no part of the app. The results and what
/// follows from them are in docs/development/native/list-comparison.md. About a minute, of a release build:
/// `IMAGEFLOW_LIST_MEASURE=1 swift test --package-path mac -c release -Xswiftc -enable-testing --filter ListComparisonTests`.
@MainActor
final class ListComparisonTests: XCTestCase {
    private static let sheets = 300, photos = 1_500
    private var folder: URL!

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IMAGEFLOW_LIST_MEASURE"] == "1", "IMAGEFLOW_LIST_MEASURE=1 measures")
        NSApplication.shared.setActivationPolicy(.prohibited)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("list-comparison-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { if let folder { try FileManager.default.removeItem(at: folder) } }

    // MARK: The prototypes

    @Observable final class Rows {
        struct Row: Identifiable { let id: String, item: SheetItem, pages: String }
        var rows: [Row] = []
        var selection: Set<String> = []
        var target: String?
        var moves = 0
    }
    /// What the system offers for the sidebar: its own selection, drag and lazy rows.
    private struct NativeSheets: View {
        @Bindable var model: Rows
        var body: some View {
            ScrollViewReader { reader in
                List(selection: $model.selection) {
                    ForEach(model.rows) { row in
                        VStack(spacing: 5) {
                            SheetPicture(item: row.item, isFolded: true).aspectRatio(row.item.aspectRatio, contentMode: .fit)
                            HStack(spacing: 5) { Text(row.pages).fontWeight(.medium).monospacedDigit(); Text("Two photos").foregroundStyle(.secondary); Spacer(minLength: 0) }.font(.subheadline).lineLimit(1)
                        }
                        .accessibilityElement(children: .ignore).accessibilityLabel(row.pages)
                    }
                    .onMove { model.rows.move(fromOffsets: $0, toOffset: $1); model.moves += 1 }
                }
                .onChange(of: model.target) { if let target = model.target { reader.scrollTo(target) } }
            }
        }
    }
    /// And for the strip, with the headings of the days pinned.
    private struct NativeStrip: View {
        let groups: [(title: String, photos: [(id: String, model: AssetPhotoTileModel, width: CGFloat)])]
        var body: some View {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6, pinnedViews: .sectionHeaders) {
                    ForEach(groups, id: \.title) { group in
                        Section { ForEach(group.photos, id: \.id) { AssetPhotoTile(model: $0.model).frame(width: $0.width, height: 110) } } header: { Text(group.title).font(.caption).frame(maxHeight: .infinity, alignment: .top) }
                    }
                }
            }
        }
    }

    // MARK: What is measured

    private struct Times {
        var all: [Double] = []
        func at(_ part: Double) -> Double { let sorted = all.sorted(); return sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(part * Double(sorted.count)))] }
        var text: String { String(format: "median %.2f ms, 95%% %.2f ms, most %.2f ms, %d of %d over 8.3 ms", at(0.5), at(0.95), all.max() ?? 0, all.count { $0 > 8.3 }, all.count) }
    }
    private func report(_ list: String, _ what: String, _ value: String) { print("MEASURE \(list) | \(what) | \(value)") }
    /// What the main thread does until a change is on the screen.
    private func time(_ window: NSWindow, _ change: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        change()
        RunLoop.main.run(mode: .default, before: Date())
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }
    private func settle(_ seconds: Double = 0.3) { RunLoop.main.run(until: Date() + seconds) }
    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private func scroller(_ window: NSWindow) throws -> NSScrollView { try XCTUnwrap(window.contentView.flatMap { views($0).lazy.compactMap { $0 as? NSScrollView }.first }) }
    private func footprint() -> Double {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Double(info.phys_footprint) / 1_048_576
    }

    private func show(_ list: String, _ size: CGSize, _ view: some View) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // On the screen, and not to be seen by whoever works at the Mac.
        (window.alphaValue, window.ignoresMouseEvents) = (0.001, true)
        window.orderBack(nil)
        let time = time(window) { window.contentView = NSHostingView(rootView: view) }
        report(list, "first shown", String(format: "%.0f ms", time))
        settle()
        return window
    }
    /// Through the whole list in steps of a fast flick.
    private func scrollThrough(_ list: String, _ window: NSWindow, _ pass: String, horizontally: Bool = false) throws {
        let scroll = try scroller(window), before = scroll.documentView?.frame.size ?? .zero
        var times = Times(), at: CGFloat = 0
        func end() -> CGFloat { let all = scroll.documentView?.frame.size ?? .zero; return horizontally ? all.width - scroll.contentSize.width : all.height - scroll.contentSize.height }
        while at < end() {
            at = min(at + 120, max(0, end()))
            let to = NSPoint(x: horizontally ? at : 0, y: horizontally ? 0 : at)
            times.all.append(time(window) { scroll.contentView.scroll(to: to); scroll.reflectScrolledClipView(scroll.contentView) })
        }
        let after = scroll.documentView?.frame.size ?? .zero
        report(list, "scrolled, " + pass, times.text)
        report(list, "length, " + pass, String(format: "%.0f points before, %.0f after", horizontally ? before.width : before.height, horizontally ? after.width : after.height))
    }
    private func elements(_ list: String, _ window: NSWindow) {
        NSApp.perform(Selector(("accessibilitySetValue:forAttribute:")), with: NSNumber(value: true), with: "AXEnhancedUserInterface")
        settle()
        var roles: [String: Int] = [:]
        // The rows of a table are of a class that knows only the names of old.
        func get(_ element: NSObject, _ key: String, _ old: String) -> Any? {
            let ask = Selector(("accessibilityAttributeValue:"))
            return element.responds(to: Selector(key)) ? element.value(forKey: key) : element.responds(to: ask) ? element.perform(ask, with: old)?.takeUnretainedValue() : nil
        }
        func look(_ parent: NSObject) {
            for child in get(parent, "accessibilityChildren", "AXChildren") as? [NSObject] ?? [] {
                roles[get(child, "accessibilityRole", "AXRole") as? String ?? "", default: 0] += 1
                look(child)
            }
        }
        if let content = window.contentView { look(content) }
        report(list, "accessibility elements", roles.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", "))
        NSApp.perform(Selector(("accessibilitySetValue:forAttribute:")), with: NSNumber(value: false), with: "AXEnhancedUserInterface")
    }

    private func items() throws -> [SheetItem] {
        try (0..<Self.sheets).map { index in
            // Spreads, and now and then a sheet that is taller than wide.
            let size = index % 10 == 9 ? CGSize(width: 400, height: 560) : CGSize(width: 840, height: 560), file = folder.appendingPathComponent("\(index).jpg")
            let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            for band in 0..<24 {
                context.setFillColor(CGColor(red: CGFloat((index * 37 + band * 11) % 255) / 255, green: CGFloat((index * 91 + band * 7) % 255) / 255, blue: CGFloat(band) / 24, alpha: 1))
                context.fill(CGRect(x: CGFloat(band) * size.width / 24, y: 0, width: size.width / 24, height: size.height))
            }
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
            try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.8])).write(to: file)
            return SheetItem(url: file)
        }
    }

    func testTheSidebar() throws {
        let size = CGSize(width: 220, height: 800), all = SheetList.Actions(add: true, duplicate: true, delete: true, up: true, down: true, start: true, end: true)
        for isNative in [false, true] {
            let name = isNative ? "List(selection:)" : "SheetListView", items = try items(), ids = items.indices.map { "s\($0)" }, before = footprint()
            var select: (Int) -> Void, reorder: () -> Void, renew: () -> Void, reveal: (Int) -> Void, inSight = { 0..<0 }
            let window: NSWindow
            if isNative {
                let model = Rows()
                model.rows = zip(ids, items).enumerated().map { .init(id: $1.0, item: $1.1, pages: "\($0 * 2)–\($0 * 2 + 1)") }
                window = show(name, size, NativeSheets(model: model))
                select = { model.selection = [ids[$0]] }
                reorder = { model.rows.move(fromOffsets: [10], toOffset: 20) }
                renew = { model.rows[2] = .init(id: ids[2], item: SheetItem(url: items[7].url), pages: "4–5") }
                reveal = { model.target = ids[$0] }
            } else {
                let workspace = BookWorkspace(), sidebar = SidebarModel(workspace: workspace), list = sidebar.list
                sidebar.onSelect = { workspace.request($0) }
                sidebar.groupActions = { _ in all }
                func update(_ order: [Int], _ pictures: [SheetItem]) {
                    let state = SheetList(rows: order.map { .init(id: ExactString(ids[$0]), pages: "\($0 * 2)–\($0 * 2 + 1)", name: "Two photos", isMovable: true, canSwapPages: true, actions: all) })
                    workspace.show(ShownSheets(number: 0, revision: BookRevision(id: ""), state: state, info: BookInfo(title: "", hasCover: false), pages: PageSteps(halves: []), split: []))
                    sidebar.update(items: order.map { pictures[$0] }, state: state)
                }
                var order = Array(items.indices), pictures = items
                workspace.request(ids[0])
                update(order, pictures)
                window = show(name, size, SheetListView(model: list).coordinateSpace(.named(SidebarView.space)))
                select = { list.click($0) }
                reorder = { order.move(fromOffsets: [10], toOffset: 20); update(order, pictures) }
                renew = { pictures[2] = SheetItem(url: items[7].url); update(order, pictures) }
                reveal = { list.click($0); list.reveal($0) }
                inSight = { list.layout.rows(from: list.offset, to: list.offset + list.viewport.height) }
            }
            defer { window.close() }
            report(name, "views", "\(views(window.contentView!).count)")
            report(name, "a sheet is selected", Times(all: (0..<40).map { index in time(window) { select(index % 4) } }).text)
            report(name, "another picture", String(format: "%.2f ms", time(window, renew)))
            report(name, "a sheet is moved", String(format: "%.2f ms", time(window, reorder)))
            settle(0.6)
            report(name, "to sheet 200", String(format: "%.2f ms", time(window) { reveal(200) }))
            settle(0.6)
            let scroll = try scroller(window), share = scroll.contentView.bounds.midY / max(1, scroll.documentView?.frame.height ?? 1)
            let table = scroll.documentView as? NSTableView, rows = table.map { $0.rows(in: $0.visibleRect) }.map { $0.lowerBound..<$0.upperBound } ?? inSight()
            report(name, "then in sight", String(format: "rows \(rows), at %.1f%% of its length", share * 100))
            scroll.contentView.scroll(to: .zero)
            settle(0.6)
            try scrollThrough(name, window, "first time")
            scroll.contentView.scroll(to: .zero)
            settle(0.6)
            try scrollThrough(name, window, "again")
            report(name, "memory", String(format: "%.0f MB more", footprint() - before))
            elements(name, window)
        }
    }

    func testTheStrip() throws {
        let size = CGSize(width: 1_100, height: 150)
        func photo(_ index: Int) -> AssetItem {
            AssetItem(.photo(.init(aspectRatio: [1.5, 0.667, 1.333][index % 3], captured: String(format: "2025-%02d-%02dT10:%02d:00", index / 40 / 28 + 1, index / 40 % 28 + 1, index % 40))), source: "p\(index)", name: "DSC_\(index)", fileName: "DSC_\(index).jpg", provider: .package)
        }
        let photos = (0..<Self.photos).map(photo)
        for isNative in [false, true] {
            let name = isNative ? "LazyHStack" : "AssetTilesView", before = footprint(), window: NSWindow
            if isNative {
                let models = photos.map { photo in let model = AssetPhotoTileModel(); model.show(photo, isSelected: false, detail: AssetTileDetail()); return (photo.id.id, model, 110 * (photo.photo?.aspectRatio ?? 1.5)) }
                window = show(name, size, NativeStrip(groups: stride(from: 0, to: models.count, by: 40).map { ("Day \($0 / 40)", models[$0 ..< min($0 + 40, models.count)].map { (id: $0.0, model: $0.1, width: $0.2) }) }))
            } else {
                let list = AssetStripModel(), tiles = AssetTilesModel(list)
                list.onChange = { [weak tiles] change, _ in tiles?.changed(change) }
                tiles.resize(to: size)
                list.apply(AssetState(photos: photos, texts: []))
                list.updateView { $0.grouping = .day }
                window = show(name, size, AssetTilesView(model: tiles))
            }
            defer { window.close() }
            report(name, "views", "\(views(window.contentView!).count)")
            try scrollThrough(name, window, "first time", horizontally: true)
            try scroller(window).contentView.scroll(to: .zero)
            settle(0.6)
            try scrollThrough(name, window, "again", horizontally: true)
            report(name, "memory", String(format: "%.0f MB more", footprint() - before))
            elements(name, window)
        }
    }
}
#endif
