import XCTest
import Foundation
@testable import ImageFlowBookCore

/// The typed form of the operations, and the records that pages and agents send: each operation means the same in both, and is refused in the same words.
final class EditOperationTests: XCTestCase {
    func testEveryGoldenOperationMeansTheSameInBothForms() throws {
        var counts: [OperationName?: Int] = [:]
        let found = try Self.goldens()
        for (written, record) in found {
            let operation = EditOperation(record)
            XCTAssertEqual(Self.problem(operation), Self.problem(of: record), written)
            if case .unread = operation {
                XCTAssertNotNil(Self.problem(of: record), "no typed form for \(written)")
                counts[nil, default: 0] += 1
                continue
            }
            let again = operation.record
            XCTAssertEqual(EditOperation(again), operation, written)
            XCTAssertEqual(Self.plain(.record(again)), Self.plain(.record(record)), written)
            counts[OperationName(record), default: 0] += 1
        }
        for name in OperationName.allCases { XCTAssertGreaterThan(counts[name] ?? 0, 0, "no golden has " + name.rawValue) }
        XCTAssertGreaterThan(counts[nil] ?? 0, 0)
        print("GOLDEN operations in the typed form: \(found.count), \(counts[nil] ?? 0) of them malformed")
    }

    /// Each field of an operation of every kind in turn with values it cannot have, left out, and beside one that is unknown: the operation is refused as the shape of its record says, whether it
    /// could be read or not, or it is taken. Nobody else compares the checks of the commands with the shapes.
    func testAMalformedOperationIsRefusedAsItsShapeSays() throws {
        let bad: [Value] = [.null, .bool(false), .bool(true), .number(-1), .number(-0.5), .number(0.5), .number(1_000_000.5), .number(1e7), .text(""), .text("no id!"), .text("$new"), .text("constructor"), .text(coverID), .text(ExactString(String(repeating: "a", count: 300))),
                            .list([]), .list([.text("no id!")]), .list([.record(Record())]), .record(Record()), .record(Record(["no id!": .number(1)])), .record(Record(["__proto__": .number(1)]))]
        func variants(_ value: Value, isWhole: Bool = false) -> [Value?] {
            var all: [Value?] = isWhole ? [] : [nil] + bad
            if case .record(let record) = value {
                for entry in record.entries where !(isWhole && entry.key == "op") { all += variants(entry.value).map { .record($0.map { record.setting([entry.key], $0) } ?? record.removing([entry.key])) } }
                for (key, value) in [("more", .null), ("cover", .bool(true)), ("page", .text("left"))] as [(ExactString, Value)] where record[key] == nil { all.append(.record(record.setting([key], value))) }
            } else if case .list(let items) = value, let first = items.first {
                all += variants(first).map { .list(($0.map { [$0] } ?? []) + items.dropFirst()) } + [.list(Array(repeating: first, count: 101)), .list(Array(repeating: first, count: 1001))]
            }
            return all
        }
        var kinds = Set<String>(), refused = 0, taken = 0
        for (_, record) in try Self.goldens().sorted(by: { $0.key < $1.key }) where Self.problem(of: record) == nil {
            // One of each kind, by its fields.
            guard kinds.insert(Self.plain(.record(record.setting(["op"], .null))).list.map { "\($0.compactMap { $0.list?.first })" }! + (record.string("op") ?? "") + (record.string("scope") ?? "")).inserted else { continue }
            for case .record(let variant)? in variants(.record(record), isWhole: true) {
                let wanted = Self.problem(of: variant)
                XCTAssertEqual(Self.problem(EditOperation(variant)), wanted, Value.record(variant).jsonText.prefix(500).description)
                if wanted == nil { taken += 1 } else { refused += 1 }
            }
        }
        XCTAssertGreaterThan(refused, 5_000)
        XCTAssertGreaterThan(taken, 500)
    }

    /// What the app could ask for by mistake is refused as it would be of a page or an agent.
    func testATypedOperationIsCheckedLikeItsRecord() {
        let box = BoxPlace("hero", of: "one"), bad: ExactString = "no id!", cover = BoxPlace("hero", of: coverID, page: .left), kept = KeptPlace(page: nil, box: "hero", source: "dunes"), list = ParameterAddress(sheet: "one", key: "stops")
        let all: [EditOperation] = [
            .setTitle(" "), .selectFormat(bad), .setParameter(ParameterAddress(sheet: bad, key: bad), to: .null), .setParameter(list, to: .null), .setParameter(list, to: .number(.nan)), .setParameter(list, to: .number(.infinity)),
            .setParameter(ParameterAddress(sheet: nil, page: .left, key: "a"), to: .null), .setParameter(ParameterAddress(sheet: nil, page: .left, key: "a"), to: .number(1)), .resetParameter(ParameterAddress(sheet: nil, owner: .box("hero"), key: "a")),
            .resetParameter(ParameterAddress(sheet: "one", owner: .element(bad), key: bad)), .insertListItem(Record(["a": .null]), in: list, at: .after(bad)), .insertListItem(Record(), in: list, at: .after(bad)),
            .updateListItem(bad, in: list, values: Record([bad: .null])), .updateListItem("a", in: list, values: Record([bad: .text("x")])), .removeListItem(bad, from: list), .moveListItem("a", in: list, after: bad),
            .insertSpread(bad, at: NewSpreadPlace(name: bad)), .insertSpread("a", at: NewSpreadPlace(.after(bad), name: "$a")), .insertSpread("a", NewContent(parameters: Record(["a": .null]))), .insertSpread("a", NewContent(boxes: Record(["hero": .record(Record(["crops": .record(Record())]))]))),
            .insertPagePair(left: nil, right: nil), .insertPagePair(left: NewPage(bad), right: NewPage(nil)), .insertPagePair(left: nil, right: NewPage(nil, NewContent(elements: Record(["a": .null])))), .duplicateSpread(coverID), .moveSpread("one", after: coverID),
            .moveSpreads([], to: .up), .moveSpreads(["one", bad], to: .up), .removeSpread(bad), .swapPages(bad), .clearPage(bad, .left), .switchLayout(bad, to: bad), .switchLayout("one", to: bad),
            .assignSource(.photo(bad), to: box), .assignSource(.text("a"), to: BoxPlace(bad, of: bad)), .clearBox(BoxPlace(bad, of: coverID)), .swapContent(box, BoxPlace(bad, of: "one")), .dragContent(box, to: DropPlace(BoxPlace(bad, of: "one"), isSet: true)),
            .setCrop(box, Crop(centerX: -1, centerY: 2, zoom: 0)), .setCrop(box, Crop(centerX: 0, centerY: .nan, zoom: 1)), .setCrop(box, Crop(centerX: 0, centerY: 1, zoom: 21), rotation: 45), .setCrop(box, Crop(centerX: 0, centerY: 1, zoom: 1), rotation: 45), .turnPhoto(BoxPlace("hero", of: bad), .left),
            .addSetItems([], to: box), .addSetItems(Array(repeating: "a", count: 101), to: box), .addSetItems(["a"], to: cover), .addSetItems(["a"], to: box, before: bad), .removeSetItem(bad, from: cover), .moveSetItem("a", in: box, before: bad),
            .placeKept(kept, to: cover, swapping: false), .placeKept(KeptPlace(page: .left, box: "hero", source: "dunes", displaced: -1), to: box, swapping: true), .discardKept(KeptPlace(page: nil, box: bad, source: bad), of: "one"),
            .addSources([.photos(cloud: "x", local: nil, name: nil)]), .addSources([.lightroom(catalog: "x", uuid: "y", name: nil)], files: [ImportedFile(.photo, id: bad.text, path: "", isLinked: false)]), .addSources([], files: [ImportedFile(.text, id: bad.text, path: "", isLinked: true)]),
            .addSources([], passedOver: PassedOver(existing: -1)), .replaceSource("a", with: bad), .removeSources(.photo, []), .removeSources(.file, [bad]), .removeSources(.text, Array(repeating: "a", count: 1001)),
            .relocateSources([]), .relocateSources([RelocatedSource(.photo, id: "a", path: "here.jpg")]), .relocateSources([RelocatedSource(.photo, id: "a", path: "texts/a.md")]), .relocateSources([RelocatedSource(.photo, id: bad.text, path: "")]),
            .setPhotoMetadata(bad, []), .setTextDialect("a", ""), .setTextDialect(bad, nil),
        ]
        for operation in all {
            XCTAssertNotNil(Self.problem(operation), "\(operation)")
            XCTAssertEqual(Self.problem(operation), Self.problem(of: operation.record), "\(operation)")
        }
    }

    /// The batch is refused before any of it is carried out, and for the first operation that has no form, also if one before it cannot be done in this book.
    func testABatchIsCheckedBeforeItRuns() throws {
        let book = try Golden.edits(of: "everything").open(id: "id")
        func refusal(_ operations: [EditOperation], limit: Int? = nil) -> CommandError? { do { _ = try book.applying(operations, limit: limit); return nil } catch { return error as? CommandError } }
        XCTAssertEqual(refusal([.removeSpread("nowhere"), .setTitle(""), .selectFormat("no id!")]), CommandError(invalid: "Too small: expected string to have >=1 characters", operationIndex: 1))
        XCTAssertEqual(refusal([.removeSpread("nowhere"), .unread(Record(["op": .text("paint")]))])?.operationIndex, 1)
        XCTAssertEqual(refusal([.setTitle("A"), .removeSpread("nowhere")]), CommandError("SPREAD_NOT_FOUND", "Spread nowhere does not exist.", operationIndex: 1))
        XCTAssertEqual(refusal([]), CommandError(invalid: "Too small: expected array to have >=1 items"))
        XCTAssertEqual(refusal([.setTitle(""), .setTitle("")], limit: 1), CommandError(invalid: "Too big: expected array to have <=1 items"))
    }

    /// What no golden has: each is refused as it was sent, or means what the rules take it for.
    func testWhatHasNoTypedFormGoesToTheRulesAsItCame() throws {
        for text in [#"{}"#, #"{"op":"paint"}"#, #"{"op":1}"#, #"{"op":"set_title"}"#, #"{"op":"set_title","title":"A","more":1}"#, #"{"op":"clear_box","spread":".cover","box":"hero"}"#,
                     #"{"op":"clear_box","cover":false,"spread":"one","box":"hero"}"#, #"{"op":"place_kept","cover":true,"item":{"location":"spread","box":"a","source":"b"},"to":{"page":"left","box":"hero"}}"#,
                     #"{"op":"set_crop","spread":"one","box":"hero","centerX":0.5,"centerY":0.5,"zoom":1,"rotation":0.5}"#, #"{"op":"add_sources"}"#, #"{"op":"add_sources","sources":[]}"#, #"{"op":"add_sources","sources":[],"files":[]}"#,
                     #"{"op":"place_kept","spread":"one","item":{"location":"middle","box":"a","source":"b"},"to":{"box":"hero"}}"#] {
            let record = try XCTUnwrap(Value(parsing: Data(text.utf8)).record), operation = EditOperation(record)
            XCTAssertEqual(operation, .unread(record), text)
            XCTAssertNotNil(Self.problem(operation), text)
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

    private static func goldens() throws -> [String: Record] {
        var found: [String: Record] = [:]
        for folder in ["edits", "unit-tests/edits"] {
            let files = try XCTUnwrap(FileManager.default.enumerator(at: Golden.fixtures.appendingPathComponent(folder), includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "json" }
            for file in files { collect(try Value(parsing: Data(contentsOf: file)), into: &found) }
        }
        return found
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
    private static func problem(_ operation: EditOperation) -> String? {
        do { _ = try operation.command() } catch { return (error as? CommandError).map { $0.code + ": " + $0.message } ?? "\(error)" }
        return nil
    }
    /// By the shape of the record alone.
    private static func problem(of record: Record) -> String? {
        guard let name = OperationName(record) else { return problem(.unread(record)) }
        let shape = name.command.shape, all = OperationShape([OperationShape.required("op", .anything)] + shape.fields, rule: shape.rule)
        return all.check.problem(Value.record(record).written).map { "INVALID_OPERATION: " + $0 }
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
