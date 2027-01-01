#if os(macOS)
import AppKit
import ImageFlowBookCore
import SwiftUI
import XCTest
@testable import ImageFlowUI

@MainActor @Observable
private final class Shown {
    var path: String?
    var version = 0
}
private struct Probe: View {
    let shown: Shown
    var body: some View { FileThumbnail(path: shown.path, symbol: "photo", size: CGSize(width: 100, height: 100), version: shown.version) }
}

/// The views of the Inspector and of the asset panel's bar in a window: what they read of the disk, what they measure, and what stays as they change.
@MainActor
final class InspectorViewsTests: XCTestCase {
    private var window: NSWindow!
    private var folder: URL!

    override func setUp() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("inspector-views-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        ThumbnailLoader.clearCache()
    }
    override func tearDown() async throws {
        window?.close()
        window = nil
        ThumbnailLoader.clearCache()
        try FileManager.default.removeItem(at: folder)
    }

    private func show(_ view: some View, width: CGFloat = 260, height: CGFloat = 400) -> NSView {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        // Behind the windows of whoever works at the Mac.
        window.level = NSWindow.Level(NSWindow.Level.normal.rawValue - 1)
        window.orderBack(nil)
        settle()
        return host
    }
    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        window.contentView?.layoutSubtreeIfNeeded()
    }
    private func eventually(_ what: String, _ isSo: () -> Bool) {
        let end = Date().addingTimeInterval(5)
        while !isSo(), Date() < end { settle() }
        XCTAssertTrue(isSo(), what)
    }
    private func views<V: NSView>(_ type: V.Type, in view: NSView) -> [V] { view.subviews.flatMap { sub in ((sub as? V).map { [$0] } ?? []) + views(type, in: sub) } }

    /// A picture of one colour.
    @discardableResult
    private func picture(_ name: String, _ width: Int, _ height: Int, _ color: NSColor = .red) throws -> String {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let file = folder.appendingPathComponent(name)
        try XCTUnwrap(NSBitmapImageRep(cgImage: XCTUnwrap(context.makeImage())).representation(using: .png, properties: [:])).write(to: file)
        return file.path
    }
    /// How many points of the view are clearly red, and how many blue.
    private func colors(_ view: NSView) throws -> (red: Int, blue: Int) {
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        var red = 0, blue = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.9 else { continue }
                if color.redComponent > 0.8, color.greenComponent < 0.3, color.blueComponent < 0.3 { red += 1 }
                if color.blueComponent > 0.8, color.greenComponent < 0.3, color.redComponent < 0.3 { blue += 1 }
            }
        }
        return (red, blue)
    }

    // MARK: Thumbnails

    func testAPictureIsReadNoLargerThanAskedAndAgainWhenItsFileChanges() async throws {
        let path = try picture("a.png", 1600, 800)
        XCTAssertNil(ThumbnailLoader.cached(contentsOfFile: path, maxPixelSize: 240))
        let small = await ThumbnailLoader.loadAsync(contentsOfFile: path, maxPixelSize: 240)
        XCTAssertEqual([small?.width, small?.height], [240, 120])
        XCTAssertTrue(ThumbnailLoader.cached(contentsOfFile: path, maxPixelSize: 240) === small)
        let again = await ThumbnailLoader.loadAsync(contentsOfFile: path, maxPixelSize: 240)
        XCTAssertTrue(again === small, "from memory")
        XCTAssertEqual(ThumbnailLoader.load(contentsOfFile: path)?.width, 720, "never the whole picture")

        try picture("a.png", 100, 50)
        let other = await ThumbnailLoader.loadAsync(contentsOfFile: path, maxPixelSize: 240)
        XCTAssertEqual(other?.width, 100, "a small one is not enlarged")
        ThumbnailLoader.clearCache()
        XCTAssertNil(ThumbnailLoader.cached(contentsOfFile: path, maxPixelSize: 240))
        let missing = await ThumbnailLoader.loadAsync(contentsOfFile: path + ".none", maxPixelSize: 240)
        XCTAssertNil(missing)
    }

    func testAThumbnailComesOnceItsFileIsThereAndIsNeverThatOfAnotherFile() throws {
        let shown = Shown()
        shown.path = folder.appendingPathComponent("late.png").path
        let view = show(Probe(shown: shown), width: 100, height: 100)
        XCTAssertEqual(try colors(view).red, 0)
        try picture("late.png", 300, 300)
        shown.version += 1
        eventually("the picture that is there now") { (try? colors(view).red) ?? 0 > 100 }

        shown.path = try picture("blue.png", 300, 300, .blue)
        eventually("the other picture") { (try? colors(view).blue) ?? 0 > 100 }
        shown.path = folder.appendingPathComponent("none.png").path
        settle()
        let left = try colors(view)
        XCTAssertEqual([left.red, left.blue], [0, 0])
    }

    func testKeptContentGetsAThumbnailThatIsMadeLater() {
        let kept = KeptContents("test.kept"), rows = [KeptContentRow(name: "a", place: "", photo: "a", targets: [], noTarget: ""), .init(name: "t", place: "", photo: nil, targets: [], noTarget: "")]
        var paths: [String: String] = [:]
        kept.thumbnailPath = { paths[$0] }
        kept.apply(title: "Set aside", rows: rows)
        XCTAssertEqual(kept.thumbnailPaths, [nil, nil])
        paths["a"] = "/t/a.jpg"
        kept.apply(title: "Set aside", rows: rows)
        XCTAssertEqual(kept.thumbnailPaths, ["/t/a.jpg", nil])
    }

    func testTheContentsOfASheetShowTheirPhotos() throws {
        let contents = SpreadContents(), path = try picture("a.png", 480, 320)
        contents.fold.isOpen = true
        var paths: [String: String] = [:]
        contents.thumbnailPath = { paths[$0] }
        var form = InspectorForm.empty
        form.contents = [InspectorContentItem(id: "main", kind: .content(.photo), label: "Main", value: "a", source: "a")]
        contents.apply(form)
        let view = show(SpreadContentsView(model: contents, isCompact: true), width: 88, height: 60)
        XCTAssertEqual(try colors(view).red, 0)
        paths["a"] = path
        contents.reloadPhotos()
        eventually("the photo") { (try? colors(view).red) ?? 0 > 10 }
    }

    func testTheInspectorOfAnAssetShowsItsPhoto() throws {
        let model = AssetInspectorModel()
        var item = AssetItem(.photo(.init()), source: "a", name: "a", fileName: "a.png", provider: .package)
        item.thumbnailPath = try picture("a.png", 480, 320)
        model.show(item, .photo(.init()))
        let view = show(AssetInspectorView(model: model), height: 800)
        eventually("the photo") { (try? colors(view).red) ?? 0 > 1000 }
    }

    // MARK: What only the checks measure

    /// The header gives up one thing after another, and none while there is room for it. Nothing is cut, and the search field is the same one all the while.
    func testTheHeaderShowsTheFirstStepThatFits() {
        let list = AssetStripModel(), state = AssetHeaderState(list)
        list.apply(AssetState(photos: (0..<9).map { AssetItem(.photo(.init()), source: "p\($0)", name: "p\($0)", fileName: "p\($0).jpg", provider: .package, isUnused: $0 < 2) }, texts: []))
        list.setFilter(.unused)
        let view = show(AssetHeaderContentView(state: state), width: 900, height: AssetHeaderState.barHeight)
        func field() -> NSTextField? { views(NSTextField.self, in: view).first { $0.isEditable } }
        let search = field()
        XCTAssertNotNil(search)
        var steps: [AssetHeaderState.BarFit] = []
        for width in stride(from: 900.0, through: 300, by: -20) {
            window.setContentSize(NSSize(width: width, height: AssetHeaderState.barHeight))
            view.layoutSubtreeIfNeeded()
            if steps.last != state.shown.fit { steps.append(state.shown.fit) }
            let controls = state.controls(in: width)
            XCTAssertEqual(controls.map(\.name), ["Tabs", "Search", "Filter", "View", "Import"] + (state.shown.fit.showsChips ? ["Chip"] : []))
            for control in controls { XCTAssertTrue(control.frame.width > 0 && !control.isCut, "\(control.name) in \(width): \(control.frame)") }
            XCTAssertTrue(field() === search)
        }
        XCTAssertEqual(steps, AssetHeaderState.BarFit.allCases)
        window.setContentSize(NSSize(width: 900, height: AssetHeaderState.barHeight))
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(state.shown.fit, .full)
    }

    func testLabelsAreMeasuredForTheChecksAlone() {
        let before = PanelLabel.heights
        defer { PanelLabel.heights = before }
        PanelLabel.heights = nil
        _ = show(PanelLabel("Unmeasured"))
        XCTAssertNil(PanelLabel.heights)
        window.close()
        PanelLabel.heights = [:]
        _ = show(PanelLabel("Measured"))
        XCTAssertGreaterThan(PanelLabel.heights?["Measured"] ?? 0, 5)
    }

    // MARK: The bar's menu for files

    func testTheMenuForFilesComesWithItsAction() {
        let list = AssetStripModel(), state = AssetHeaderState(list)
        list.apply(AssetState(photos: [], texts: [], files: [AssetItem(.file, source: "f", name: "track.gpx", fileName: "track.gpx", provider: .package)]))
        list.setTab(.file)
        XCTAssertFalse(state.showsFilesMenu)
        func changes(_ change: () -> Void) -> Bool {
            let told = expectation(description: "told")
            withObservationTracking { _ = state.showsFilesMenu } onChange: { told.fulfill() }
            change()
            return XCTWaiter().wait(for: [told], timeout: 0) == .completed
        }
        XCTAssertTrue(changes { state.onCommand = { _, _ in } }, "the view is told")
        XCTAssertTrue(state.showsFilesMenu)
        XCTAssertFalse(changes { state.onCommand = { _, _ in } }, "another action changes nothing on show")
        XCTAssertTrue(changes { state.onCommand = nil })
        XCTAssertFalse(state.showsFilesMenu)
    }

    // MARK: Lists

    private func item(_ id: String?, _ name: String) -> Value {
        var record = Record()
        if let id { record.set("id", .text(ExactString(id))) }
        record.set("name", .text(ExactString(name)))
        return .record(record)
    }
    private func settings(_ items: [Value]) -> SettingsModel {
        var fields = OrderedMap<Parameter>()
        fields["name"] = Parameter(.string(maxLength: nil, isMarkdown: false), label: "Name", defaultValue: .text(""))
        let stops = Parameter(.list(item: fields, min: 0, max: 9), label: "Stops")
        let shown = InspectorForm.Settings(items: [.field(.init(target: ParameterAddress(sheet: "s", key: "stops"), parameter: stops, label: "Stops", value: .list(items)))], values: Record())
        let model = SettingsModel(shown.items)
        model.show(shown, files: [], enabled: true, basis: nil)
        return model
    }

    func testTheRowOfAnItemGoesWithIt() throws {
        let model = settings([item("a", "A"), item("b", "B"), item("c", "C")]), list = try XCTUnwrap(model.states[0].list)
        XCTAssertEqual(list.rows.map(\.id), [.item("a"), .item("b"), .item("c")])
        list.toggle(1)
        list.move(1, by: 1)
        XCTAssertEqual(list.rows, [.init(id: .item("a"), index: 0, isOpen: false), .init(id: .item("c"), index: 1, isOpen: false), .init(id: .item("b"), index: 2, isOpen: true)])
        list.remove(0)
        XCTAssertEqual(list.rows.map(\.id), [.item("c"), .item("b")])
    }
    func testEveryRowHasAnIDOfItsOwn() throws {
        let model = settings([item("a", "A"), item("a", "Again"), item(nil, "None")]), list = try XCTUnwrap(model.states[0].list)
        XCTAssertEqual(list.rows.map(\.id), [.item("a"), .place(1), .place(2)])
        XCTAssertEqual(list.rows.map(\.isOpen), [false, false, false])
    }
    func testTheFocusStaysInAnItemThatMoves() throws {
        let model = settings([item("a", "Aare"), item("b", "Bern")]), list = try XCTUnwrap(model.states[0].list)
        list.toggle(0)
        let view = show(SettingsView(settings: model))
        let field = try XCTUnwrap(views(NSTextField.self, in: view).first { $0.isEditable && $0.stringValue == "Aare" })
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor())
        list.move(0, by: 1)
        settle()
        XCTAssertEqual(list.rows.map(\.isOpen), [false, true])
        XCTAssertTrue(field.window === window, "the same field")
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.string, "Aare")
    }

    // MARK: Scrolling

    func testTheInspectorScrollsAndBackToItsTop() throws {
        let sections = InspectorSections()
        sections.followsScroll = true
        sections.aside.fold.isOpen = true
        sections.aside.apply(title: "Set aside", rows: (0 ..< 30).map { .init(name: "\($0)", place: "", photo: nil, targets: [], noTarget: "None") })
        let view = show(InspectorView(sections: sections), height: 300)
        func offset() -> CGFloat? { sections.scrolled.map { $0.contentOffset.y + $0.contentInsets.top } }
        XCTAssertEqual(offset(), 0)
        XCTAssertGreaterThan(sections.scrolled?.contentSize.height ?? 0, 600)
        sections.scroll(to: 120)
        eventually("there") { offset() == 120 }
        sections.scroll(to: 0)
        eventually("back") { offset() == 0 }
        // The user scrolls, after which the same request counts again.
        let scroller = try XCTUnwrap(views(NSScrollView.self, in: view).first)
        scroller.contentView.scroll(to: NSPoint(x: 0, y: 200))
        eventually("where the user went") { offset() == 200 }
        sections.scroll(to: 0)
        eventually("back again") { offset() == 0 }
    }
}
#endif
