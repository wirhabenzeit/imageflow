import XCTest
@testable import ImageFlowAgentTools
import ImageFlowBookCore
import ImageFlowEditing

/// Which sheets a batch of an agent changes, and so whether it has to wait for an open editor.
final class OpenEditorTests: XCTestCase {
    private func footprint(_ operations: String) throws -> EditFootprint { EditFootprint((try Value(parsing: Array(operations.utf8)).list ?? []).map { EditOperation($0.record ?? Record()) }) }

    func testAnEditorKeepsItsSheetOrItsPage() throws {
        func allows(_ editor: OpenEditor, _ operation: String) throws -> Bool { editor.allows(try footprint("[\(operation)]")) }
        let editor = OpenEditor(label: "text editor", spread: "a"), page = OpenEditor(label: "text editor", spread: "a", page: "left")
        XCTAssertTrue(try allows(editor, #"{"op":"clear_box","spread":"b","box":"x"}"#))
        XCTAssertFalse(try allows(editor, #"{"op":"clear_box","spread":"a","box":"x"}"#))
        XCTAssertFalse(try allows(editor, #"{"op":"clear_box","spread":"a","page":"left","box":"x"}"#))
        XCTAssertFalse(try allows(editor, #"{"op":"set_title","title":"T"}"#))
        XCTAssertTrue(try allows(editor, #"{"op":"turn_photo","spread":"b","box":"x","by":"left"}"#))
        XCTAssertFalse(try allows(editor, #"{"op":"turn_photo","spread":"a","box":"x","by":"left"}"#))
        XCTAssertTrue(try allows(page, #"{"op":"clear_box","spread":"a","page":"right","box":"x"}"#))
        XCTAssertFalse(try allows(page, #"{"op":"clear_box","spread":"a","page":"left","box":"x"}"#))
        XCTAssertFalse(try allows(page, #"{"op":"switch_layout","spread":"a","definition":"y"}"#))
        XCTAssertFalse(try allows(OpenEditor(label: "Note"), #"{"op":"clear_box","spread":"b","box":"x"}"#))
        XCTAssertFalse(try allows(OpenEditor(label: "crop editor", spread: ".cover"), #"{"op":"clear_box","cover":true,"box":"x"}"#))
    }
}
