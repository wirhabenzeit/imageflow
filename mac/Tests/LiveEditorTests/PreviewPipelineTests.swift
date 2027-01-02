import CoreGraphics
import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowLiveEditor
import ImageFlowOpenBook
import ImageFlowUI
import XCTest

/// When the previews of a window are drawn and which of them are shown, without a window, a browser or a screen. What a page draws is told by its width, as no image is decoded.
@MainActor
final class PreviewPipelineTests: XCTestCase {
    private var directory: URL!
    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-pipeline-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try FileManager.default.removeItem(at: directory) }

    func testTheSelectedSheetIsDrawnFirstAndThenThoseInView() async {
        let window = Window(["a", "b", "c", "d"], in: directory)
        window.workspace.request("c")
        window.visible = [0, 2]
        window.begin("r1")
        await waitUntil("all are drawn") { window.pipeline.previewTask == nil && window.sheets.count == 4 }
        XCTAssertEqual(window.drawn.first, "c")
        XCTAssertEqual(window.drawn.dropFirst().first, "a")
        XCTAssertEqual(Set(window.drawn), ["a", "b", "c", "d"])
        XCTAssertEqual(window.shown, [1, 1, 1, 1])
        XCTAssertEqual(window.workspace.dirtyIDs, [])
        XCTAssertEqual(window.open, 0, "every page is closed")
        XCTAssertEqual(window.problems, [])
    }

    /// The page of the first pass answers although it was cancelled, as one in a browser may: with the book as it was.
    func testADrawingOfAnOlderBookIsNotShown() async {
        let window = Window(["a", "b"], in: directory)
        window.holds = true
        window.begin("r1")
        await waitUntil("the first pass draws") { window.held.count == 1 }
        window.begin("r2")
        XCTAssertEqual(window.held.count, 1, "one pass at a time")
        window.holds = false
        window.release()
        await waitUntil("the second has drawn all") { window.pipeline.previewTask == nil && window.sheets.count == 2 }
        XCTAssertEqual(window.shown, [2, 2])
        XCTAssertEqual(window.put.filter { $0 == 1 }, [], "Nothing of the older book was shown")
        XCTAssertEqual(window.open, 0)
    }

    func testAnEditDrawsTheSheetsItIsAboutAlone() async {
        let window = Window(["a", "b", "c"], in: directory)
        window.begin("r1")
        await waitUntil("all are drawn") { window.pipeline.previewTask == nil && window.sheets.count == 3 }
        window.drawn = []
        window.pipeline.bookChanged(4, ["b"])
        XCTAssertTrue(window.pipeline.hasChangesToDraw)
        XCTAssertEqual(window.pipeline.bookDrawn(4, redraw: []), ["b"])
        XCTAssertFalse(window.pipeline.hasChangesToDraw)
        window.has("r2")
        window.pipeline.drawOutdated()
        await waitUntil("it is drawn") { window.pipeline.previewTask == nil }
        XCTAssertEqual(window.drawn, ["b"])
        XCTAssertEqual(window.shown, [1, 2, 1])
    }

    /// The sheet leaves the editor while a page draws it: its picture is the newer one, whichever is done last.
    func testACaptureOfTheLiveSheetIsNotReplacedByADrawingFromBefore() async throws {
        let window = Window(["a", "b"], in: directory)
        window.begin("r1")
        await waitUntil("all are drawn") { window.pipeline.previewTask == nil && window.sheets.count == 2 }
        window.workspace.markDirty(["b"])
        window.has("r2")
        window.holds = true
        window.pipeline.drawOutdated()
        await waitUntil("a page draws it") { window.held.count == 1 }
        // What the page has of it is of before the last edit, which the editor has.
        window.has("r3")
        try await window.pipeline.install(Window.preview(77), places: nil, of: "b")
        XCTAssertEqual(window.shown, [1, 77])
        XCTAssertFalse(window.workspace.isDirty(at: 1))
        window.holds = false
        window.release()
        await waitUntil("the pass ends") { window.pipeline.previewTask == nil }
        XCTAssertEqual(window.shown, [1, 77])
    }

    /// Two captures of one sheet: the one that was asked for last counts, as where the user comes back to the sheet and leaves it again.
    func testTheLaterCaptureCounts() async throws {
        let window = Window(["a"], in: directory)
        window.begin("r1")
        await waitUntil("it is drawn") { window.pipeline.previewTask == nil && window.sheets.count == 1 }
        window.holdsPreparing = true
        let pipeline = window.pipeline!
        let first = Task { try await pipeline.install(Window.preview(50), places: nil, of: "a") }
        await waitUntil("the first is about to be shown") { window.preparing.count == 1 }
        window.holdsPreparing = false
        try await pipeline.install(Window.preview(60), places: nil, of: "a")
        window.preparing.removeFirst().resume()
        try await first.value
        XCTAssertEqual(window.shown, [60])
        XCTAssertFalse(window.put.contains(50))
    }

    func testAPictureOfASheetThatIsGoneIsNobodys() async throws {
        let window = Window(["a", "b"], in: directory)
        window.begin("r1")
        await waitUntil("all are drawn") { window.pipeline.previewTask == nil && window.sheets.count == 2 }
        window.workspace.show(sheetIDs: ["a"])
        window.sheets.removeLast()
        try await window.pipeline.install(Window.preview(77), places: nil, of: "b")
        XCTAssertEqual(window.shown, [1])
    }

    func testNothingIsDrawnWhileASheetOpens() async {
        let window = Window(["a", "b", "c"], in: directory)
        window.isBusy = true
        window.begin("r1")
        await waitUntil("the first is shown") { window.sheets.count == 3 }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(window.drawn, ["a"])
        window.isBusy = false
        window.pipeline.windowChanged()
        await waitUntil("the others are drawn") { window.pipeline.previewTask == nil }
        XCTAssertEqual(window.shown, [1, 1, 1])
    }

    /// The window goes while pages draw, and while one waits for its turn.
    func testTheEndOfTheWindowEndsThePassAndClosesItsPages() async {
        let window = Window(["a", "b", "c"], in: directory)
        window.begin("r1")
        await waitUntil("the first is shown") { window.sheets.count == 3 }
        window.isBusy = true
        window.isClosing = true
        window.pipeline.end()
        await waitUntil("the pass ends") { window.pipeline.previewTask == nil }
        XCTAssertEqual(window.open, 0)
        XCTAssertEqual(window.problems, [], "the end is no failure")
        window.pipeline.drawOutdated()
        XCTAssertNil(window.pipeline.previewTask)
    }

    func testASheetThatCannotBeDrawnHoldsUpNoOther() async {
        let window = Window(["a", "b", "c"], in: directory)
        window.fails = ["b"]
        window.begin("r1")
        await waitUntil("the pass ends") { window.pipeline.previewTask == nil && window.sheets.count == 3 }
        XCTAssertEqual(window.shown, [1, nil, 1])
        window.fails = []
        window.pipeline.drawOutdated()
        await waitUntil("it is tried again") { window.pipeline.previewTask == nil }
        XCTAssertEqual(window.shown, [1, 1, 1])
    }
}

/// The canvas, the editor and the pages of a window that is not there. A preview is as many pixels wide as the number of its book.
@MainActor
private final class Window: PreviewCanvas, LiveSheet {
    let workspace = BookWorkspace()
    private(set) var pipeline: PreviewPipeline!
    private var revision = ""

    init(_ ids: [String], in directory: URL) {
        workspace.show(sheetIDs: ids)
        workspace.request(ids.first)
        pipeline = PreviewPipeline(canvas: self, workspace: workspace, directory: directory, cache: PreviewCache(directory.appendingPathComponent("cache", isDirectory: true), engine: "test"), book: { _ in nil }, makeRenderer: { [unowned self] in Page(self) })
        pipeline.editor = self
    }
    /// The window has this drawing of the book.
    func has(_ revision: String) {
        workspace.show(previews: Dictionary(uniqueKeysWithValues: workspace.sheetIDs.map { ($0, "imageflow://book/render/\(revision)?view=sheet&spread=\($0)") }), of: revision)
    }
    func begin(_ revision: String) {
        has(revision)
        pipeline.beginPreviewPass(workspace.previewURLs, first: workspace.requestedIndex ?? 0)
    }
    static func preview(_ width: Int) -> SheetPreview {
        func bytes(_ number: Int) -> [UInt8] { [0, 0, UInt8(number >> 8), UInt8(number & 255)] }
        return SheetPreview(png: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + bytes(13) + [0x49, 0x48, 0x44, 0x52] + bytes(width) + bytes(10)), pictures: .drawn)
    }

    // MARK: The canvas

    var sheets: [SheetItem] = []
    /// What is shown of each; nil for a placeholder.
    var shown: [Int?] { sheets.map { $0.isReadable ? Int($0.pixelSize.width) : nil } }
    private(set) var put: [Int] = [], problems: [String] = []
    var visible: Set<Int> = []
    var holdsPreparing = false, preparing: [CheckedContinuation<Void, Never>] = []
    var sheetFrames: [CGRect] { sheets.indices.map { CGRect(x: visible.contains($0) ? 0 : 1000, y: 100 * CGFloat($0), width: 90, height: 90) } }
    var visibleRect: CGRect { CGRect(x: 0, y: 0, width: 500, height: 10_000) }
    func show(_ items: [SheetItem]) { sheets = items }
    func prepare(_ item: SheetItem, at index: Int) async { if holdsPreparing { await withCheckedContinuation { preparing.append($0) } } }
    func put(_ item: SheetItem, at index: Int) {
        sheets[index] = item
        put.append(Int(item.pixelSize.width))
    }
    func drawNow() {}
    func previewsChanged() {}
    func previewShown() {}
    func show(tiles: [String: CGImage], for key: String) {}
    func report(problem: String) { problems.append(problem) }

    // MARK: The editor

    var isClosing = false, isBusy = false
    var active: String? { nil }
    var holdsRequestedSheet: Bool { true }
    var hasEditBar: Bool { false }
    func selectAgain() {}
    func placeLiveSheet() {}

    // MARK: The pages

    /// The sheets in the order in which a page began with them.
    var drawn: [String] = [], fails: Set<String> = []
    /// The pages wait, whether or not they are cancelled.
    var holds = false, held: [CheckedContinuation<Void, Never>] = []
    /// How many pages are open.
    fileprivate(set) var open = 0
    func release() {
        let waiting = held
        held = []
        for one in waiting { one.resume() }
    }

    private final class Page: PreviewRenderer {
        private let window: Window
        private var isOpen = true
        var beforePictured: (@MainActor () async -> Void)?
        init(_ window: Window) {
            self.window = window
            window.open += 1
        }
        func sheet(url: String, pixelWidth: Int, waitForPictures: Bool) async throws -> SheetPreview {
            let spread = RenderURL.spread(url)!, number = Int(RenderURL.revision(url)!.dropFirst())!
            window.drawn.append(spread)
            if window.holds { await withCheckedContinuation { window.held.append($0) } } else { await Task.yield() }
            if window.fails.contains(spread) { throw CocoaError(.fileReadUnknown) }
            return Window.preview(number)
        }
        func detail(url: String, part: CGRect, pixelWidth: CGFloat) async throws -> (image: CGImage, part: CGRect)? { nil }
        func prepareDetail(url: String, width: CGFloat) async throws {}
        func pngBatch(url: String, tilePixelWidth: Int, waitForPictures: Bool) async throws -> PreviewBatchResult { throw CancellationError() }
        func close() async {
            if isOpen { window.open -= 1 }
            isOpen = false
        }
    }
}

private extension BookWorkspace {
    func show(sheetIDs: [String]) {
        let list = SheetList(rows: sheetIDs.map { .init(id: ExactString($0), pages: "", name: "", isMovable: true, canSwapPages: false) })
        show(ShownSheets(number: 0, revision: BookRevision(id: ""), state: list, info: BookInfo(title: "", hasCover: false), pages: PageSteps(halves: sheetIDs.map { _ in [.left, .right] }), split: []))
    }
}
