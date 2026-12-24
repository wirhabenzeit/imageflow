import XCTest
import Foundation
@testable import ImageFlowAgentTools
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing

/// The calls that the generator made to the Electron app's service, made here, with the same answers.
final class AgentCallsTests: AgentToolsTestCase {
    /// Gives what differs in every run the names it has in the file: by the order in which it first occurs.
    private struct Names {
        private var names: [(value: String, name: String)] = []
        private static let pattern = try! NSRegularExpression(pattern: #"\d{4}-\d\d-\d\dT[\d:.]+Z|\b[0-9a-f]{64}\b|\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b|\b(?:ph|tx|fl)-[0-9a-f]{8}-[0-9a-f]{3}\b"#)

        mutating func naming(_ text: String) -> String {
            var out = "", at = text.startIndex
            for match in Self.pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let range = Range(match.range, in: text)!, found = String(text[range])
                out += text[at..<range.lowerBound]
                at = range.upperBound
                if found.contains("T") { out += "TIME"; continue }
                if let known = names.first(where: { $0.value == found }) { out += known.name; continue }
                let kind = found.count == 64 ? "h" : found.count == 15 ? "s" : "u"
                let name = kind + String(names.filter { $0.name.hasPrefix(kind) }.count + 1)
                names.append((found, name))
                out += name
            }
            return out + text[at...]
        }
        func real(_ text: String) -> String { names.reduce(text) { $0.replacingOccurrences(of: "\"\($1.name)\"", with: "\"\($1.value)\"") } }
    }

    func testCallsAreAnsweredAsElectronAnswersThem() async throws { try await replay("calls") }
    func testImportsAndNewNamesAreAnsweredAsElectronAnswersThem() async throws { try await replay("sources") }

    private func replay(_ file: String) async throws {
        let calls = try AgentCalls(file), known = Set(try XCTUnwrap(JSONParser.parse(calls.photos).object).entries.map(\.key)), folder = try makeBook(calls)
        let contract = try AgentContract(resources: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/Agents/Resources").standardizedFileURL)
        var book = try await open(folder, Declared(calls.declarations)), names = Names()
        _ = names.naming(book.handle)
        _ = await names.naming(book.revision)
        XCTAssertGreaterThan(calls.steps.count, 25)
        for step in calls.steps {
            let name = step.string("name") ?? ""
            if step["undo"] != nil {
                let answer = await book.queue.request(EditRequest(basedOn: await book.book.revision, edit: .undo))
                guard case .applied = answer else { return XCTFail("\(name): \(answer)") }
                try await book.queue.saveNow()
                continue
            }
            if let files = step.object("files") {
                for (path, bytes) in files.entries {
                    let file = folder.appendingPathComponent(path)
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try XCTUnwrap(Data(base64Encoded: bytes.string ?? "")).write(to: file)
                }
                continue
            }
            if let expected = step["sources"] {
                let sources = try Self.sources(in: folder, but: known)
                let given = try JSONParser.parse(Data(names.naming(Self.inOrder(sources, of: Value(expected))).utf8))
                XCTAssertEqual(Self.text(Value(given)), Self.text(Value(expected)), name)
                let there = try ["texts", "files"].flatMap { try FileManager.default.contentsOfDirectory(atPath: folder.path + "/" + $0) }
                XCTAssertEqual(Set(there.map { names.naming($0.precomposedStringWithCanonicalMapping) }), Set(step.array("inFolder")?.items.compactMap(\.string) ?? []), name)
                continue
            }
            if step["reopen"] != nil {
                await book.session.close()
                if let replace = step.array("replace")?.items.compactMap(\.string), replace.count == 2 {
                    let file = folder.appendingPathComponent("project.json"), text = try String(contentsOf: file, encoding: .utf8)
                    XCTAssertTrue(text.contains(replace[0]))
                    try Data(text.replacingOccurrences(of: replace[0], with: replace[1]).utf8).write(to: file)
                }
                book = try await open(folder, Declared(calls.declarations))
                XCTAssertEqual(names.naming(book.handle), step.string("handle"), name)
                continue
            }
            var arguments = Record()
            arguments.set("project", .text(ExactString(book.handle)))
            // The generator asks for the revision before each call.
            _ = await names.naming(book.revision)
            let given = names.real(String(decoding: JSONText.compact(Value(try XCTUnwrap(step["args"]))), as: UTF8.self))
            for (key, value) in try XCTUnwrap(JSONParser.parse(Data(given.utf8)).object).entries { arguments.set(ExactString(key), Value(value)) }
            let call = try contract.call(try XCTUnwrap(step.string("tool")), Value(.object(Value.record(arguments).json.object!)).json), agent = book.agent
            let answer: AgentValue = try await soon(name) {
                do {
                    switch call {
                    case .applyBookChanges(let asked): return try AgentValue(encoding: try await agent.apply(asked, by: Self.caller))
                    case .importSources(let asked): return try AgentValue(encoding: try await agent.importSources(asked, by: Self.caller))
                    case .renameSource(let asked): return try AgentValue(encoding: try await agent.renameSource(asked, by: Self.caller))
                    case .listBookCheckpoints(let asked): return try AgentValue(encoding: try await agent.checkpoints(asked))
                    default: return AgentValue(.null)
                    }
                } catch { return (error as? AgentFailure)?.result ?? AgentValue(.text(ExactString("\(error)"))) }
            }
            // Which key comes first is no part of the contract.
            let expected = Self.text(Value(try XCTUnwrap(step["result"])))
            let given2 = try JSONParser.parse(Data(names.naming(Self.inOrder(answer.value, of: Value(try XCTUnwrap(step["result"])))).utf8))
            XCTAssertEqual(Self.text(Value(given2)), expected, name)
        }
    }
    /// What a book on disk says of its sources, but for the photos it had before.
    private static func sources(in folder: URL, but known: Set<String>) throws -> Value {
        let project = try XCTUnwrap(JSONParser.parse(Data(contentsOf: folder.appendingPathComponent("project.json"))).object)
        let photos = try XCTUnwrap(JSONParser.parse(Data(contentsOf: folder.appendingPathComponent("photos.json"))).object)
        var added = Record(), all = Record()
        for (id, photo) in photos.entries where !known.contains(id) { added.set(ExactString(id), Value(photo)) }
        for list in ["texts", "files"] { all.set(ExactString(list), Value(try XCTUnwrap(project[list]))) }
        all.set("photos", .record(added))
        return .record(all)
    }
    /// The text of an answer with its fields in the order of the expected one, by which names are given.
    private static func inOrder(_ value: Value, of model: Value) -> String { String(decoding: JSONText.compact(ordered(value, model)), as: UTF8.self) }
    private static func ordered(_ value: Value, _ model: Value) -> Value {
        switch (value, model) {
        case (.record(let record), .record(let model)):
            var out = Record()
            for entry in model.entries { if let own = record[entry.key] { out.set(entry.key, ordered(own, entry.value)) } }
            for entry in record.entries where out[entry.key] == nil { out.set(entry.key, entry.value) }
            return .record(out)
        case (.list(let items), .list(let models)): return .list(items.enumerated().map { $0 < models.count ? ordered($1, models[$0]) : $1 })
        default: return value
        }
    }
    private static func text(_ value: Value) -> String { String(decoding: JSONText.compact(sorted(value)), as: UTF8.self) }
    private static func sorted(_ value: Value) -> Value {
        switch value {
        case .list(let items): return .list(items.map(sorted))
        case .record(let record):
            var out = Record()
            for entry in record.entries.sorted(by: { $0.key.text < $1.key.text }) { out.set(entry.key, sorted(entry.value)) }
            return .record(out)
        default: return value
        }
    }

    func testARequestHasTheFingerprintElectronGivesIt() throws {
        let cases = try AgentCalls().fingerprints + AgentCalls("sources").fingerprints
        XCTAssertEqual(cases.count, 5)
        for one in cases { XCTAssertEqual(RequestRecord.fingerprint(one.string("tool") ?? "apply_book_changes", Value(try XCTUnwrap(one["args"]))), one.string("fingerprint")) }
    }

    /// The limits of `checkpointLine`: Electron takes no line above 64 KiB.
    func testAnUnusuallyLargeChangeIsRecordedShortened() throws {
        func report(_ count: Int, _ length: Int) throws -> EditReport {
            let words = String(repeating: "\u{1}", count: length)
            return EditReport(try JSONSerialization.data(withJSONObject: ["messages": Array(repeating: words, count: count), "affectedSpreads": (0..<count).map { "spread-\($0)" }]))
        }
        let request = RequestRecord(.applyBookChanges, key: "k", .record(Record()), Self.caller)
        for (count, length, kept) in [(3, 400, 3), (201, 10, 200), (200, 300, 25)] {
            let line = request.saved(try report(count, length)), saved = try XCTUnwrap(JSONParser.parse(line).object)
            XCTAssertLessThanOrEqual(line.count, 62 << 10)
            XCTAssertEqual(saved.array("changes")?.items.count, kept)
            XCTAssertEqual(saved.array("changes")?.items.first?.string?.count, min(length, 300))
            XCTAssertEqual(saved["truncated"]?.bool, count > kept ? true : nil)
        }
    }
}
