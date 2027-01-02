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

    /// A list of a later version, or of a damaged disk.
    func testOneBadEntryLosesNoOtherAndADamagedListIsKept() async throws {
        let file = work.appendingPathComponent("recents.json"), a = try book("a")
        try Data(#"[{"id":"1","path":"/books/A","title":"A","openedAt":1},{"id":7},{"id":"2","path":"/books/B","title":"B","openedAt":2}]"#.utf8).write(to: file)
        XCTAssertEqual(RecentBooks(folder: work).books.map(\.title), ["A", "B"])
        let damaged = Data(#"[{"id":"1","path""#.utf8)
        try damaged.write(to: file)
        let recents = RecentBooks(folder: work)
        XCTAssertEqual(recents.books, [])
        XCTAssertFalse(recents.begin(with: [(RecentBook(id: "3", folder: a, title: "A", openedAt: Date(), bookID: nil), nil)]), "it is this app's own all the same")
        await recents.note(a, title: "A", bookID: nil)
        XCTAssertEqual(RecentBooks(folder: work).books.map(\.title), ["A"])
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("recents.damaged.json")), damaged)
    }

    /// The system's list follows, without being read: an opening is noted, and anything else makes it anew.
    func testTheSystemsListIsMadeFromThisOne() async throws {
        let recents = RecentBooks(folder: work), a = try book("a"), b = try book("b"), c = try book("c")
        var mirrored: [URL]?
        func step(most: Int = 10) async -> SystemRecents.Step {
            let places = await RecentBooks.places(of: recents.books)
            defer { mirrored = SystemRecents.list(recents.books, at: places, most: most) }
            return SystemRecents.step(from: mirrored, to: recents.books, at: places, most: most)
        }
        for folder in [a, b] { await recents.note(folder, title: folder.lastPathComponent, bookID: nil) }
        var now = await step()
        XCTAssertEqual(now, .anew([b, a]), "at a start")
        now = await step()
        XCTAssertEqual(now, .nothing)
        for folder in [c, a] {
            await recents.note(folder, title: folder.lastPathComponent, bookID: nil)
            now = await step()
            XCTAssertEqual(now, .top(folder))
        }
        recents.remove(recents.books[1].id)
        now = await step()
        XCTAssertEqual(now, .anew([a, b]))
        // Its disk is away: it stays in the app's own list alone.
        try FileManager.default.removeItem(at: a)
        now = await step()
        XCTAssertEqual(now, .anew([b]))
        XCTAssertEqual(recents.books.count, 2)
        recents.clear()
        now = await step()
        XCTAssertEqual(now, .anew([]))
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
