import XCTest
import ImageFlowBook
@testable import ImageFlowBookDocument

@MainActor
final class SavingBookTests: XCTestCase {
    func testWhatWasTypedIsSavedToo() async {
        var log: [String] = []
        let answer = await SavingBook.save(settle: { log.append("settle"); return true }, save: { log.append("save") })
        XCTAssertNil(answer)
        XCTAssertEqual(log, ["settle", "save"])
    }
    /// It must not look like a save, and the user has been told already.
    func testAnEditThatCannotBeEnteredIsNoSave() async throws {
        var isSaved = false
        let answer = await SavingBook.save(settle: { false }, save: { isSaved = true })
        XCTAssertEqual((answer as? CocoaError)?.code, .userCancelled)
        XCTAssertFalse(SavingBook.isNews(try XCTUnwrap(answer)))
        XCTAssertFalse(isSaved)
    }
    func testASaveThatFails() async throws {
        let answer = await SavingBook.save(settle: { true }, save: { throw BookError.diskFull })
        XCTAssertEqual(answer as? BookError, .diskFull)
        XCTAssertTrue(SavingBook.isNews(try XCTUnwrap(answer)))
    }
}
