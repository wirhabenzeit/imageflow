import AppKit
import ImageFlowUI
import XCTest
@testable import ImageFlowCanvas

/// What a drag over the canvas is about, and where on a sheet it lands.
@MainActor
final class DropTests: XCTestCase {
    private var pasteboard: NSPasteboard!
    private var folder: URL!
    override func setUp() async throws {
        pasteboard = NSPasteboard(name: .init("imageflow-test-" + UUID().uuidString))
        pasteboard.clearContents()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-drops-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws {
        pasteboard.releaseGlobally()
        try FileManager.default.removeItem(at: folder)
    }

    private func file(_ name: String) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try Data("x".utf8).write(to: file)
        return file
    }

    func testFilesAreTakenByTheirTypes() throws {
        let photo = try file("a.JPG"), text = try file("b.md"), track = try file("c.gpx"), other = try file("d.zip")
        func read(_ files: [URL], _ accept: [String] = []) -> DroppedFiles? {
            pasteboard.clearContents()
            pasteboard.writeObjects(files.map { $0 as NSURL })
            return DroppedFiles(pasteboard, accept: accept)
        }
        XCTAssertNil(read([other]))
        XCTAssertNil(read([track]))
        XCTAssertEqual(read([track], [".gpx"])?.accepted, 1)
        XCTAssertEqual(read([track], [".gpx"])?.kinds, [])
        let mixed = try XCTUnwrap(read([photo, text, other]))
        XCTAssertEqual([mixed.accepted, mixed.files.count], [2, 3], "the import says what it skips")
        XCTAssertEqual(mixed.kinds, ["photo", "markdown"])
        XCTAssertEqual(read([folder])?.accepted, 1, "a folder")
        XCTAssertEqual(mixed.operation([.copy, .link], mode: "link"), .link)
        XCTAssertEqual(mixed.operation([.copy], mode: "link"), .copy)
    }

    func testTilesAndContentAreReadBack() throws {
        XCTAssertNil(CanvasDrag(pasteboard, accept: []))
        pasteboard.writeObjects(["one", "two"].map { id in
            let item = NSPasteboardItem()
            item.setString(AssetKind.photo.pasteboardText(id), forType: AssetKind.pasteboardType)
            return item
        })
        guard case .assets(let assets)? = CanvasDrag(pasteboard, accept: []) else { return XCTFail("no assets") }
        XCTAssertEqual(assets.map(\.id), ["one", "two"])
        let content = DraggedContent(isPhoto: true, source: "s", spread: "a", page: "left", box: "hero")
        pasteboard.clearContents()
        pasteboard.writeObjects([content.pasteboardItem])
        guard case .content(let read)? = CanvasDrag(pasteboard, accept: []) else { return XCTFail("no content") }
        XCTAssertEqual(read, content)
    }

    func testTheBoxOnTopTakesADropAndASmallerOneOverASetToo() {
        func place(_ kind: String, _ id: String, _ x: Double, _ y: Double, _ size: Double) -> SheetPlace { SheetPlace(kind: kind, id: id, x: x, y: y, width: size, height: size) }
        let places = SheetPlaces(spread: "a", places: [place("photo", "back", 0, 0, 1), place("photo", "inset", 0.4, 0.4, 0.2), place("markdown", "text", 0.4, 0.4, 0.2), place("set", "set", 0.3, 0.3, 0.4)])
        func at(_ x: Double, _ y: Double, _ kinds: Set<String> = ["photo"]) -> String? { places.place(at: CGPoint(x: x, y: y), for: kinds)?.id }
        XCTAssertEqual(at(0.1, 0.1), "back")
        XCTAssertEqual(at(0.5, 0.5), "inset")
        XCTAssertEqual(at(0.35, 0.35), "set")
        XCTAssertEqual(at(0.5, 0.5, ["markdown"]), "text")
        XCTAssertNil(at(0.1, 0.1, ["markdown"]))
        XCTAssertNil(at(0.5, 0.5, []))
    }

    func testThePlacesStayWithThePictureOfTheSheet() throws {
        let places = SheetPlaces(spread: "a", places: [SheetPlace(kind: "photo", id: "hero", page: "left", x: 0, y: 0, width: 0.5, height: 1)])
        let picture = try file("a.png"), link = folder.appendingPathComponent("b.png")
        XCTAssertNil(SheetPlaces.kept(with: picture))
        places.keep(with: picture)
        try FileManager.default.linkItem(at: picture, to: link)
        XCTAssertEqual(SheetPlaces.kept(with: link), places)
        try Data("y".utf8).write(to: picture, options: .atomic)
        XCTAssertNil(SheetPlaces.kept(with: picture), "a new picture has its own")
    }
}
