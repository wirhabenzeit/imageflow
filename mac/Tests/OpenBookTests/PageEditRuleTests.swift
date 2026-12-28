import XCTest
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowPageChannel
@testable import ImageFlowOpenBook

final class PageEditRuleTests: XCTestCase {
    private typealias Rule = EditRequest.StaleRule
    private typealias Expectation = EditRequest.Expectation
    private func request(history: String? = nil, _ basis: PageEditBasis? = nil) -> AppAsksRequestEdit {
        var request = AppAsksRequestEdit(operationId: "one", basedOn: "r1", history: history)
        request.expects = basis
        return request
    }

    func testAnEditWithoutWordsForWhatItMeansIsBesideWhatChanged() {
        XCTAssertEqual(Rule(request()), .applyBeside)
        XCTAssertEqual(Rule(request(history: "undo")), .apply)
        XCTAssertEqual(Rule(request(history: "redo", PageEditBasis(sheet: "a", layout: "photo"))), .apply, "a step of the history is of whatever came last")
    }

    func testWhatThePageSaysItMeans() {
        XCTAssertEqual(Rule(request(PageEditBasis(sheet: "a", layout: "photo"))), .applyIf(Expectation(sheet: "a", layout: "photo")))
        let basis = PageEditBasis(sheet: "cover", page: "left", layout: "two", box: PageEditBasisBox(id: "hero", kind: "photo", source: "segla"), values: [
            PageEditBasisValue(parameter: "boxes.hero.ratio", value: "0.5"), PageEditBasisValue(parameter: "document.accent"),
            PageEditBasisValue(photo: "segla", field: "caption", value: #""A peak""#)])
        XCTAssertEqual(Rule(request(basis)), .applyIf(Expectation(sheet: "cover", page: .left, layout: "two", box: .init("hero", photo: "segla"), values: [
            .parameter("boxes.hero.ratio", .number(0.5)), .parameter("document.accent", nil), .photo("segla", field: "caption", .text("A peak"))])))
        let empty = PageEditBasis(sheet: "a", layout: "text", box: PageEditBasisBox(id: "story", kind: "text"))
        XCTAssertEqual(Rule(request(empty)), .applyIf(Expectation(sheet: "a", layout: "text", box: .init("story", text: nil))))
    }

    func testAnExpectationNoBookCouldHoldIsNoRule() {
        for (what, basis) in [("a page that is no side", PageEditBasis(sheet: "a", page: "top", layout: "photo")),
                              ("a value of nothing", PageEditBasis(sheet: "a", layout: "photo", values: [PageEditBasisValue(value: "1")])),
                              ("a value of two things", PageEditBasis(sheet: "a", layout: "photo", values: [PageEditBasisValue(parameter: "ratio", photo: "segla", field: "caption")])),
                              ("a photo without a field", PageEditBasis(sheet: "a", layout: "photo", values: [PageEditBasisValue(photo: "segla")])),
                              ("a value that is no JSON", PageEditBasis(sheet: "a", layout: "photo", values: [PageEditBasisValue(parameter: "ratio", value: "{")]))] {
            XCTAssertNil(Rule(request(basis)), what)
        }
    }
}
