import ImageFlowBook
import ImageFlowBookCore
import XCTest
@testable import ImageFlowLibrary

final class DuplicatedBookTests: XCTestCase {
    private static let project = """
    {"schemaVersion":4,"title":"Summer","bookId":"b","importMode":"link","template":{"id":"t","version":"1"},"params":{},"texts":{"in":"texts/in.md","out":{"path":"/x/out.md","linked":true,"dialect":"obsidian"}},"files":{"data":{"path":"/x/data.csv","linked":true}},"spreads":[],"unknown":1}
    """
    private static let photos = #"{"own":{"path":"photos/own.jpg"},"out":{"path":"/x/out.jpg","linked":true,"title":"Mine"},"library":{"photos":{"cloud":"CLOUD-0001:001:x"},"caption":""}}"#
    private var book: BookSnapshot {
        BookSnapshot(revision: BookRevision(id: "r"), folder: URL(fileURLWithPath: "/b.imageflow"), bookID: "b", documents: ["project.json": Data(Self.project.utf8), "photos.json": Data(Self.photos.utf8), "texts/in.md": Data("In".utf8)], resources: [:])
    }
    private func object(_ data: Data?) throws -> [String: Any] { try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: Any]) }

    func testOnlyTheTitleOfACopyThatLinks() throws {
        let changes = try DuplicatedBook.changes(to: book, title: DuplicatedBook.title(of: "Summer "), originals: nil)
        XCTAssertFalse(changes.isWhole)
        var expected = try object(Data(Self.project.utf8))
        expected["title"] = "Summer Copy"
        XCTAssertEqual(try object(changes.documents["project.json"]) as NSDictionary, expected as NSDictionary)
        XCTAssertEqual(try object(changes.documents["photos.json"]) as NSDictionary, try object(Data(Self.photos.utf8)) as NSDictionary)
    }

    func testACopyWithAllFiles() throws {
        let file = URL(fileURLWithPath: "/tmp/made.jpg")
        var originals = [
            DuplicatedBook.Original(.init(.photo, id: "out", path: "photos/out-1/out.jpg", title: "Theirs"), file: file, contents: nil),
            .init(.init(.photo, id: "library", path: "photos/library-1/a.heic", title: "From Photos", caption: "Their caption"), file: file, contents: nil),
            .init(.init(.text, id: "out", path: "texts/out-1/out.md"), file: nil, contents: Data("Out".utf8)),
        ]
        // The parameter file was added while the others were collected.
        XCTAssertThrowsError(try DuplicatedBook.changes(to: book, title: "Copy", originals: originals))
        originals.append(.init(.init(.file, id: "data", path: "files/data-1/data.csv"), file: file, contents: nil))
        let changes = try DuplicatedBook.changes(to: book, title: "Copy", originals: originals), project = try object(changes.documents["project.json"]), photos = try object(changes.documents["photos.json"])
        XCTAssertTrue(changes.isWhole)
        XCTAssertEqual(changes.files.map(\.path), ["photos/out-1/out.jpg", "photos/library-1/a.heic", "files/data-1/data.csv"])
        XCTAssertEqual(changes.documents["texts/out-1/out.md"], Data("Out".utf8))
        XCTAssertEqual(project["texts"] as? NSDictionary, ["in": "texts/in.md", "out": ["dialect": "obsidian", "path": "texts/out-1/out.md"]] as NSDictionary)
        XCTAssertEqual(project["files"] as? NSDictionary, ["data": "files/data-1/data.csv"])
        XCTAssertEqual([project["importMode"] as? String, String(describing: project["unknown"] ?? "")], ["copy", "1"])
        // What the book says itself stays, also that there is no caption.
        XCTAssertEqual(photos as NSDictionary, ["own": ["path": "photos/own.jpg"], "out": ["path": "photos/out-1/out.jpg", "title": "Mine"], "library": ["path": "photos/library-1/a.heic", "title": "From Photos", "caption": ""]] as NSDictionary)
        // A text with a dialect needs format 6; a photo of a library no longer needs 4.
        XCTAssertEqual(project["schemaVersion"] as? Int, 6)
        XCTAssertEqual(try CopiedManifests.elsewhere(project: XCTUnwrap(changes.documents["project.json"]), photos: XCTUnwrap(changes.documents["photos.json"])), [])
    }
}
