import XCTest
@testable import ImageFlowLibrary

@MainActor
final class RecentBooksTests: LibraryTestCase {
    private func book(_ name: String) throws -> URL {
        let folder = work.appendingPathComponent("books/" + name + ".imageflow", isDirectory: true)
        try write(["project.json": "{}"], to: folder)
        return folder
    }

    func testTheLastOneIsTheFirstAndTheListIsKept() async throws {
        let recents = RecentBooks(folder: work), a = try book("a"), b = try book("b")
        await recents.note(a, title: "A", bookID: "ID-A")
        await recents.note(b, title: "B", bookID: nil)
        await recents.note(a, title: "A", bookID: "id-a")
        XCTAssertEqual(recents.books.map(\.title), ["A", "B"])
        // A new title is no opening, and one that is not in the list does not get in by it.
        await recents.note(b, title: "B 2", bookID: "id-b", isOpening: false)
        await recents.note(try book("c"), title: "C", bookID: nil, isOpening: false)
        recents.keep(cover: Data("cover".utf8), of: b)
        XCTAssertEqual(recents.books.map(\.title), ["A", "B 2"])
        let again = RecentBooks(folder: work)
        XCTAssertEqual(again.books, recents.books)
        XCTAssertEqual(try Data(contentsOf: again.cover(again.books[1].id)), Data("cover".utf8))
        again.remove(again.books[1].id)
        XCTAssertEqual(names(work.appendingPathComponent("Recent Covers")), [])
        again.clear()
        XCTAssertEqual(RecentBooks(folder: work).books, [])
        for index in 0..<25 { await recents.note(work.appendingPathComponent("\(index)"), title: "", bookID: nil) }
        XCTAssertEqual(recents.books.count, RecentBooks.most)
    }

    /// They are written down off the main thread, and still one after the other.
    func testBooksOpenedTogetherAreAllThere() async throws {
        let recents = RecentBooks(folder: work), books = try (0..<8).map { try book("\($0)") }
        await withTaskGroup(of: Void.self) { group in
            for (index, book) in (books + books).enumerated() { group.addTask { await recents.note(book, title: "\(index % 8)", bookID: nil) } }
        }
        XCTAssertEqual(recents.books.map(\.title).sorted(), (0..<8).map(String.init))
        XCTAssertEqual(RecentBooks(folder: work).books, recents.books)
    }

    func testAMovedBookIsFound() async throws {
        let recents = RecentBooks(folder: work), a = try book("a"), moved = work.appendingPathComponent("books/moved.imageflow", isDirectory: true)
        await recents.note(a, title: "A", bookID: "id")
        // While it is where it was, another folder with its ID is another book.
        await recents.note(try book("copy"), title: "A", bookID: "id")
        XCTAssertEqual(recents.books.count, 2)
        recents.remove(recents.books[0].id)
        try FileManager.default.moveItem(at: a, to: moved)
        let id = recents.books[0].id
        var places = await RecentBooks.places(of: recents.books)
        XCTAssertEqual(places[id]?.standardizedFileURL.resolvingSymlinksInPath().path, moved.resolvingSymlinksInPath().path)
        await recents.note(moved, title: "A", bookID: "id")
        XCTAssertEqual(recents.books.map(\.id), [id])
        try FileManager.default.removeItem(at: moved)
        places = await RecentBooks.places(of: recents.books)
        XCTAssertNil(places[id])
        await recents.move(id, to: try book("found"))
        XCTAssertEqual(recents.books[0].folder.lastPathComponent, "found.imageflow")
    }
}
