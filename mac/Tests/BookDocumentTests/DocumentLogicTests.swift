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

    func testTheCommandsThatAppKitWouldCarryOutItselfAreRefused() {
        for action in ["lockDocument:", "unlockDocument:", "browseDocumentVersions:", "duplicateDocument:", "revertDocumentToSaved:", "saveDocumentAs:",
                       "saveDocumentTo:", "moveDocumentToUbiquityContainer:", "printDocument:", "runPageLayout:", "saveDocumentToPDF:", "shareUbiquitousDocument:"] {
            XCTAssertEqual(DocumentCommands.offer(action, nil), .init(false), action)
        }
        for action in ["renameDocument:", "moveDocument:", "performClose:"] { XCTAssertNil(DocumentCommands.offer(action, nil), action) }
        XCTAssertEqual(DocumentCommands.offer("saveDocument:", nil), .init(true))
        XCTAssertEqual(DocumentCommands.offer("undoBook:", nil), .init(false, title: "Undo"))
    }
}
