import XCTest
import Foundation
@testable import ImageFlowBookCore

/// Reading and writing the two files of a book, and what the rules call a book.
final class BookDocumentRulesTests: XCTestCase {
    /// `JSON.stringify(JSON.parse(text), null, 2)` for numbers, strings and orders of keys, and what `JSON.parse` refuses.
    func testJSONAsNode() throws {
        let golden = try Golden.named("json")
        golden.replay("texts", golden.items("cases")) { item in
            let (text, expected) = (item.array?.strings.first ?? "", item.array?.strings.last ?? "")
            var out: [UInt8] = []
            JSONText.write(Value(try JSONParser.parse(text)), indent: 0, to: &out)
            return out == Array(expected.utf8) ? nil : "\(text): \(String(decoding: out, as: UTF8.self)), not \(expected)"
        }
        for text in golden.content.array("refused")?.strings ?? [] { XCTAssertThrowsError(try JSONParser.parse(text), text) }
    }
    func testJSONThatASwiftStringCannotHoldIsRefused() {
        for text in [#""\ud800""#, #""\udc00""#, #""\ud800x""#, #"{"\ud800":1}"#] {
            XCTAssertThrowsError(try JSONParser.parse(text)) { XCTAssertEqual(($0 as? JSONError)?.reason, .halfCharacter, text) }
        }
        XCTAssertThrowsError(try JSONParser.parse([0x22, 0xFF, 0x22]), "not UTF-8")
        let deep = String(repeating: "[", count: 100_000)
        XCTAssertThrowsError(try JSONParser.parse(deep)) { XCTAssertEqual(($0 as? JSONError)?.reason, .tooDeep) }
    }

    /// Single changes of a book's files: accepted or refused as by the zod schemas, at the same place, and saved alike.
    /// Without the full run, the first change of each kind: the last name on its way, whether it is accepted, and the message.
    func testSchemaAsTypeScript() throws {
        var sample = CaseSample()
        for golden in try Golden.all("schema") {
            let project = try JSONParser.parse(golden.text("project")), photos = try JSONParser.parse(golden.text("photos"))
            let savedProject = try golden.base("savedProject"), savedPhotos = try golden.base("savedPhotos")
            let cases = sample.of(golden) { item in
                let name = item.array("path")?.items.last { $0.string != nil }?.string ?? "", message = item.string("message")?.components(separatedBy: ": ").last
                return ["\(item.string("file") ?? ""), \(name): \(message.map { $0.filter { !$0.isNumber } } ?? "accepted")"]
            }
            golden.replay("changed books", cases) { item in
                let item = try XCTUnwrap(item.object), files = JSON.record([("project", project.clone()), ("photos", photos.clone())])
                try change(XCTUnwrap(files.object?[item.string("file") ?? ""]), item.array("path")?.items ?? [], item["value"])
                let what = "\(item.string("file") ?? "") \(shown(item["path"] ?? .null)) = \(item["value"].map(shown) ?? "nothing")"
                func bytes(_ file: String) -> [UInt8] { JSONText.compact(files.object?[file].map(Value.init) ?? .null) }
                do {
                    let book = try BookSchema.load(project: bytes("project"), photos: bytes("photos"))
                    guard item["ok"]?.bool == true else { return "\(what): accepted, not refused with \(item.string("message") ?? "")" }
                    let made = JSONText.file(book.project), expected = try savedProject.apply(item["project"])
                    if made != expected { return "\(what): project.json differs at \(difference(made, expected))" }
                    let index = JSONText.file(book.photos), expectedIndex = try savedPhotos.apply(item["photos"])
                    return index == expectedIndex ? nil : "\(what): photos.json differs at \(difference(index, expectedIndex))"
                } catch let error as DocumentError {
                    if item["ok"]?.bool == true { return "\(what): refused, \(error.localizedDescription)" }
                    // The messages of zod itself are not repeated word for word; the place is.
                    let place = error.path.joined(separator: " → "), message = item.string("message") ?? ""
                    if case .invalid = error.reason, !message.begins(with: place + ":") { return "\(what): refused at \(place), not with \(message)" }
                    return nil
                }
            }
        }
    }
    private func change(_ root: JSON, _ path: [JSON], _ value: JSON?) throws {
        var target = root
        for key in path.dropLast() { target = try XCTUnwrap(key.string.map { target.object?[$0] } ?? target.array?.items[Int(key.number ?? 0)]) }
        if let key = path.last?.string { target.object?[key] = value } else if let array = target.array, let index = path.last?.number.map({ Int($0) }) {
            if let value { if index < array.items.count { array.items[index] = value } else { array.items.append(value) } } else { array.items.remove(at: index) }
        }
    }

    func testErrorsSayWhereAndWhy() throws {
        let golden = try Golden.named("schema-everything"), photos = Array(try golden.text("photos").utf8)
        func message(_ project: String) -> String {
            do { _ = try BookSchema.load(project: Array(project.utf8), photos: photos); return "accepted" } catch { return error.localizedDescription }
        }
        XCTAssertEqual(message(#"{"schemaVersion": 99}"#), "This book was saved by a newer version of ImageFlow (book format 99; this version reads formats up to 7). Update ImageFlow to open it. The book was not changed.")
        XCTAssertTrue(message("{").begins(with: "project.json: "), message("{"))
        XCTAssertTrue(message("[]").begins(with: "project.json: "), message("[]"))
        XCTAssertEqual(message(try golden.text("project")), "accepted")
    }

    /// An earlier state in a book whose sources moved, were added or are written in another dialect since, as Undo saves it.
    func testRestoringAsTypeScript() throws {
        for golden in try Golden.all("restore") {
            let template = try golden.template(), project = try golden.base("savedProject"), photos = try golden.base("savedPhotos")
            golden.replay("restored states", golden.items("cases")) { item in
                let item = try XCTUnwrap(item.object)
                func files(_ key: String) throws -> ([UInt8], [UInt8]) { (try project.apply(item.object(key)?["project"]), try photos.apply(item.object(key)?["photos"])) }
                func book(_ key: String) throws -> LiveBook { let (project, photos) = try files(key); return try LiveBook(project: project, photos: photos, template: template) }
                let now = try book("now")
                var made = try book("then").restored(over: now)
                if made.id == nil && !made.hasSameProject(as: now) { made.id = "00000000-0000-4000-8000-000000000001" }
                let (expectedProject, expectedPhotos) = try files("result")
                if made.projectFile() != expectedProject { return "project.json differs at \(difference(made.projectFile(), expectedProject))" }
                if made.photosFile() != expectedPhotos { return "photos.json differs at \(difference(made.photosFile(), expectedPhotos))" }
                let change = LiveChange(from: now, to: made), writes = texts(item["writes"])
                if change.project != writes.contains("project") || change.photos != writes.contains("photos") { return "the change names other files than \(writes)" }
                return ChangeCheck.problem(change, now, made)
            }
        }
    }

    /// The answers of zod's `z.iso.date()`.
    /// Every page of a book made blank, by the plan alone; the cases of `clear_page` do it with the command.
    func testBlankPagesAsTypeScript() throws {
        let golden = try Golden.named("blank-pages"), layouts = try golden.template().layouts
        golden.replay("pages", golden.items("cases")) { item in
            let item = try XCTUnwrap(item.object), spread = try XCTUnwrap(item.object("spread")), page = try XCTUnwrap(item.string("page").flatMap(PageSide.init))
            let before = JSONText.compact(Value(.object(spread)))
            let change = try LayoutPlanner.plan(spread, LayoutTarget(page: page), layouts, random: countedBytes(from: 0))
            if JSONText.compact(Value(.object(spread))) != before { return "the plan changed the spread" }
            // The order of the keys inside is that of the file only after the schema.
            if !JSON.equal(.object(change.spread), item["result"]) { return "\(shown(.object(change.spread)))\nnot \(shown(item["result"] ?? .null))" }
            if !sameBytes(change.summary, item.string("summary") ?? "") { return change.summary + "\nnot " + (item.string("summary") ?? "") }
            return change.reflow == item["reflow"]?.bool ? nil : "reflow"
        }
    }
    func testDatesOfLeapYears() throws {
        let date = try Parameter(try JSONParser.parse(#"{"type":"date","label":"Day","default":""}"#))
        let expected = ["2000-02-29": true, "1900-02-29": false, "2024-02-29": true, "2023-02-29": false, "2400-02-29": true, "2026-04-31": false, "2026-12-31": true]
        for (text, isDate) in expected { XCTAssertEqual(date.accepts(.string(text)), isDate, text) }
    }
    /// A build from before turned pictures would show them as imported, on the cover too, so the book has to say it holds some.
    func testATurnedPictureOnTheCoverAloneSetsTheBookFormat() throws {
        let golden = try Golden.edits(of: "starter").start, photos = try golden.text("photos"), template = try golden.template()
        let project = try XCTUnwrap(try JSONParser.parse(try golden.text("project")).object)
        let photo = try XCTUnwrap(try JSONParser.parse(photos).object?.keys.first)
        func format(_ turn: String) throws -> Int {
            project["cover"] = try JSONParser.parse(#"{"definition":"cover","params":{},"elements":{},"boxes":{"hero":{"photo":""# + photo + #"","params":{}"# + turn + "}}}")
            return try LiveBook(project: JSONText.file(project), photos: Array(photos.utf8), template: template).format
        }
        XCTAssertEqual(try format(""), 3)
        XCTAssertEqual(try format(#","rotation":90"#), 5)
        XCTAssertEqual(try format(#","mirror":true"#), 5)
    }

    /// Photo IDs that are numbers come first and in order, whatever order they are added in. That must not take time that
    /// grows with the square of their number: 20,000 took about 20 s in a debug build when each looked for its place from the start.
    func testManyNumericKeysLoadInAStraightLine() throws {
        let count = 20_000
        func photos(_ ids: some Sequence<String>) -> [UInt8] { Array(("{" + ids.map { "\"" + $0 + #"":{"path":"photos/"# + $0 + #".jpg"}"# }.joined(separator: ",") + "}").utf8) }
        func seconds(_ body: () throws -> Void) rethrows -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            try body()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        }
        func load(_ photos: [UInt8]) throws -> JObject { try BookSchema.parsePhotos(JSONParser.parse(photos)) }
        let named = try seconds { XCTAssertEqual(try load(photos((0..<count).map { "p\($0)" })).count, count) }
        let numbered = try seconds { XCTAssertEqual(try load(photos((0..<count).map { String($0) })).keys.last, String(count - 1)) }
        // A slow machine is slow at both.
        XCTAssertLessThan(numbered, named * 4 + 1)
        // In any order: the keys end up sorted.
        let mixed = JObject([("name", .null), ("5000", .null)])
        for n in 0..<2_000 { mixed[String(n * 7_919 % 2_000)] = .null }
        var sorted: [String] = (0..<2_000).map { String($0) }
        sorted += ["5000", "name"]
        XCTAssertEqual(mixed.keys, sorted)
    }

    /// "é" and "e\u{301}" are one string to Swift and two to JavaScript, and to a book.
    func testTextsAreComparedByBytes() {
        let composed = ExactString("\u{e9}"), decomposed = ExactString("e\u{301}")
        XCTAssertTrue(composed.text == decomposed.text)
        XCTAssertNotEqual(composed, decomposed)
        XCTAssertEqual(Set([composed, decomposed]).count, 2)
        XCTAssertNotEqual(Value.text(composed), Value.text(decomposed))
        // A string of another storage with the same bytes.
        let long = String(repeating: "x", count: 40) + "é"
        XCTAssertEqual(ExactString(long), ExactString(String(long.map { $0 })))
    }
    func testKeysAreOrderedAsInJavaScript() {
        let keys: [ExactString] = ["b", "10", "2", "a", "007", "4294967295", "0"], ordered = ["0", "2", "10", "b", "a", "007", "4294967295"]
        var record = Record()
        for key in keys { record.set(key, .null) }
        XCTAssertEqual(record.entries.map(\.key.text), ordered)
        XCTAssertEqual(JObject(keys.map { ($0.text, .null) }).keys, ordered)
    }
}
