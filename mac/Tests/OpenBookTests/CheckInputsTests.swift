import Foundation
import ImageFlowBookCheck
import ImageFlowBookCore
@testable import ImageFlowOpenBook
import XCTest

/// What a Book check is made from while the book goes on changing: always one state of it.
@MainActor
final class CheckInputsTests: OpenBookTestCase {
    private func finding(_ code: String) -> CheckFinding { CheckFinding(code: code, stage: "template", severity: "error", message: code) }

    func testAnEditWhileTheTypesAreCheckedHasAllReadAgain() async throws {
        let editing = try await open(), pages = editing.pages, first = await editing.session.current
        var asked = 0
        let inputs = try await pages.checkInputs {
            asked += 1
            guard asked == 1 else { return [finding("second")] }
            // The list of sheets and the two files of the book are others by now.
            let isRemoved = await editing.editSheets([.removeSpread("full")], label: "Spread deleted", basedOn: nil, ifStale: .apply)
            XCTAssertTrue(isRemoved)
            return [finding("first")]
        }
        let last = await editing.session.current, project = try XCTUnwrap(JSONSerialization.jsonObject(with: inputs.content.book.project) as? [String: Any])
        XCTAssertEqual(asked, 2)
        XCTAssertEqual(inputs.types, [finding("second")])
        XCTAssertNotEqual(first.snapshot.revision, last.snapshot.revision)
        XCTAssertEqual(inputs.content.book.revision, last.snapshot.revision)
        XCTAssertEqual(inputs.content.number, last.number)
        XCTAssertFalse(inputs.content.sheets.contains("full"))
        XCTAssertEqual(inputs.content.sheets.filter { $0 != coverID.text }, (project["spreads"] as? [[String: Any]])?.compactMap { $0["id"] as? String })

        // What is drawn is that book, whatever is edited from now on.
        let isRemoved = await editing.editSheets([.removeSpread("half")], label: "Spread deleted", basedOn: nil, ifStale: .apply)
        XCTAssertTrue(isRemoved)
        let (book, end) = try await pages.forCheck(inputs)
        XCTAssertEqual(book.revision, last.snapshot.revision)
        XCTAssertEqual(book.sheets, inputs.content.sheets)
        XCTAssertTrue(String(decoding: book.data, as: UTF8.self).contains("\"half\""))
        end()
    }

    func testAnotherPictureOrTemplateHasAllReadAgainToo() async throws {
        let editing = try await open(), pages = editing.pages
        var asked = 0
        _ = try await pages.checkInputs {
            asked += 1
            if asked == 1 { pages.changed(sourcesOnly: true) }
            if asked == 2 { pages.changed() }
            if asked == 3 { pages.network = ["https://tiles.example"] }
            return []
        }
        XCTAssertEqual(asked, 4)
    }

    func testABookThatNeverRestsIsNotCheckedAsSomethingInBetween() async throws {
        let editing = try await open(), pages = editing.pages
        var asked = 0
        let report = await pages.check {
            asked += 1
            pages.changed()
            return []
        }
        XCTAssertEqual(asked, 5)
        XCTAssertEqual(report?.report.issues?.map(\.message), ["The book kept changing while it was prepared for the check. Check it again when that is done."])
    }
}
