import XCTest
import Foundation
@testable import ImageFlowAgentTools
import ImageFlowAgents
@testable import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing

/// `import_sources` and `rename_source` beside the user, and what they leave in the book's folder. What they answer otherwise is in Fixtures/sources.json.
final class SourceWritesTests: AgentToolsTestCase {
    private func put(_ open: Open, _ files: [String: String]) throws {
        for (path, text) in files {
            let file = open.folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
    }
    private func names(_ open: Open, _ folder: String) throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: open.folder.path + "/" + folder)) }
    private func take(_ open: Open, _ key: String, _ paths: String..., kind: AgentSourceKind = .markdown, revision: String? = nil) async throws -> Result<ImportSourcesResult, Error> {
        let now = await open.revision
        let request = ImportSourcesArguments(project: open.handle, expectedRevision: revision ?? now, idempotencyKey: key, paths: paths.map { "inbox/" + $0 }, kind: kind, accept: kind == .file ? [".gpx"] : nil)
        return try await open.call { try await $0.importSources(request, by: Self.caller) }
    }
    private func rename(_ open: Open, _ key: String, _ source: String, _ name: String) async throws -> Result<RenameSourceResult, Error> {
        let request = RenameSourceArguments(project: open.handle, expectedRevision: await open.revision, idempotencyKey: key, source: source, name: name)
        return try await open.call { try await $0.renameSource(request, by: Self.caller) }
    }
    private let texts: Set<String> = ["arrival.md", "notebook.md", "return.md"]

    func testBesideAnOpenEditorNothingIsTouched() async throws {
        let open = try await open(), number = await open.session.current.number
        try put(open, ["inbox/a.md": "A", "inbox/a.gpx": "<gpx/>"])
        let editor = WindowState.editing(OpenEditor(label: "text editor", spread: "weather"))
        // When the call begins, and after the files were prepared.
        for isLate in [false, true] {
            let say = { isLate ? open.window.say(.free, editor) : open.window.say(editor) }
            say()
            let text = try await take(open, "text", "a.md").refusal
            say()
            let file = try await rename(open, "file", "kvaenan", "Ridge").refusal
            say()
            let name = try await rename(open, "name", "arrival", "Coming in").refusal
            XCTAssertEqual([text, file, name].map { $0?.code }, Array(repeating: "EDIT_IN_PROGRESS", count: 3))
        }
        XCTAssertEqual(try names(open, "texts"), texts)
        XCTAssertEqual(try names(open, "files"), ["kvaenan.gpx"])
        let current = await open.session.current
        XCTAssertNil(current.history.undo)
        XCTAssertFalse(current.hasUnsavedEdits)
        XCTAssertGreaterThanOrEqual(current.number, number)
        // The keys are free.
        open.window.say(.free)
        let answer = try await take(open, "text", "a.md").answer
        XCTAssertEqual(answer?.replayed, false)
    }

    /// An edit of the user's between the look at the files and the agent's.
    func testWhatTheUserChangedMeanwhileLeavesNoCopies() async throws {
        let open = try await open(), queue = open.queue, session = open.session
        open.window.say(.free) { number in
            guard number == 1 else { return }
            _ = await queue.request(EditRequest(basedOn: await session.current.snapshot.revision, edit: .operations([.duplicateSpread("coast")])))
        }
        try put(open, ["inbox/b.md": "B"])
        let there = try names(open, "texts"), late = try await take(open, "late", "b.md").refusal
        XCTAssertEqual(late?.code, "REVISION_CONFLICT")
        XCTAssertEqual(try names(open, "texts"), there)
    }

    func testACancelledImportLeavesNoCopies() async throws {
        let open = try await open(), agent = open.agent
        try put(open, ["inbox/a.md": "A"])
        let asked = RulesCall<Void>(), cancelled = RulesCall<Void>()
        open.window.say(.free) { number in
            guard number == 2 else { return }
            asked.end(.success(()))
            try? await cancelled.answer()
        }
        let request = ImportSourcesArguments(project: open.handle, expectedRevision: await open.revision, idempotencyKey: "gone", paths: ["inbox/a.md"], kind: .markdown, accept: nil)
        let call = Task { try await agent.importSources(request, by: Self.caller) }
        _ = try await soon("the question") { try? await asked.answer() }
        XCTAssertEqual(try names(open, "texts").count, 4, "the copy is there already")
        call.cancel()
        cancelled.end(.success(()))
        let result = try await soon("the call") { await call.result }
        XCTAssertTrue(result.isCancelled, "\(result)")
        XCTAssertEqual(try names(open, "texts"), texts)
    }

    func testFilesThatCannotBeImported() async throws {
        let open = try await open(), before = await open.revision
        try put(open, ["inbox/bad.png": "no picture", "inbox/a.md": "A", "elsewhere.md": "E"])
        let inbox = open.folder.path + "/inbox/"
        for (name, target) in [("same.md", inbox + "a.md"), ("out.md", open.folder.path + "/elsewhere.md")] { try FileManager.default.createSymbolicLink(atPath: inbox + name, withDestinationPath: target) }
        let revision = await open.revision
        XCTAssertEqual(revision, before, "the inbox is no part of the book")
        let unread = try await take(open, "bad", "bad.png", kind: .photo).refusal
        XCTAssertEqual(unread?.code, "INVALID_IMPORT")
        XCTAssertTrue(unread?.message.contains("inbox/bad.png") == true)
        let twice = try await take(open, "twice", "a.md", "same.md").refusal, out = try await take(open, "out", "out.md").refusal, none = try await take(open, "none", "none.md").refusal
        XCTAssertEqual([twice, out, none].map { $0?.code }, ["DUPLICATE_IMPORT", "PATH_NOT_ALLOWED", "AUTHORING_FAILED"])
        XCTAssertEqual(try names(open, "texts"), texts)
    }

    /// The change is in the open book and its files are in the folder, but no save goes through until the folder can be written again.
    func testANewNameThatIsNotSavedYet() async throws {
        let open = try await open(), folder = open.folder.path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        let request = RenameSourceArguments(project: open.handle, expectedRevision: await open.revision, idempotencyKey: "text", source: "arrival", name: "Coming in")
        let pending = try await open.call { try await $0.renameSource(request, by: Self.caller) }.answer
        XCTAssertEqual(pending?.committed, .pending)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        let saved = try await open.call { try await $0.renameSource(request, by: Self.caller) }.answer
        XCTAssertEqual(saved?.committed, .bool(true))
        XCTAssertEqual(saved?.source?.path, "texts/Coming in.md")
        XCTAssertEqual(saved?.checkpointId, pending?.checkpointId)
        XCTAssertEqual(try names(open, "texts"), ["Coming in.md", "notebook.md", "return.md"])
    }

    /// One file by both names on a volume that ignores case, as those of most Macs.
    func testANameThatDiffersInItsCaseOnly() async throws {
        let open = try await open()
        let text = try await rename(open, "text", "arrival", "Arrival").answer
        XCTAssertEqual(text?.source?.path, "texts/Arrival.md")
        XCTAssertEqual(try names(open, "texts"), ["Arrival.md", "notebook.md", "return.md"])
        XCTAssertEqual(try open.file("texts/Arrival.md"), Data("A text.\n".utf8))
        let file = try await rename(open, "file", "kvaenan", "KVAENAN").answer
        XCTAssertEqual(file?.source?.path, "files/KVAENAN.gpx")
        XCTAssertEqual(try names(open, "files"), ["KVAENAN.gpx"])
        XCTAssertEqual(try open.file("files/KVAENAN.gpx"), Data("A file.\n".utf8))
        let revision = await open.revision
        XCTAssertEqual(file?.revision, revision)
        // Refused after the file got it.
        open.window.say(.free, .editing(OpenEditor(label: "crop editor")))
        let refused = try await rename(open, "back", "kvaenan", "Kvaenan").refusal
        XCTAssertEqual(refused?.code, "EDIT_IN_PROGRESS")
        XCTAssertEqual(try names(open, "files"), ["KVAENAN.gpx"])
    }

    func testAnImportIsOneStepOfUndoAndANewNameIsNone() async throws {
        let open = try await open()
        try put(open, ["inbox/a.md": "A", "inbox/b.md": "B"])
        let ids = try await take(open, "texts", "a.md", "b.md").answer?.sources?.map(\.id) ?? []
        XCTAssertEqual(ids.count, 2)
        let renamed = try await rename(open, "name", try XCTUnwrap(ids.first), "Other").answer
        XCTAssertEqual(renamed?.source?.path, "texts/\(ids[0])-Other.md")
        func listed() async -> Set<String> { Set((try? JSONParser.parse(await open.book.project))?.object?.object("texts")?.entries.map(\.key) ?? []) }
        _ = await open.queue.request(EditRequest(basedOn: await open.book.revision, edit: .undo))
        let undone = await listed()
        XCTAssertEqual(undone, ["arrival", "notebook", "return"])
        _ = await open.queue.request(EditRequest(basedOn: await open.book.revision, edit: .redo))
        let again = await listed()
        XCTAssertEqual(again, Set(["arrival", "notebook", "return"] + ids))
        try await open.queue.saveNow()
        XCTAssertEqual(try open.file("texts/\(ids[0])-Other.md"), Data("A".utf8))
    }
}
