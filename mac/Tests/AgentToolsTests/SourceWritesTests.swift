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

    // MARK: Undo and a new name

    /// Where the open book lists a source, and that its file is there; nil when it lists none. On disk after a save.
    private func place(_ open: Open, _ list: String, _ id: String, _ file: StaticString = #filePath, _ line: UInt = #line) async throws -> String? {
        try await open.queue.saveNow()
        let project = try JSONParser.parse(open.file("project.json")).object
        guard let path = project?.object(list)?.string(id) else { return nil }
        XCTAssertTrue(FileManager.default.fileExists(atPath: open.folder.path + "/" + path), "\(path) is listed, and is not there", file: file, line: line)
        return path
    }
    private func step(_ open: Open, _ edit: EditRequest.Edit, _ file: StaticString = #filePath, _ line: UInt = #line) async {
        let outcome = await open.queue.request(EditRequest(basedOn: await open.book.revision, edit: edit))
        guard case .applied = outcome else { return XCTFail("\(outcome)", file: file, line: line) }
    }
    private func operations(_ text: String) throws -> EditRequest.Edit {
        .operations(try XCTUnwrap(JSONParser.parse(Data(text.utf8)).array).items.map { EditOperation(try XCTUnwrap(Value($0).record)) })
    }

    func testAnImportIsOneStepOfUndoAndANewNameIsNone() async throws {
        for (kind, list, name) in [(AgentSourceKind.markdown, "texts", "a.md"), (.file, "files", "a.gpx")] {
            let open = try await openAnew()
            try put(open, ["inbox/" + name: "A"])
            let imported = try await take(open, "import", name, kind: kind).answer, id = try XCTUnwrap(imported?.sources?.first?.id)
            let renamed = try await rename(open, "name", id, "Other").answer, path = try XCTUnwrap(renamed?.source?.path)
            XCTAssertTrue(path.contains("\(id)-Other."), path)
            await step(open, .undo)
            let undone = try await place(open, list, id)
            XCTAssertNil(undone)
            await step(open, .redo)
            let again = try await place(open, list, id)
            XCTAssertEqual(again, path)
            XCTAssertEqual(try open.file(path), Data("A".utf8))
            // Another name after that, and the same once more.
            let third = try await rename(open, "third", id, "Third").answer?.source?.path
            await step(open, .undo)
            await step(open, .redo)
            let last = try await place(open, list, id)
            XCTAssertEqual(last, third)
        }
    }

    /// The source is taken out by a step that waits in Redo while it gets its new name.
    func testARemovalOfASourceThatGotANewName() async throws {
        for (kind, list, id) in [("text", "texts", "arrival"), ("file", "files", "kvaenan")] {
            let open = try await openAnew()
            await step(open, try operations(#"[{"op":"remove_sources","kind":"\#(kind)","sources":["\#(id)"]}]"#))
            let removed = try await place(open, list, id)
            XCTAssertNil(removed)
            await step(open, .undo)
            let path = try await rename(open, "name", id, "Other").answer?.source?.path
            await step(open, .redo)
            let gone = try await place(open, list, id)
            XCTAssertNil(gone)
            await step(open, .undo)
            let back = try await place(open, list, id)
            XCTAssertEqual(back, path)
            XCTAssertNotNil(path)
        }
    }

    /// What was written after the new name goes back and forth with it, and nothing is written under the old one.
    func testATextThatIsEditedUnderItsNewName() async throws {
        let open = try await open()
        try put(open, ["inbox/a.md": "A"])
        let imported = try await take(open, "import", "a.md").answer, id = try XCTUnwrap(imported?.sources?.first?.id)
        let renamed = try await rename(open, "name", id, "Other").answer, path = try XCTUnwrap(renamed?.source?.path)
        _ = try await open.session.apply(Data(#"{"text":{"id":"\#(id)","contents":"Edited"}}"#.utf8), basedOn: await open.book.revision)
        for _ in 1...2 { await step(open, .undo) }
        await step(open, .redo)
        let first = try await place(open, "texts", id)
        XCTAssertEqual(first, path)
        XCTAssertEqual(try open.file(path), Data("A".utf8))
        await step(open, .redo)
        let second = try await place(open, "texts", id)
        XCTAssertEqual(second, path)
        XCTAssertEqual(try open.file(path), Data("Edited".utf8))
        XCTAssertEqual(try names(open, "texts").filter { $0.hasPrefix(id) }.count, 1)
    }

    /// The user took the book on disk, which has the old name, and takes that back: this step did move the file.
    func testANewNameThatWasDiscardedAndBroughtBack() async throws {
        let theirs = String(decoding: try AgentCalls().project, as: UTF8.self).replacingOccurrences(of: "\"title\":", with: "\"title\" :")
        for (list, id) in [("texts", "arrival"), ("files", "kvaenan")] {
            let open = try await openAnew(), project = open.folder.appendingPathComponent("project.json")
            let old = try JSONParser.parse(open.file("project.json")).object?.object(list)?.string(id)
            open.window.say(.free) { if $0 == 2 { try? Data(theirs.utf8).write(to: project) } }
            let pending = try await rename(open, "name", id, "Other").answer
            XCTAssertEqual(pending?.committed, .pending)
            let conflict = await open.session.current.outsideChange
            _ = try await open.session.resolve(try XCTUnwrap(conflict).id, keeping: .outside)
            let discarded = try await place(open, list, id)
            XCTAssertEqual(discarded, old)
            await step(open, .undo)
            let back = try await place(open, list, id)
            XCTAssertEqual(back, list == "texts" ? "texts/Other.md" : "files/Other.gpx")
            await step(open, .redo)
            _ = try await place(open, list, id)
        }
    }

    func testABookAsItWasOpenedHasTheNewName() async throws {
        let open = try await open(), path = try await rename(open, "name", "kvaenan", "Other").answer?.source?.path
        await step(open, try operations(#"[{"op":"remove_sources","kind":"file","sources":["kvaenan"]}]"#))
        _ = try await open.session.revert(to: .opened)
        let back = try await place(open, "files", "kvaenan")
        XCTAssertEqual(back, "files/Other.gpx")
        XCTAssertEqual(back, path)
    }

    // MARK: Another program at the same file

    /// It saves the file under the old name, which the book on disk still lists, while the agent's new name is on its way.
    func testWhatIsSavedUnderTheOldNameMeanwhileIsKept() async throws {
        let open = try await open(), folder = open.folder, old = folder.appendingPathComponent("files/kvaenan.gpx")
        open.window.say(.free) { if $0 == 2 { try? Data("Newer.\n".utf8).write(to: old) } }
        let answer = try await rename(open, "name", "kvaenan", "Other").answer
        XCTAssertEqual(answer?.source?.path, "files/Other.gpx")
        XCTAssertEqual(try open.file("files/Other.gpx"), Data("Newer.\n".utf8))
        XCTAssertEqual(try names(open, "files"), ["Other.gpx"])

        // Both were changed: neither goes.
        let new = folder.appendingPathComponent("files/Third.gpx"), other = folder.appendingPathComponent("files/Other.gpx")
        open.window.say(.free) {
            guard $0 == 2 else { return }
            try? Data("One.\n".utf8).write(to: other)
            try? Data("Two.\n".utf8).write(to: new)
        }
        _ = try await rename(open, "third", "kvaenan", "Third")
        XCTAssertEqual(try open.file("files/Third.gpx"), Data("Two.\n".utf8))
        XCTAssertEqual(try open.file("files/Other.gpx"), Data("One.\n".utf8))
    }

    /// Somebody takes the second file for a duplicate and deletes it: that of the new name, and that of the old one when the new name is refused.
    func testTheLastCopyOfARenamedFileIsNeverRemoved() async throws {
        let open = try await open(), folder = open.folder, contents = Data("A file.\n".utf8)
        open.window.say(.free) { if $0 == 2 { try? FileManager.default.removeItem(at: folder.appendingPathComponent("files/Other.gpx")) } }
        let answer = try await rename(open, "name", "kvaenan", "Other").answer
        XCTAssertEqual(answer?.committed, .bool(true))
        XCTAssertEqual(try names(open, "files"), ["Other.gpx"])
        XCTAssertEqual(try? open.file("files/Other.gpx"), contents)

        open.window.say(.free, .editing(OpenEditor(label: "crop editor"))) { if $0 == 2 { try? FileManager.default.removeItem(at: folder.appendingPathComponent("files/Other.gpx")) } }
        let refused = try await rename(open, "third", "kvaenan", "Third").refusal
        XCTAssertEqual(refused?.code, "EDIT_IN_PROGRESS")
        XCTAssertEqual(try names(open, "files"), ["Other.gpx"])
        XCTAssertEqual(try? open.file("files/Other.gpx"), contents)
    }

    /// The same for a text, which the session holds: the user is asked, and the version on disk goes where the book lists the text.
    func testATextThatWasChangedUnderItsOldNameMeanwhile() async throws {
        let open = try await open(), old = open.folder.appendingPathComponent("texts/arrival.md")
        open.window.say(.free) { if $0 == 2 { try? Data("Newer.\n".utf8).write(to: old) } }
        let pending = try await rename(open, "name", "arrival", "Other").answer
        XCTAssertEqual(pending?.committed, .pending)
        let conflict = await open.session.current.outsideChange
        _ = try await open.session.resolve(try XCTUnwrap(conflict).id, keeping: .outside)
        let path = try await place(open, "texts", "arrival")
        XCTAssertEqual(path, "texts/Other.md")
        XCTAssertEqual(try open.file("texts/Other.md"), Data("Newer.\n".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    }

    private func openAnew() async throws -> Open {
        try? FileManager.default.removeItem(at: work.appendingPathComponent("Book.imageflow"))
        return try await open()
    }
}
