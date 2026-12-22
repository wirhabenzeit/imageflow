import XCTest
@testable import ImageFlowBookCore

/// What `reset_parameter` and the commands for single list items do that one would not expect. It is what the TypeScript rules
/// do, and the goldens have cases of it; here it is said in words, so that a change of it is one on purpose.
final class ListItemTests: XCTestCase {
    private func book(params: String = "{}", elements: String = "{}", boxes: String = "{}") throws -> LiveBook {
        let declared = #"{"stops":{"type":"list","label":"Stops","min":1,"max":2,"default":[{"km":3,"id":"a"}],"item":{"name":{"type":"string","label":"Name","default":"-"},"km":{"type":"number","label":"Kilometres","default":0}}},"plain":{"type":"string","label":"Plain","default":""}}"#
        let template = #"{"parameters":"# + declared + #","format":{"structure":{"facingPages":true}},"spreads":{"wide":{"label":"Wide","span":"spread","parameters":{},"elements":{"map":{"label":"Map","parameters":"# + declared + #"}},"boxes":{"one":{"type":"photo","label":"One","parameters":"# + declared + "}}}}}"
        let project = #"{"schemaVersion":1,"title":"T","bookId":"11111111-2222-4333-8444-555555555555","template":{"id":"t","version":"1"},"params":"# + params + #","texts":{},"files":{},"spreads":[{"id":"s","definition":"wide","params":{},"elements":"# + elements + #","boxes":"# + boxes + "}]}"
        return try LiveBook(project: Array(project.utf8), photos: Array("{}".utf8), template: Template(JSONParser.parse(template)))
    }
    private func apply(_ operation: String, to book: LiveBook, random: RandomBytes = .system) throws -> LiveEdit {
        try book.applying(JSONParser.parse("[{" + operation + "}]"), random: random)
    }
    private func value(_ text: String) throws -> Value { try Value(JSONParser.parse(text)) }

    /// An operation that changes nothing about the default still saves it, with all the fields it left out.
    func testAnItemOfTheDefaultLeftAsItIsSavesTheDefault() throws {
        for (operation, message) in [(#""op":"update_list_item","id":"a","values":{}"#, "Updated item a of document.stops"), (#""op":"move_list_item","id":"a","after":null"#, "Moved item a in document.stops")] {
            let edit = try apply(operation + #","scope":"document","key":"stops""#, to: book())
            XCTAssertEqual(edit.messages, [message])
            XCTAssertEqual(edit.book.parameters["stops"], try value(#"[{"id":"a","name":"-","km":3}]"#))
            // Once it is saved, nothing happens.
            XCTAssertEqual(try apply(operation + #","scope":"document","key":"stops""#, to: edit.book).messages, [])
        }
    }
    /// A saved list with too few or too many items cannot be put right item by item.
    func testASavedListOfTheWrongLengthIsNotRepairedByItsItems() throws {
        XCTAssertThrowsError(try apply(#""op":"insert_list_item","scope":"document","key":"stops","item":{}"#, to: book(params: #"{"stops":[]}"#))) {
            XCTAssertEqual($0 as? CommandError, CommandError("INVALID_PARAMETER_VALUE", "The saved document.stops is not a valid list (has 0 items; it needs at least 1). Replace it with set_parameter or reset_parameter first.", operationIndex: 0))
        }
        XCTAssertThrowsError(try apply(#""op":"remove_list_item","scope":"document","key":"stops","id":"a""#, to: book(params: #"{"stops":[{"id":"a"},{"id":"b"},{"id":"c"}]}"#))) {
            XCTAssertEqual(($0 as? CommandError)?.code, "INVALID_PARAMETER_VALUE")
        }
    }
    /// The entry of an element goes with its last value, and with it what a newer version saved there. That of a box stays.
    func testResettingTheLastValueDropsAnElementButNotABox() throws {
        let entry = #"{"params":{"plain":"x"},"future":1}"#, start = try book(elements: #"{"map":"# + entry + "}", boxes: #"{"one":"# + entry + "}")
        let element = try apply(#""op":"reset_parameter","scope":"element","owner":"map","spread":"s","key":"plain""#, to: start)
        XCTAssertEqual(element.book.spreads[0].record["elements"], .record(Record()))
        XCTAssertEqual(element.change.parameters, [.init(address: ParameterAddress(sheet: "s", owner: .element("map"), key: "plain"), value: nil)])
        let box = try apply(#""op":"reset_parameter","scope":"box","owner":"one","spread":"s","key":"plain""#, to: start)
        XCTAssertEqual(box.book.spreads[0].record["boxes"], try value(#"{"one":{"params":{},"future":1}}"#))
    }

    /// No golden meets this: a new ID that the list has already is drawn again.
    func testANewIDThatIsTakenIsDrawnAgain() throws {
        final class Draws: @unchecked Sendable { var count = 0 }
        let draws = Draws(), random = RandomBytes { size in draws.count += 1; return Array(repeating: draws.count < 3 ? 0x11 : 0x22, count: size) }
        let insert = #""op":"insert_list_item","scope":"document","key":"stops","item":{}"#
        let one = try apply(insert, to: book(), random: random)
        XCTAssertEqual(one.messages, ["Added item i1111111111 to document.stops"])
        let two = try apply(insert, to: apply(#""op":"remove_list_item","scope":"document","key":"stops","id":"a""#, to: one.book).book, random: random)
        XCTAssertEqual(two.messages, ["Added item i2222222222 to document.stops"])
        XCTAssertEqual(draws.count, 3)
    }
}
