import XCTest
@testable import ImageFlowLibrary

@MainActor
final class RecentBooksTests: LibraryTestCase {
    private func book(_ name: String) throws -> URL {
        let folder = work.appendingPathComponent("books/" + name + ".imageflow", isDirectory: true)
        try write(["project.json": "{}"], to: folder)
        return folder
    }

    func testTheLastOneIsTheFirstAndTheListIsKept() throws {
        let recents = RecentBooks(folder: work), a = try book("a"), b = try book("b")
        recents.note(a, title: "A", bookID: "ID-A")
        recents.note(b, title: "B", bookID: nil)
        recents.note(a, title: "A", bookID: "id-a")
        XCTAssertEqual(recents.books.map(\.title), ["A", "B"])
        // A new title is no opening, and one that is not in the list does not get in by it.
        recents.note(b, title: "B 2", bookID: "id-b", isOpening: false)
        recents.note(try book("c"), title: "C", bookID: nil, isOpening: false)
        recents.keep(cover: Data("cover".utf8), of: b)
        XCTAssertEqual(recents.books.map(\.title), ["A", "B 2"])
        let again = RecentBooks(folder: work)
        XCTAssertEqual(again.books, recents.books)
        XCTAssertEqual(try Data(contentsOf: again.cover(again.books[1].id)), Data("cover".utf8))
        again.remove(again.books[1].id)
        XCTAssertEqual(names(work.appendingPathComponent("Recent Covers")), [])
        again.clear()
        XCTAssertEqual(RecentBooks(folder: work).books, [])
        for index in 0..<25 { recents.note(work.appendingPathComponent("\(index)"), title: "", bookID: nil) }
        XCTAssertEqual(recents.books.count, RecentBooks.most)
    }

    func testAMovedBookIsFound() async throws {
        let recents = RecentBooks(folder: work), a = try book("a"), moved = work.appendingPathComponent("books/moved.imageflow", isDirectory: true)
        recents.note(a, title: "A", bookID: "id")
        // While it is where it was, another folder with its ID is another book.
        recents.note(try book("copy"), title: "A", bookID: "id")
        XCTAssertEqual(recents.books.count, 2)
        recents.remove(recents.books[0].id)
        try FileManager.default.moveItem(at: a, to: moved)
        let id = recents.books[0].id
        var places = await RecentBooks.places(of: recents.books)
        XCTAssertEqual(places[id]?.standardizedFileURL.resolvingSymlinksInPath().path, moved.resolvingSymlinksInPath().path)
        recents.note(moved, title: "A", bookID: "id")
        XCTAssertEqual(recents.books.map(\.id), [id])
        try FileManager.default.removeItem(at: moved)
        places = await RecentBooks.places(of: recents.books)
        XCTAssertNil(places[id])
        recents.move(id, to: try book("found"))
        XCTAssertEqual(recents.books[0].folder.lastPathComponent, "found.imageflow")
    }

    func testTheElectronAppsListIsTakenOverOnce() throws {
        let id = UUID().uuidString.lowercased(), cover = "data:image/jpeg;base64," + Data("cover".utf8).base64EncodedString()
        let old = #"[{"id":"\#(id)","path":"/books/A.imageflow","identity":"1:2","title":"A","openedAt":"2026-05-06T07:08:09.123Z","cover":"\#(cover)","syncs":true},{"id":"bad"},7]"#
        try write(["recent-documents.json": old], to: work)
        let recents = RecentBooks(folder: work)
        XCTAssertEqual(recents.books.map(\.title), ["A"])
        XCTAssertEqual(try Data(contentsOf: recents.cover(id)), Data("cover".utf8))
        recents.clear()
        XCTAssertEqual(RecentBooks(folder: work).books, [])
        XCTAssertEqual(try String(contentsOf: work.appendingPathComponent("recent-documents.json"), encoding: .utf8), old)
    }
}
