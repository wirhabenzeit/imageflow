import XCTest
@testable import ImageFlowBookDocument

@MainActor
final class DocumentLogicTests: XCTestCase {
    private struct Failed: Error {}

    func testTheSameBookOpenedTwiceIsOpenedOnce() throws {
        let opens = RunningOpens<String>(), a = URL(fileURLWithPath: "/a"), b = URL(fileURLWithPath: "/b")
        var log: [String] = []
        func note(_ name: String) -> RunningOpens<String>.Completion {
            { result, joined in log.append("\(name) \((try? result.get()) ?? "failed")\(joined ? " joined" : "")") }
        }
        XCTAssertTrue(opens.join(a, then: note("1")))
        XCTAssertFalse(opens.join(a, then: note("2")))
        XCTAssertTrue(opens.join(b, then: note("3")))
        opens.finish(b, .failure(Failed()))
        XCTAssertEqual(opens.folders, [a])
        // A request made when the first is answered is a new one.
        XCTAssertFalse(opens.join(a) { _, _ in log.append(opens.join(a, then: note("5")) ? "again" : "joined an opening that is over") })
        opens.finish(a, .success("A"))
        XCTAssertEqual(log, ["3 failed", "1 A", "2 A joined", "again"])
        XCTAssertEqual(opens.folders, [a])
    }

    func testAFolderHasOneURL() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-document-tests-" + UUID().uuidString, isDirectory: true)
        let book = work.appendingPathComponent("Book.imageflow", isDirectory: true)
        try FileManager.default.createDirectory(at: book, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let link = work.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: book)
        let place = BookPlace.canonical(book)
        XCTAssertEqual(place.lastPathComponent, "Book.imageflow")
        XCTAssertEqual(BookPlace.canonical(link), place)
        XCTAssertEqual(BookPlace.canonical(work.appendingPathComponent("x/../Book.imageflow", isDirectory: false)), place)
        let shouted = work.appendingPathComponent("BOOK.imageflow")
        if FileManager.default.fileExists(atPath: shouted.path) { XCTAssertEqual(BookPlace.canonical(shouted), place) }
        XCTAssertEqual(BookPlace.canonical(work.appendingPathComponent("None")).lastPathComponent, "None")
    }

    func testTheCommandsThatAppKitWouldCarryOutItselfAreRefused() {
        for action in ["lockDocument:", "unlockDocument:", "browseDocumentVersions:", "duplicateDocument:", "revertDocumentToSaved:", "saveDocumentAs:",
                       "saveDocumentTo:", "moveDocumentToUbiquityContainer:", "printDocument:", "runPageLayout:", "saveDocumentToPDF:", "shareUbiquitousDocument:"] {
            XCTAssertEqual(DocumentCommands.offer(action, nil), .init(false), action)
        }
        for action in ["renameDocument:", "moveDocument:", "performClose:"] { XCTAssertNil(DocumentCommands.offer(action, nil), action) }
        XCTAssertEqual(DocumentCommands.offer("saveDocument:", nil), .init(true))
        XCTAssertEqual(DocumentCommands.offer("undoBook:", nil), .init(false, title: "Undo"))
    }

    func testTheLaunchArguments() throws {
        XCTAssertNil(try DocumentLaunch(["ImageFlow", "--work", "/w", "--book", "/a", "--document-service"]))
        let usual = try XCTUnwrap(DocumentLaunch(["ImageFlow", "--state", "/s"]) { URL(fileURLWithPath: "/support") })
        XCTAssertEqual(usual.locations(for: URL(fileURLWithPath: "/a")).electronState?.path, "/support/ImageFlow/persistence")
        XCTAssertThrowsError(try DocumentLaunch(["ImageFlow", "--swift-document", "--user-data", "/u", "--book"]))
        XCTAssertThrowsError(try DocumentLaunch(["ImageFlow", "--user-data", "--swift-document"]))
        let launch = try XCTUnwrap(DocumentLaunch(["ImageFlow", "--work", "/w", "--book", "/a", "--user-data", "/u", "--copies", "/c", "--book", "/b", "--swift-document"]))
        XCTAssertEqual(launch.books.map(\.path), ["/a", "/b"])
        XCTAssertEqual(launch.settings.path, "/u")
        let run = try XCTUnwrap(DocumentLaunch(["ImageFlow", "--settings", "/w/settings"]) { URL(fileURLWithPath: "/support") })
        XCTAssertEqual([run.settings.path, run.locations(for: URL(fileURLWithPath: "/a")).electronState?.path], ["/w/settings", "/support/ImageFlow/persistence"])
        let copy = launch.locations(for: URL(fileURLWithPath: "/c/Book.imageflow"))
        XCTAssertEqual(copy.books.path, "/c/state")
        XCTAssertNil(copy.electronState)
        for folder in ["/a", "/copies/Book.imageflow"] {
            let real = launch.locations(for: URL(fileURLWithPath: folder))
            XCTAssertEqual([real.books, real.electronState, real.electronApprovals, real.electronSources].map { $0?.path },
                           ["/u/books", "/u/persistence", "/u/source-access", "/u/source-cache/books"])
        }
        let test = try XCTUnwrap(DocumentLaunch(["ImageFlow", "--swift-document", "--user-data", "/u", "--state", "/s"])).locations(for: URL(fileURLWithPath: "/a"))
        XCTAssertEqual([test.books.path, test.electronState?.path], ["/s", "/u/persistence"])
    }
}
