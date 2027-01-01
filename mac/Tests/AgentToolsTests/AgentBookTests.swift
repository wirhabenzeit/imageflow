import XCTest
import Foundation
@testable import ImageFlowAgentTools
import ImageFlowAgents
@testable import ImageFlowBook
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowEditing

final class AgentBookTests: AgentToolsTestCase {
    private let title = #"[{"op":"set_title","title":"By an agent"}]"#

    func testAChangeIsOnDiskAndOneStepOfUndo() async throws {
        let open = try await open(), before = await open.book
        let batch = #"[{"op":"set_title","title":"One"},{"op":"duplicate_spread","spread":"coast"},{"op":"set_title","title":"Two"}]"#
        let answer = try await open.apply(open.request("batch", batch)).answer
        XCTAssertEqual(answer?.committed, .bool(true))
        XCTAssertEqual(answer?.history, AgentHistory(undo: "Agent’s batch"))
        let after = await open.session.current
        XCTAssertEqual(try open.file("project.json"), after.snapshot.project)
        XCTAssertFalse(after.hasUnsavedEdits)
        _ = await open.queue.request(EditRequest(basedOn: after.snapshot.revision, edit: .undo))
        let undone = await open.session.current
        XCTAssertEqual(undone.snapshot.contents, before.contents)
        XCTAssertEqual(undone.history, BookHistoryState(undo: nil, redo: "Agent’s batch"))
    }

    func testADryRunChangesNothing() async throws {
        let open = try await open(), before = await open.session.current, file = try open.file("project.json")
        // Not even an editor keeps it from looking.
        open.window.say(.editing(OpenEditor(label: "crop editor")))
        let answer = try await open.apply(open.request("plan", title, dryRun: true)).answer
        XCTAssertEqual(answer?.committed, .bool(false))
        XCTAssertEqual(answer?.revision, before.snapshot.listed.contents)
        XCTAssertNil(answer?.checkpointId)
        let after = await open.session.current
        XCTAssertEqual(after.number, before.number)
        XCTAssertEqual(try open.file("project.json"), file)
        let ledger = try await ledger(open)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledger.path))
    }

    // MARK: The user is editing

    private func assertUnchanged(_ open: Open, since number: Int, _ file: StaticString = #filePath, _ line: UInt = #line) async {
        let now = await open.session.current.number
        XCTAssertEqual(now, number, file: file, line: line)
    }

    func testASpreadMayBeNamedByTheStartOfItsID() async throws {
        let ids = SpreadIDs(all: ["3f0c9a71-one", "3f0c9a72-two", "coast"])
        func completed(_ operations: String) throws -> Value {
            .list(try ids.completing(XCTUnwrap(JSONParser.parse(Data(operations.utf8)).array).items.map { AgentValue(Value($0)) }).map(\.value))
        }
        func read(_ text: String) throws -> Value { Value(try JSONParser.parse(Data(text.utf8))) }
        for (given, wanted) in [
            (#"[{"op":"remove_spread","spread":"3f0c9a71"}]"#, #"[{"op":"remove_spread","spread":"3f0c9a71-one"}]"#),
            (#"[{"op":"move_spread","spread":"coast","after":"3f0c9a72"}]"#, #"[{"op":"move_spread","spread":"coast","after":"3f0c9a72-two"}]"#),
            (#"[{"op":"swap_content","from":{"spread":"3f0c9a71","box":"a"},"to":{"spread":"3f0c9a72","box":"b"}}]"#,
             #"[{"op":"swap_content","from":{"spread":"3f0c9a71-one","box":"a"},"to":{"spread":"3f0c9a72-two","box":"b"}}]"#),
        ] { XCTAssertEqual(try completed(given), try read(wanted)) }
        // Too short, of no spread, of the batch itself, or not a spread: as it was given.
        for same in [#"[{"op":"remove_spread","spread":"coas"}]"#, #"[{"op":"remove_spread","spread":"nowhere"}]"#, #"[{"op":"clear_page","spread":"$3f0c9a71","page":"left"}]"#,
                     #"[{"op":"move_list_item","scope":"document","key":"list","id":"a","after":"3f0c9a71"}]"#] { XCTAssertEqual(try completed(same), try read(same)) }
        XCTAssertThrowsError(try completed(#"[{"op":"set_title","title":"A"},{"op":"remove_spread","spread":"3f0c9a"}]"#)) { error in
            XCTAssertEqual((error as? AgentFailure)?.code, "SPREAD_NOT_FOUND")
            XCTAssertEqual((error as? AgentFailure)?.details["operationIndex"]?.value, .number(1))
        }
    }

    func testAChangeByAShortIDMindsTheEditorOfItsSpread() async throws {
        let book = try await open(), copy = #"[{"op":"duplicate_spread","spread":"coast","ref":"copy"}]"#
        let copied = try await book.apply(book.request("copy", copy)).get()
        let long = try XCTUnwrap(copied.references?["copy"])
        let remove = #"[{"op":"switch_layout","spread":"\#(long.prefix(8))","definition":"nowhere"}]"#
        book.window.say(.editing(OpenEditor(label: "text editor", spread: long)))
        guard case .failure(let held) = try await book.apply(book.request("held", remove)) else { return XCTFail("the editor is open") }
        XCTAssertEqual((held as? AgentFailure)?.code, "EDIT_IN_PROGRESS")
        book.window.say(.free)
        guard case .failure(let wrong) = try await book.apply(book.request("wrong", remove, dryRun: true)) else { return XCTFail("no such layout") }
        XCTAssertEqual((wrong as? AgentFailure)?.code, "LAYOUT_NOT_FOUND")
    }

    func testAChangeOfEverySpreadIsCountedNotListed() {
        let ids = SpreadIDs(all: (0..<20).map { ExactString("spread-\($0)") }), few = SpreadIDs(all: ["a", "b"])
        XCTAssertEqual(ids.count(ifAllIn: ids.all.map(\.text)), 20)
        XCTAssertEqual(ids.count(ifAllIn: ids.all.map(\.text) + ["a-removed-one"]), 21)
        XCTAssertNil(ids.count(ifAllIn: Array(ids.all.map(\.text).dropLast())))
        XCTAssertNil(few.count(ifAllIn: ["a", "b"]), "short enough to list")
    }

    func testWhereTheUserIsTypingNothingIsChanged() async throws {
        let open = try await open(), number = await open.session.current.number
        let editor = OpenEditor(label: "text editor", spread: "coast", page: "left", field: "caption"), clear = #"[{"op":"clear_box","spread":"coast","box":"hero"}]"#
        // Also when the user began while the edit was on its way.
        for states in [[WindowState.editing(editor)], [.free, .editing(editor)]] {
            if states.count == 1 { open.window.say(states[0]) } else { open.window.say(states[0], states[1]) }
            let refusal = try await open.apply(open.request("here", clear)).refusal
            XCTAssertEqual(refusal?.code, "EDIT_IN_PROGRESS")
            XCTAssertEqual(refusal?.message, "Finish editing in ImageFlow (text editor for caption on spread coast (left page)), then retry. No changes were made. Changes that leave that page and book-wide "
                + "settings alone (no title, format, document parameters, photo metadata, or inserting, moving or removing spreads) can be saved meanwhile.")
            XCTAssertEqual(refusal?.details["activeEditor"]?.text, #"{"label":"text editor","spread":"coast","page":"left","field":"caption"}"#)
            XCTAssertEqual(open.window.questions, states.count)
        }
        await assertUnchanged(open, since: number)
        // Once the editor is closed the same request is carried out: it left no receipt.
        open.window.say(.free)
        let title = try await open.apply(open.request("here", self.title))
        XCTAssertEqual(title.answer?.committed, .bool(true))
    }

    /// An edit of the user's that is made while the agent's waits.
    func testWhatTheUserChangedMeanwhileIsNotOverwritten() async throws {
        let open = try await open(), queue = open.queue, session = open.session
        open.window.say(.free) { number in
            guard number == 1 else { return }
            let now = await session.current.snapshot.revision
            _ = await queue.request(EditRequest(basedOn: now, edit: .operations([.duplicateSpread("coast")])))
        }
        let refusal = try await open.apply(open.request("late", title)).refusal
        XCTAssertEqual(refusal?.code, "REVISION_CONFLICT")
        XCTAssertEqual(refusal?.details["changed"]?.text, #"["project.json"]"#)
        let history = await session.current.history
        XCTAssertNotEqual(history.undo, "Agent’s late")
    }

    /// The user has an editor open and saves what it changed before the page shows the agent's change.
    func testAnAgentBesideAnOpenEditorCostsTheUserNothing() async throws {
        let open = try await open(), seen = await open.book.revision
        open.window.say(.editing(OpenEditor(label: "element editor", spread: "weather")))
        let answer = try await open.apply(open.request("beside", #"[{"op":"clear_box","spread":"coast","box":"hero"}]"#)).answer
        XCTAssertEqual(answer?.committed, .bool(true))
        let agents = await open.book
        func heading(_ spread: ExactString) -> EditRequest.Edit { .operations([.setParameter(ParameterAddress(sheet: spread, key: "heading"), to: .text("By the user"))]) }
        let user = await open.queue.request(EditRequest(basedOn: seen, edit: heading("weather"), ifStale: .applyBeside))
        guard case .applied = user else { return XCTFail("\(user)") }
        let both = await open.session.current
        XCTAssertTrue(String(decoding: both.snapshot.project, as: UTF8.self).contains("By the user"))
        _ = await open.queue.request(EditRequest(basedOn: both.snapshot.revision, edit: .undo))
        let undone = await open.book
        XCTAssertEqual(undone.project, agents.project, "the agent's change is still there")
        // What the agent changed itself is another matter, and so is a book nobody remembers.
        for (revision, spread) in [(seen, "coast"), (BookRevision(id: "long ago"), "weather")] as [(BookRevision, ExactString)] {
            let refused = await open.queue.request(EditRequest(basedOn: revision, edit: heading(spread), ifStale: .applyBeside))
            guard case .refused(let refusal) = refused else { return XCTFail("\(refused)") }
            XCTAssertEqual(refusal.code, EditRefusal.stale)
        }
    }

    // MARK: Cancelling

    func testACallCancelledBeforeTheCommitChangesNothing() async throws {
        // While it is before the queue, and right before the commit.
        for question in [1, 2] {
            let open = try await openAnew(question), number = await open.session.current.number, agent = open.agent
            let asked = FirstAnswer<Void>(), cancelled = FirstAnswer<Void>()
            open.window.say(.free) { now in
                guard now == question else { return }
                asked.end(.success(()))
                try? await cancelled.answer()
            }
            let request = try await open.request("gone", title)
            let call = Task { try await agent.apply(request, by: AgentBookTests.caller) }
            _ = try await soon("the question") { try? await asked.answer() }
            call.cancel()
            cancelled.end(.success(()))
            let result = try await soon("the call") { await call.result }
            XCTAssertTrue(result.isCancelled, "\(result)")
            await assertUnchanged(open, since: number)
            // The key is free, and the queue goes on.
            let again = try await open.apply(request).answer
            XCTAssertEqual(again?.replayed, false)
            await open.session.close()
        }
    }
    private func openAnew(_ number: Int) async throws -> Open {
        if number > 1 { try FileManager.default.removeItem(at: work.appendingPathComponent("Book.imageflow")) }
        return try await open()
    }

    func testACallCancelledAfterTheCommitIsSeenThrough() async throws {
        let open = try await open(), agent = open.agent, books = open.queue.follow()
        let first = await books.next()
        let request = try await open.request("kept", title)
        let call = Task { try await agent.apply(request, by: AgentBookTests.caller) }
        let second = try await soon("the commit") { await books.next() }
        XCTAssertNotEqual(first?.revision, second?.revision)
        call.cancel()
        _ = try await soon("the call") { await call.result }
        let again = try await open.apply(request).answer
        XCTAssertEqual(again?.replayed, true)
        XCTAssertEqual(again?.committed, .bool(true))
        XCTAssertEqual(try open.file("project.json"), second?.project)
        let list = try await agent.checkpoints(ListBookCheckpointsArguments(project: open.handle, limit: 10))
        XCTAssertEqual(list.checkpoints.map(\.label), ["Agent’s kept"])
    }

    // MARK: Trouble with the disk

    func testAChangeThatCannotBeSavedIsSaidToBePendingAndIsNotMadeTwice() async throws {
        let open = try await open(), folder = open.folder.path
        let request = try await open.request("full", title), other = #"[{"op":"set_title","title":"Another"}]"#
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        let pending = try await open.apply(request).answer
        XCTAssertEqual(pending?.state, .error)
        XCTAssertEqual(pending?.committed, .pending)
        XCTAssertNil(pending?.revision)
        XCTAssertEqual(pending?.more["error"]?.value.record?["code"]?.text, "SAVE_RECOVERY_REQUIRED")
        let next = try await open.apply(open.request("next", other)).refusal
        XCTAssertEqual(next?.code, "AUTHORING_FAILED")
        XCTAssertTrue(next?.message.hasPrefix("The book cannot be saved now, so no changes were made.") == true, next?.message ?? "")
        let number = await open.session.current.number
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        let saved = try await open.apply(request).answer
        XCTAssertEqual(saved?.state, .ready)
        XCTAssertEqual(saved?.committed, .bool(true))
        XCTAssertEqual(saved?.replayed, true)
        XCTAssertEqual(saved?.checkpointId, pending?.checkpointId)
        await assertUnchanged(open, since: number)
        let list = try await open.agent.checkpoints(ListBookCheckpointsArguments(project: open.handle, limit: 10))
        XCTAssertEqual(list.checkpoints.count, 1)
    }

    /// Another program has changed the book when the agent's change is to be saved, and the user takes that version.
    func testAChangeTheUserDiscardedWasNeverMade() async throws {
        let calls = try AgentCalls(), theirs = String(decoding: calls.project, as: UTF8.self).replacingOccurrences(of: "\"title\":", with: "\"title\" :")
        XCTAssertNotEqual(Data(theirs.utf8), calls.project)
        let open = try await open(), file = open.folder.appendingPathComponent("project.json")
        open.window.say(.free) { question in if question == 2 { try? Data(theirs.utf8).write(to: file) } }
        let request = try await open.request("lost", title), pending = try await open.apply(request).answer
        XCTAssertEqual(pending?.committed, .pending)
        // An edit of the user's goes with it.
        let user = await open.queue.request(EditRequest(basedOn: await open.book.revision, edit: .operations([.duplicateSpread("coast")])))
        guard case .applied = user else { return XCTFail("\(user)") }
        let found = await open.session.current.outsideChange
        _ = try await open.session.resolve(try XCTUnwrap(found).id, keeping: .outside)
        let again = try await open.apply(request).refusal
        XCTAssertEqual(again?.code, "REVISION_CONFLICT")
        try await open.queue.saveNow()
        let list = try await open.agent.checkpoints(ListBookCheckpointsArguments(project: open.handle, limit: 10))
        XCTAssertEqual(list.checkpoints.map(\.label), [])
        // The key is free for what the agent wants now.
        let new = try await open.apply(open.request("lost", title)).answer
        XCTAssertEqual(new?.committed, .bool(true))
        XCTAssertEqual(new?.replayed, false)
        XCTAssertTrue(String(decoding: try open.file("project.json"), as: UTF8.self).contains("By an agent"))
    }

    // MARK: Books that take no change

    func testATemplateThatDoesNotLoad() async throws {
        let open = try await open(try makeBook(AgentCalls()), NoTemplate(), patience: .milliseconds(200))
        // Nobody can say that it is at fault: it is being read.
        let late = try await open.apply(open.request("late", title)).refusal
        XCTAssertEqual(late?.code, "EDIT_IN_PROGRESS")
        let found = AgentDiagnostic(code: "template-compile-error", stage: .template, severity: .error, message: "Unexpected \"}\"\nand more")
        for (isCompileError, code) in [(true, "TEMPLATE_COMPILE_ERROR"), (false, "BOOK_CHECK_FAILED")] {
            open.window.fault = TemplateFault(isCompileError: isCompileError, [found])
            for dryRun in [true, false] {
                let refusal = try await open.apply(open.request("broken", title, dryRun: dryRun)).refusal
                XCTAssertEqual(refusal?.code, code)
                XCTAssertEqual(refusal?.message, "The book's template does not load, so nothing was planned or saved: Unexpected \"}\". Fix what check_book reports, then retry.")
                XCTAssertEqual(refusal?.details["diagnostics"]?.value.list?.count, 1)
            }
        }
    }
}
