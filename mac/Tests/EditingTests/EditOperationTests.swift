import XCTest
import Foundation
@testable import ImageFlowBookCore
import ImageFlowEditing

/// The typed form of the operations, and the record that pages, agents and the rules know: every operation of the edit goldens, good or bad, means the same after it was read and written.
final class EditOperationTests: XCTestCase {
    func testEveryGoldenOperationSurvivesTheTypedForm() throws {
        let fixtures = EditGolden.fixtures.deletingLastPathComponent()
        var found: [String: Record] = [:]
        for folder in ["edits", "unit-tests/edits"] {
            let files = try XCTUnwrap(FileManager.default.enumerator(at: fixtures.appendingPathComponent(folder), includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "json" }
            for file in files { Self.collect(try Value(parsing: Data(contentsOf: file)), into: &found) }
        }
        var counts: [String: Int] = [:]
        for (written, record) in found {
            let operation = EditOperation(record), again = operation.record, name = record["op"]?.text?.text ?? ""
            XCTAssertEqual(EditOperation(again), operation, written)
            let (before, after) = (Self.problem(record), Self.problem(again))
            XCTAssertEqual(after, before, "the rules say something else of \(written)")
            XCTAssertEqual(Self.plain(.record(again)), Self.plain(.record(record)), written)
            if case .unread = operation {
                XCTAssertNotNil(before, "the rules take an operation that has no typed form: \(written)")
                XCTAssertEqual(again, record)
                counts["unread", default: 0] += 1
            } else { counts[name, default: 0] += 1 }
        }
        for command in bookCommands { XCTAssertGreaterThan(counts[command.name] ?? 0, 0, "no golden has " + command.name) }
        XCTAssertGreaterThan(counts["unread"] ?? 0, 0)
        print("GOLDEN operations in the typed form: \(found.count), \(counts["unread"] ?? 0) of them malformed")
    }

    /// What no golden has: each is refused as it was sent, or means what the rules take it for.
    func testWhatHasNoTypedFormGoesToTheRulesAsItCame() throws {
        for text in [#"{}"#, #"{"op":"paint"}"#, #"{"op":1}"#, #"{"op":"set_title"}"#, #"{"op":"set_title","title":"A","more":1}"#, #"{"op":"clear_box","spread":".cover","box":"hero"}"#,
                     #"{"op":"clear_box","cover":false,"spread":"one","box":"hero"}"#, #"{"op":"place_kept","cover":true,"item":{"location":"spread","box":"a","source":"b"},"to":{"page":"left","box":"hero"}}"#,
                     #"{"op":"set_crop","spread":"one","box":"hero","centerX":0.5,"centerY":0.5,"zoom":1,"rotation":0.5}"#, #"{"op":"add_sources"}"#, #"{"op":"add_sources","sources":[]}"#,
                     #"{"op":"place_kept","spread":"one","item":{"location":"middle","box":"a","source":"b"},"to":{"box":"hero"}}"#] {
            let record = try XCTUnwrap(Value(parsing: Data(text.utf8)).record), operation = EditOperation(record)
            XCTAssertEqual(operation, .unread(record), text)
            XCTAssertEqual(operation.record, record, text)
            XCTAssertNotNil(Self.problem(record), text)
        }
        func read(_ text: String) throws -> EditOperation { EditOperation(try XCTUnwrap(Value(parsing: Data(text.utf8)).record)) }
        XCTAssertEqual(try read(#"{"scope":"cover","cover":true,"key":"title","value":"A","op":"set_parameter"}"#), .setParameter(ParameterAddress(sheet: coverID, key: "title"), to: .text("A")))
        XCTAssertEqual(try read(#"{"op":"insert_list_item","scope":"document","key":"list","item":{},"after":null}"#), .insertListItem(Record(), in: ParameterAddress(sheet: nil, key: "list"), at: .first))
        XCTAssertEqual(try read(#"{"op":"insert_list_item","scope":"document","key":"list","item":{}}"#), .insertListItem(Record(), in: ParameterAddress(sheet: nil, key: "list"), at: .last))
    }

    func testAnOperationSaysWhichSheetsItIsAbout() {
        let box = BoxPlace("hero", of: "one", page: .left), other = BoxPlace("hero", of: coverID), caption = ParameterAddress(sheet: coverID, key: "caption")
        for (operation, sheets) in [(.clearBox(box), ["one"]), (.swapContent(box, other), ["one", coverID]), (.dragContent(box, to: DropPlace(other, isSet: true)), ["one", coverID]), (.setParameter(caption, to: .null), [coverID]),
                                    (.moveSpreads(["one", "two"], to: .up), ["one", "two"]), (.moveSpread("two", after: "one"), ["two"]), (.setTitle("one"), []), (.resetParameter(ParameterAddress(sheet: nil, key: "one")), [])] as [(EditOperation, [ExactString])] {
            for sheet in ["one", "two", coverID] as [ExactString] { XCTAssertEqual(operation.isAbout(sheet.text), sheets.contains(sheet), "\(operation), \(sheet)") }
        }
    }

    private static func collect(_ json: Value, into found: inout [String: Record]) {
        switch json {
        case .list(let items): for item in items { collect(item, into: &found) }
        case .record(let object):
            if object["op"] != nil { found[json.jsonText] = object }
            for entry in object.fields { collect(entry.value, into: &found) }
        default: break
        }
    }
    private static func problem(_ record: Record) -> String? {
        do { _ = try readOperations(.list([Value.record(record).json]), limit: nil) } catch let error as CommandError { return error.code + ": " + error.message } catch { return "\(error)" }
        return nil
    }
    /// Without the order of the fields, and without what says nothing.
    private static func plain(_ value: Value) -> Value {
        if case .list(let items) = value { return .list(items.map(plain)) }
        guard case .record(let record) = value else { return value }
        var fields = record.entries.filter { !(["params", "boxes", "elements", "ids", "passedOver", "provided"].contains($0.key) && [.record(Record()), .list([])].contains($0.value)) }
        if record["op"] == .text("add_sources") { fields.removeAll { $0.key == "kind" } }
        if record["scope"] == .text("cover") { fields.removeAll { $0.key == "cover" } }
        return .list(fields.sorted { $0.key.text < $1.key.text }.map { .list([.text($0.key), plain($0.value)]) })
    }
}
