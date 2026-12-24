import XCTest
@testable import ImageFlowAgentTools
import ImageFlowBookCore

/// As tests/agent-footprint.test.ts has it.
final class OpenEditorTests: XCTestCase {
    private func footprint(_ operations: String) throws -> EditFootprint { EditFootprint(Value(try JSONParser.parse(Array(operations.utf8))).list ?? []) }

    func testOperationsOfOneSheetNameItsSpreadPageOrCover() throws {
        let batch = #"[{"op":"set_parameter","scope":"spread","spread":"a","key":"heading","value":"x"},{"op":"assign_source","spread":"b","page":"left","box":"hero"},{"op":"set_crop","cover":true,"box":"front"},{"op":"swap_content","from":{"spread":"c","box":"one"},"to":{"spread":"d","box":"two"}},{"op":"set_parameter","scope":"cover","key":"heading","value":"x"}]"#
        XCTAssertEqual(try footprint(batch), .sheets([.init(spread: "a", page: nil), .init(spread: "b", page: "left"), .init(spread: ".cover", page: nil), .init(spread: "c", page: nil),
                                                      .init(spread: "d", page: nil), .init(spread: ".cover", page: nil)]))
    }

    func testWhateverElseIsTheWholeBook() throws {
        for operation in [#"{"op":"set_title","title":"T"}"#, #"{"op":"select_format","format":"f"}"#, #"{"op":"set_parameter","scope":"document","key":"color","value":"x"}"#,
                          #"{"op":"insert_spread","definition":"x"}"#, #"{"op":"move_spread","spread":"a","after":"b"}"#, #"{"op":"remove_spread","spread":"a"}"#,
                          #"{"op":"duplicate_spread","spread":"a"}"#, #"{"op":"set_photo_metadata","photo":"p","values":{}}"#, #"{"op":"replace_source","source":"p","with":"q"}"#,
                          #"{"op":"assign_source","spread":"$new","box":"hero"}"#, #"{"op":"clear_box","spread":"a","page":"middle","box":"x"}"#, #"{"op":"swap_content","from":{"spread":"a"}}"#,
                          #"{"op":"future_operation","spread":"a"}"#, "null", #""set_title""#] {
            XCTAssertEqual(try footprint(#"[{"op":"clear_box","spread":"z","box":"x"},"# + operation + "]"), .book, operation)
        }
        XCTAssertEqual(try footprint("[]"), .book)
    }

    func testAnEditorKeepsItsSheetOrItsPage() throws {
        func allows(_ editor: OpenEditor, _ operation: String) throws -> Bool { editor.allows(try footprint("[\(operation)]")) }
        let editor = OpenEditor(label: "text editor", spread: "a"), page = OpenEditor(label: "text editor", spread: "a", page: "left")
        XCTAssertTrue(try allows(editor, #"{"op":"clear_box","spread":"b","box":"x"}"#))
        XCTAssertFalse(try allows(editor, #"{"op":"clear_box","spread":"a","box":"x"}"#))
        XCTAssertFalse(try allows(editor, #"{"op":"clear_box","spread":"a","page":"left","box":"x"}"#))
        XCTAssertFalse(try allows(editor, #"{"op":"set_title","title":"T"}"#))
        XCTAssertTrue(try allows(page, #"{"op":"clear_box","spread":"a","page":"right","box":"x"}"#))
        XCTAssertFalse(try allows(page, #"{"op":"clear_box","spread":"a","page":"left","box":"x"}"#))
        XCTAssertFalse(try allows(page, #"{"op":"switch_layout","spread":"a","definition":"y"}"#))
        XCTAssertFalse(try allows(OpenEditor(label: "Note"), #"{"op":"clear_box","spread":"b","box":"x"}"#))
        XCTAssertFalse(try allows(OpenEditor(label: "crop editor", spread: ".cover"), #"{"op":"clear_box","cover":true,"box":"x"}"#))
    }
}
