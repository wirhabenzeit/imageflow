import XCTest
import Foundation
@testable import ImageFlowAgentTools
import ImageFlowAgents
@testable import ImageFlowBook
import ImageFlowBookCore

/// Agents and a book in a format of ImageFlow 1.1: they are told, ask the user, and pass the answer on (docs/decisions/0019-book-format-8-source-locations.md, section 5).
final class ConversionCallsTests: AgentToolsTestCase {
    private let title = #"[{"op":"set_title","title":"After"}]"#

    /// The book of the other tests as ImageFlow 1.1 has it, with a photo and a text of the user's own beside it.
    private func openLegacy() async throws -> (open: Open, before: [Data]) {
        let calls = try AgentCalls(), folder = try makeBook(calls), outside = work.appendingPathComponent("Holiday")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("Seen from the pier.\n".utf8).write(to: outside.appendingPathComponent("Pier.md"))
        var project = try XCTUnwrap(JSONSerialization.jsonObject(with: calls.project) as? [String: Any]), photos = try XCTUnwrap(JSONSerialization.jsonObject(with: calls.photos) as? [String: Any])
        project["texts"] = (project["texts"] as? [String: Any] ?? [:]).merging(["pier": ["path": outside.path + "/Pier.md", "linked": true]]) { $1 }
        photos["gone"] = ["path": outside.path + "/gone.jpg", "linked": true]
        for (name, list) in [("project.json", project), ("photos.json", photos)] { try JSONSerialization.data(withJSONObject: list, options: .sortedKeys).write(to: folder.appendingPathComponent(name)) }
        let open = try await open(folder, Declared(calls.declarations))
        try await open.session.approve([SourceGrant(key: "markdown:pier", path: outside.path + "/Pier.md", accept: nil)])
        return (open, try manifests(open))
    }
    private func manifests(_ open: Open) throws -> [Data] { try ["project.json", "photos.json"].map(open.file) }
    private func inspect(_ open: Open, _ view: InspectBookArguments.View) async throws -> AgentValue {
        try AgentValue(encoding: try await open.agent.inspect(InspectBookArguments(project: open.handle, view: view, offset: 0), by: Self.caller))
    }
    private func detail(_ refusal: AgentFailure?, _ key: String) -> Value? { refusal?.details.entries.first { $0.key.text == key }?.value.value }

    func testAnAgentIsToldAndPassesTheAnswerOn() async throws {
        let (open, before) = try await openLegacy(), format = await open.session.bookFormat
        let summary = try await inspect(open, .summary)
        XCTAssertEqual(summary["bookFormat"], .number(Double(format)))
        XCTAssertEqual([summary["editable"], summary["notEditable"]], [.bool(false), .text("CONVERSION_REQUIRED")])

        // Planned without an answer.
        let planned = try await open.apply(open.request("plan", title, dryRun: true)).get()
        XCTAssertEqual(try AgentValue(encoding: planned)["wouldConvert"], .bool(true))
        var request = try await open.request("one", title)
        let refused = try await open.apply(request).refusal
        XCTAssertEqual(refused?.code, "CONVERSION_REQUIRED")
        XCTAssertTrue(refused?.message.contains("book format \(format)") == true && refused?.message.contains("format 8") == true, refused?.message ?? "")
        XCTAssertEqual(detail(refused, "writes"), .number(8))
        XCTAssertTrue(detail(refused, "copy")?.text?.text.hasSuffix(work.path + "/Book (ImageFlow 1.1).imageflow") == true)
        XCTAssertEqual(try manifests(open), before)

        // The same call with the answer, on the revision that the agent knows.
        request.convert = .keepCopy
        let answer = try await open.apply(request).get()
        XCTAssertEqual(answer.changes?.count, 1)
        XCTAssertEqual(try JSONParser.parse(open.file("project.json")).object?["schemaVersion"]?.number, 8)
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("Book (ImageFlow 1.1).imageflow/photos.json")), before[1])
        let again = try await open.apply(request).get()
        XCTAssertTrue(again.replayed)
        for file in try manifests(open) { XCTAssertFalse(String(decoding: file, as: UTF8.self).contains(work.lastPathComponent), "A path of this Mac is in the book") }

        // Not asked for any more, and nothing to say.
        let after = try await inspect(open, .summary)
        XCTAssertEqual([after["bookFormat"], after["editable"]], [.number(8), nil])
        var next = try await open.request("two", #"[{"op":"set_title","title":"Later"}]"#)
        next.convert = .keepCopy
        _ = try await open.apply(next).get()
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.path + "/Book (ImageFlow 1.1) 2.imageflow"))
    }

    func testAnAgentCannotOverruleTheUser() async throws {
        let (open, before) = try await openLegacy()
        try await open.session.convert(.decline)
        var request = try await open.request("one", title)
        request.convert = .inPlace
        let code = try await open.apply(request).refusal?.code, rename = RenameSourceArguments(project: open.handle, expectedRevision: await open.revision, idempotencyKey: "two", source: "arrival", name: "Day", convert: .inPlace)
        let renamed = try await open.call { try await $0.renameSource(rename, by: Self.caller) }.refusal?.code
        XCTAssertEqual([code, renamed], ["CONVERSION_DECLINED", "CONVERSION_DECLINED"])
        XCTAssertEqual(try manifests(open), before)
        let summary = try await inspect(open, .summary)
        XCTAssertEqual(summary["notEditable"], .text("CONVERSION_DECLINED"))
    }

    /// Nothing is copied for an import that is refused, and an answer for another book than there is converts nothing.
    func testNothingIsDoneForACallThatIsRefused() async throws {
        let (open, before) = try await openLegacy(), texts = open.folder.path + "/texts", count = try FileManager.default.contentsOfDirectory(atPath: texts).count
        try FileManager.default.createDirectory(at: open.folder.appendingPathComponent("inbox"), withIntermediateDirectories: true)
        try Data("New.\n".utf8).write(to: open.folder.appendingPathComponent("inbox/new.md"))
        let take = ImportSourcesArguments(project: open.handle, expectedRevision: await open.revision, idempotencyKey: "one", paths: ["inbox/new.md"], kind: .markdown)
        let taken = try await open.call { try await $0.importSources(take, by: Self.caller) }
        XCTAssertEqual(taken.refusal?.code, "CONVERSION_REQUIRED")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: texts).count, count)
        var request = try await open.request("two", title)
        (request.convert, request.expectedRevision) = (.inPlace, String(repeating: "0", count: 64))
        let stale = try await open.apply(request).refusal?.code
        XCTAssertEqual(stale, "REVISION_CONFLICT")
        XCTAssertEqual(try manifests(open), before)
    }

    func testWhereALinkedSourceIsIsSaidBesideItsName() async throws {
        let (open, _) = try await openLegacy()
        for isConverted in [false, true] {
            if isConverted { try await open.session.convert(.convert) }
            let items = try await inspect(open, .sources)["items"]?.list ?? []
            func item(_ id: ExactString) -> Record? { items.compactMap(\.record).first { $0["id"]?.text == id } }
            let pier = item("pier"), gone = item("gone")
            XCTAssertEqual(pier?["locator"], .record(Record(["provider": .text("linked"), "name": .text("Pier.md")])))
            XCTAssertEqual(pier?["location"]?.record?["state"], .text("available"))
            XCTAssertTrue(pier?["location"]?.record?["path"]?.text?.text.hasSuffix(work.path + "/Holiday/Pier.md") == true)
            XCTAssertEqual(gone?["locator"]?.record?["name"], .text("gone.jpg"))
            // It was never allowed on this Mac, so nobody knows where it is once the book does not say it.
            XCTAssertEqual(gone?["location"]?.record?["state"], isConverted ? nil : .text("missing"))
            XCTAssertNil(item("arrival")?["location"])
        }
    }
}
private extension AgentValue { subscript(_ key: ExactString) -> Value? { value.record?[key] } }
