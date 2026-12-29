import AppKit
import ImageFlowUI
import XCTest
@testable import ImageFlowPageChannel
@testable import ImageFlowMacViews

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

    /// Another app's answer comes on the queue of the drop, not on the main thread.
    func testPromisedFilesAreReceivedOffTheMainThread() async throws {
        final class Promise: NSFilePromiseReceiver {
            override var fileNames: [String] { ["a.jpg"] }
            override func receivePromisedFiles(atDestination folder: URL, options: [AnyHashable: Any] = [:], operationQueue: OperationQueue, reader: @escaping (URL, (any Error)?) -> Void) {
                nonisolated(unsafe) let reader = reader // Called once, as AppKit does.
                operationQueue.addOperation { reader(folder.appendingPathComponent("a.jpg"), nil) }
            }
        }
        var dropped = DroppedFiles([], accept: [])
        dropped.promises = [Promise()]
        let (folder, files) = try XCTUnwrap(dropped.receive())
        defer { try? FileManager.default.removeItem(at: folder) }
        let received = await files.value
        XCTAssertEqual(received.map(\.lastPathComponent), ["a.jpg"])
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
}
