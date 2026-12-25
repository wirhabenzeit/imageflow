import XCTest
import Foundation
@testable import ImageFlowBook
@testable import ImageFlowBookCore
import ImageFlowBookRules
@testable import ImageFlowEditing

final class EditQueueTests: EditingTestCase {
    private let title = EditOperation(Record(JObject([("op", .string("set_title")), ("title", .string("Another title"))])))
    private func test(_ what: String) throws -> EditOperation { EditOperation(Record(try XCTUnwrap(JSONParser.parse(Data((#"{"op":"test","# + what + "}").utf8)).object))) }
    private func operation(_ text: String) throws -> EditOperation { EditOperation(Record(try XCTUnwrap(JSONParser.parse(Data(text.utf8)).object))) }
    private func count(_ value: Double) -> EditOperation { .setParameter(ParameterAddress(sheet: "every", key: "count"), to: .number(value)) }

    private func applied(_ answer: EditAnswer) async throws -> AppliedEdit {
        let outcome = try await soon("the edit") { await answer.value }
        return try XCTUnwrap(outcome.edit, "\(outcome)")
    }

    // MARK: Order

    func testOneEditAtATimeInTheOrderTheyCame() async throws {
        let gate = Gate(), book = try await open(EditGolden("everything")) { TestRules(rules: $0, gate: gate) }, start = await book.revision
        // From one thread and without waiting, as clicks come.
        let answers = (1...4).map { n in book.queue.submit(EditRequest(basedOn: start, edit: .operations([count(Double(n))]), label: "Edit \(n)", ifStale: .apply)) }
        let undo = book.queue.submit(EditRequest(basedOn: start, edit: .undo, ifStale: .apply))
        for n in 1...4 {
            let begun = await gate.begun(n)
            XCTAssertEqual(begun, (1...n).map { "Edit \($0)" }, "the next begins when this one has ended")
            await gate.letGo()
        }
        var edits: [AppliedEdit] = []
        for answer in answers + [undo] { edits.append(try await applied(answer)) }
        XCTAssertEqual(edits.map(\.history.undo), ["Edit 1", "Edit 2", "Edit 3", "Edit 4", "Edit 3"])
        XCTAssertEqual(edits.map(\.history.redo), [nil, nil, nil, nil, "Edit 4"])
        XCTAssertEqual(edits[4].follower.project, edits[2].follower.project)
        XCTAssertEqual(Set(edits.map(\.revision)).count, 5, "also Undo leads to a new revision")
        XCTAssertEqual(edits.map(\.follower.number), Array((edits[0].follower.number..<edits[0].follower.number + 5)), "in the session's order")
        await book.session.abandon()
    }

    func testARepeatedRequestGetsTheFirstAnswer() async throws {
        let gate = Gate(), book = try await open(EditGolden("everything")) { TestRules(rules: $0, gate: gate) }, start = await book.revision
        let id = OperationID()
        func send(_ value: Double) -> EditAnswer { book.queue.submit(EditRequest(operationID: id, basedOn: start, edit: .operations([count(value)]))) }
        let first = send(1)
        _ = await gate.begun(1)
        // While the first is carried out, and after it.
        let second = send(1)
        await gate.letGo()
        let answers = [await first.value, await second.value, await send(1).value].compactMap(\.edit?.revision)
        let now = await book.session.current
        XCTAssertEqual(answers, Array(repeating: now.snapshot.revision, count: 3))
        // It was one step. (A second one would wait at the gate for ever.)
        _ = await book.ask(.undo)
        let history = await book.session.current.history
        XCTAssertFalse(history.canUndo)
        let again = await send(1).value.edit?.revision
        XCTAssertEqual(again, answers.first, "still the first answer, though it was taken back")
        await book.session.abandon()
    }

    func testARepeatedUndoTakesBackOneStep() async throws {
        let book = try await open(EditGolden("everything"))
        for n in 1...3 { _ = await book.ask(count(Double(n)), label: "Edit \(n)") }
        let undo = EditRequest(basedOn: await book.revision, edit: .undo)
        for _ in 0..<3 {
            let history = await book.queue.request(undo).edit?.history
            XCTAssertEqual(history, BookHistoryState(undo: "Edit 2", redo: "Edit 3"))
        }
        let history = await book.session.current.history
        XCTAssertEqual(history.undo, "Edit 2")
        await book.session.abandon()
    }

    /// A page that counts its requests from 1 again after it was loaded anew.
    func testAnIDThatWasUsedForAnotherEdit() async throws {
        let book = try await open(EditGolden("everything")), id = OperationID("1"), start = await book.revision
        let first = EditRequest(operationID: id, basedOn: start, edit: .operations([count(8)]))
        _ = await book.queue.request(first)
        let now = await book.revision
        for other in [EditRequest(operationID: id, basedOn: start, edit: .operations([title])), EditRequest(operationID: id, basedOn: start, edit: .undo),
                      EditRequest(operationID: id, basedOn: now, edit: .operations([count(8)]))] {
            let refusal = await book.queue.request(other).refusal
            XCTAssertEqual(refusal?.code, EditRefusal.reused)
            XCTAssertEqual(refusal?.message, "ImageFlow could not carry out this change. The book was not changed.")
        }
        let same = await book.queue.request(first).edit?.revision, after = await book.revision
        XCTAssertEqual([same, after], [now, now])
        await book.session.abandon()
    }

    /// A button that is pressed twice, and one of a window that does not show the first spread yet.
    func testABookIsStartedOnce() async throws {
        let book = try await open(EditGolden("starter"))
        let nothing = try await book.queue.firstSpreads()
        XCTAssertNil(nothing, "it has spreads")
        let ids = try XCTUnwrap(JSONParser.parse(book.file("project.json")).object?.array("spreads")?.items.compactMap { $0.object?.string("id") })
        let before = await book.revision
        let gone = await book.ask(.operations(ids.map { .removeSpread(ExactString($0)) }), label: "All gone").edit
        XCTAssertNotNil(gone)
        let first = try await book.queue.firstSpreads(), choice = try XCTUnwrap(first?.layouts.first)
        // The book it is based on had spreads: what counts is the one there is now.
        func start() -> EditAnswer { book.queue.submit(EditRequest(basedOn: before, edit: .operations([choice.operation]), label: "Added " + choice.label, ifStale: .applyIfEmpty)) }
        let answers = [start(), start()]
        let edit = try await applied(answers[0]), refusal = await answers[1].value.refusal
        XCTAssertEqual(edit.history.undo, "Added " + choice.label)
        XCTAssertEqual(refusal?.code, EditRefusal.changed)
        XCTAssertEqual(refusal?.message, "This book has spreads by now. The change was not made.")
        await book.session.abandon()
    }

    /// The list of sheets is of the book that an edit has just made, before anybody has saved or drawn it.
    func testTheSheetsAreOfTheNewestBook() async throws {
        let book = try await open(EditGolden("starter"))
        let before = try await book.queue.sheets()
        let gone = try XCTUnwrap(before.list.rows.last { $0.id != ".cover" }?.id)
        let removed = await book.ask(.operations([.removeSpread(gone)]), label: "Gone").edit
        let edit = try XCTUnwrap(removed)
        let after = try await book.queue.sheets()
        let ids = before.list.rows.map(\.id)
        XCTAssertEqual(after.list.rows.map(\.id), ids.filter { $0 != gone })
        XCTAssertEqual(after.revision, edit.revision)
        XCTAssertGreaterThan(after.number, before.number)
        XCTAssertEqual(after.list.spreadCount, before.list.spreadCount - 1)
        await book.session.abandon()
    }

    /// Who stops waiting for an answer takes it from nobody else, and does not stop the edit.
    /// Electron's editor writes the file itself; here it is an edit like the others.
    func testTheContentsOfAText() async throws {
        let book = try await open(EditGolden("everything")), before = await book.session.current.snapshot
        let texts = try await book.queue.rules.loaded(before).textFiles
        let text = try XCTUnwrap(texts.first { $0.value == "texts/arrival.md" }?.key)
        func write(_ contents: ExactString, _ id: ExactString, on revision: BookRevision, label: String? = nil) async -> EditOutcome {
            await book.queue.request(EditRequest(basedOn: revision, edit: .text(id, contents: contents), label: label))
        }
        let contents: ExactString = "# Ankunft\n\n„Grüße“ \\ \"x\" 🧳\n"
        let written = await write(contents, text, on: before.revision).edit
        let edit = try XCTUnwrap(written)
        XCTAssertEqual(edit.history.undo, "Text edited")
        XCTAssertTrue(edit.follower.needsReload)
        try await book.queue.saveNow()
        let read = { try Data(contentsOf: book.folder.appendingPathComponent("texts/arrival.md")) }
        XCTAssertEqual(try read(), Data(contents.text.utf8))
        let now = await book.session.current.snapshot
        XCTAssertEqual([now.project, now.photos], [before.project, before.photos])

        guard case .unchanged = await write(contents, text, on: edit.revision) else { return XCTFail("the text is that way already") }
        let stale = await write("Late.\n", text, on: before.revision)
        guard case .refused(let refusal) = stale else { return XCTFail("\(stale)") }
        XCTAssertEqual(refusal.code, EditRefusal.stale)
        guard case .refused(let unknown) = await write("x", "nowhere", on: edit.revision) else { return XCTFail("written") }
        XCTAssertEqual(unknown.code, "SOURCE_NOT_FOUND")
        guard case .refused = await write(ExactString(String(repeating: "x", count: 5 << 20 + 1)), text, on: edit.revision) else { return XCTFail("too large") }

        _ = await book.ask(.undo)
        try await book.queue.saveNow()
        XCTAssertEqual(try read(), before.documents["texts/arrival.md"])
        _ = await book.ask(.redo)
        let again = await book.session.current.snapshot
        XCTAssertEqual(again.documents["texts/arrival.md"], Data(contents.text.utf8))
        await book.session.abandon()
    }

    func testASenderThatGivesUp() async throws {
        let gate = Gate(), book = try await open(EditGolden("everything")) { TestRules(rules: $0, gate: gate) }
        let request = EditRequest(basedOn: await book.revision, edit: .operations([count(8)]))
        let one = Task { await book.queue.request(request) }, other = book.queue.submit(request)
        _ = await gate.begun(1)
        one.cancel()
        await gate.letGo()
        let edit = try await applied(other), again = await book.queue.request(request).edit?.revision
        XCTAssertEqual(again, edit.revision)
        await book.session.abandon()
    }

    /// Old answers go, with the files in them; the requests are still not carried out again.
    func testAnAnswerThatWasGivenUp() async throws {
        let book = try await open(EditGolden("everything"), maximumAnswers: 2), first = EditRequest(basedOn: await book.revision, edit: .operations([count(1)]))
        _ = await book.queue.request(first)
        for n in 2...4 { _ = await book.ask(count(Double(n))) }
        let before = await book.revision
        let refusal = await book.queue.request(first).refusal, after = await book.revision
        XCTAssertEqual(refusal?.code, EditRefusal.answered)
        XCTAssertEqual(before, after)
        await book.session.abandon()
    }

    // MARK: Older books

    func testAnEditThatWasChosenAgainstAnOlderBook() async throws {
        let book = try await open(EditGolden("everything")), start = await book.revision
        _ = await book.ask(title)
        let now = await book.revision
        let refused = await book.queue.request(EditRequest(basedOn: start, edit: .operations([count(1)])))
        XCTAssertEqual(refused.refusal?.code, EditRefusal.stale)
        XCTAssertEqual(refused.refusal?.message, "The book changed. Try again using the current book.")
        let undo = await book.queue.request(EditRequest(basedOn: start, edit: .undo))
        XCTAssertEqual(undo.refusal?.code, EditRefusal.stale)
        let unchanged = await book.revision
        XCTAssertEqual(unchanged, now)

        let applied = await book.queue.request(EditRequest(basedOn: start, edit: .operations([count(1)]), ifStale: .apply))
        let project = try JSONParser.parse(try XCTUnwrap(applied.edit).follower.project).object
        XCTAssertEqual(project?.string("title"), "Another title", "it is an edit of the book as it is now")
        let current = await book.queue.request(EditRequest(basedOn: try XCTUnwrap(applied.edit).revision, edit: .operations([count(2)]), ifStale: .refuse))
        XCTAssertNotNil(current.edit)
        await book.session.abandon()
    }

    /// A control names a box, and means the photo it showed there.
    func testAnEditThatIsMeantForAPhotoInItsBox() async throws {
        typealias Expectation = EditRequest.Expectation
        let book = try await open(EditGolden("everything")), start = await book.revision
        func ratio(_ value: Double, _ sheet: ExactString = "every", _ page: PageSide? = nil, layout: ExactString = "everything", photo: ExactString?) async -> EditOutcome {
            let address = ParameterAddress(sheet: sheet, page: page, owner: .box("hero"), key: "ratio")
            return await book.queue.request(EditRequest(basedOn: start, edit: .operations([.setParameter(address, to: .number(value))]),
                                                        ifStale: .applyIf(Expectation(sheet: sheet, page: page, layout: layout, box: .init("hero", photo: photo)))))
        }
        _ = await book.ask(title)
        let met = await ratio(0.5, photo: "segla")
        XCTAssertNotNil(met.edit, "another edit has nothing to do with it: \(met)")
        let again = await ratio(0.75, photo: "segla")
        XCTAssertNotNil(again.edit, "nor has an earlier one of the same control: \(again)")

        let other = await book.ask(try operation(#"{"op":"assign_source","kind":"photo","spread":"every","box":"hero","source":"peaks"}"#))
        XCTAssertNotNil(other.edit, "\(other)")
        let now = await book.revision
        for (what, outcome) in [("another photo", await ratio(0.25, photo: "segla")), ("no photo", await ratio(0.25, photo: nil)),
                                ("another layout", await ratio(0.25, layout: "photo", photo: "peaks")), ("a page of a sheet that has none", await ratio(0.25, .init("every"), .left, photo: "peaks")),
                                ("a sheet that is gone", await ratio(0.25, "gone", photo: "peaks"))] {
            XCTAssertEqual(outcome.refusal?.code, EditRefusal.changed, "\(what): \(outcome)")
        }
        let unchanged = await book.revision
        XCTAssertEqual(unchanged, now)
        let shown = await ratio(0.25, photo: "peaks")
        XCTAssertNotNil(shown.edit, "\(shown)")
        await book.session.abandon()
    }

    /// The photo is replaced after the queue has looked, and before the session carries the edit out.
    func testAPhotoThatIsReplacedWhileTheEditWaits() async throws {
        let gate = Gate(), book = try await open(EditGolden("everything")) { TestRules(rules: $0, gate: gate) }, start = await book.revision
        let other = Task { try await book.session.apply(Data(#"{"operations":[{"op":"assign_source","kind":"photo","spread":"every","box":"hero","source":"peaks"}],"label":"other"}"#.utf8), basedOn: start) }
        _ = await gate.begun(1)
        let edit = book.queue.submit(EditRequest(basedOn: start, edit: .operations([.setParameter(ParameterAddress(sheet: "every", owner: .box("hero"), key: "ratio"), to: .number(0.5))]),
                                                 ifStale: .applyIf(.init(sheet: "every", layout: "everything", box: .init("hero", photo: "segla")))))
        let session = book.session
        try await soon("the edit's wait for its turn") { while await session.waiting.edits == 0 { await Task.yield() } }
        await gate.letGo()
        _ = try await other.value
        let outcome = try await soon("the edit") { await edit.value }
        XCTAssertEqual(outcome.refusal?.code, EditRefusal.changed, "\(outcome)")
        await book.session.abandon()
    }

    /// The session refuses an edit computed for a book that has moved on; the queue then asks again with the new one.
    func testAnotherChangeWhileAnEditWaits() async throws {
        let gate = Gate(), book = try await open(EditGolden("everything")) { TestRules(rules: $0, gate: gate) }, start = await book.revision
        // Not through the queue, which the queue's edit has to wait for.
        let other = Task { try await book.session.apply(Data(#"{"operations":[{"op":"set_title","title":"By another way"}],"label":"other"}"#.utf8), basedOn: start) }
        _ = await gate.begun(1)
        let edit = book.queue.submit(EditRequest(basedOn: start, edit: .operations([count(1)]), label: "queue", ifStale: .apply))
        await gate.letGo()
        _ = try await other.value
        let begun = await gate.begun(2)
        XCTAssertEqual(begun, ["other", "queue"])
        await gate.letGo()
        let project = try await JSONParser.parse(applied(edit).follower.project).object
        XCTAssertEqual(project?.string("title"), "By another way")
        await book.session.abandon()
    }

    /// The undo waits in the session behind another writer's edit, which it was not meant for.
    func testAnUndoThatWaitsBehindAnotherEdit() async throws {
        for edit in [EditRequest.Edit.undo, .redo] {
            let gate = Gate(), book = try await open(EditGolden("everything")) { TestRules(rules: $0, gate: gate) }
            let first = book.queue.submit(EditRequest(basedOn: await book.revision, edit: .operations([count(1)])))
            _ = await gate.begun(1)
            await gate.letGo()
            _ = try await applied(first)
            if edit == .redo { _ = await book.ask(.undo) }
            let start = await book.revision, session = book.session
            let other = Task { try await session.apply(Data(#"{"operations":[{"op":"set_title","title":"By another way"}],"label":"other"}"#.utf8), basedOn: start) }
            _ = await gate.begun(2)
            let step = book.queue.submit(EditRequest(basedOn: start, edit: edit, ifStale: .refuse))
            try await soon("the step's wait for its turn") { while await session.waiting.edits == 0 { await Task.yield() } }
            await gate.letGo()
            _ = try await other.value
            let outcome = try await soon("the step") { await step.value }, project = await session.current.snapshot.project
            XCTAssertEqual(outcome.refusal?.code, EditRefusal.stale, "\(edit): \(outcome)")
            XCTAssertEqual(try title(project), "By another way")
            await session.abandon()
        }
    }

    // MARK: Refusals

    func testRefusalsAreForTheUserAndChangeNothing() async throws {
        let book = try await open(EditGolden("everything")) { TestRules(rules: $0) }, before = await book.session.current
        let general = "ImageFlow could not carry out this change. The book was not changed."
        let refused: [(EditOperation, String, String)] = [
            (.moveSpread("nowhere", after: nil), "SPREAD_NOT_FOUND", "Spread nowhere does not exist."),
            (.switchLayout("every", to: "no-such-layout"), "LAYOUT_NOT_FOUND", ""),
            (EditOperation(Record()), "INVALID_OPERATION", general),
            (try test(#""fail":true"#), EditRefusal.failed, general),
        ]
        for (operation, code, message) in refused {
            let refusal = await book.ask(operation, count(9)).refusal
            XCTAssertEqual(refusal?.code, code)
            if message.isEmpty { XCTAssertFalse(refusal?.message.isEmpty ?? true) } else { XCTAssertEqual(refusal?.message, message) }
        }
        let after = await book.session.current
        XCTAssertEqual(after.snapshot.revision, before.snapshot.revision)
        XCTAssertEqual(after.history, before.history)
        // The queue goes on.
        let next = await book.ask(count(9))
        XCTAssertNotNil(next.edit)
        try await book.queue.saveNow()
        await book.session.close()
        let closed = await book.ask(count(1)).refusal
        XCTAssertEqual(closed?.code, EditRefusal.closed)
        XCTAssertEqual(closed?.message, "The book is closed.")
        do { try await book.queue.saveNow(); XCTFail("a closed book was saved") } catch { XCTAssertEqual(error as? BookError, .closed) }
    }

    func testWhatChangesNothing() async throws {
        let book = try await open(EditGolden("everything")), start = await book.revision
        for edit in [EditRequest.Edit.undo, .redo, .operations([count(5)])] {
            guard case .unchanged(let revision, let history, _) = await book.ask(edit) else { XCTFail("\(edit)"); continue }
            XCTAssertEqual(revision, start)
            XCTAssertEqual(history, BookHistoryState(undo: nil, redo: nil))
            XCTAssertFalse(history.canUndo || history.canRedo)
        }
        await book.session.close()
    }

    // MARK: What is passed on

    /// The follower gets, before the save, the bytes that the save writes; and the ids are ones it can draw under.
    func testTheFollowerGetsWhatIsSaved() async throws {
        for name in ["everything", "starter"] {
            let book = try await open(EditGolden(name))
            let spreads = try JSONParser.parse(book.file("project.json")).object?.array("spreads")?.items.compactMap { $0.object?.string("id") } ?? []
            let edits: [EditRequest.Edit] = [
                .operations([.setParameter(ParameterAddress(sheet: nil, key: "showPageNumbers"), to: .bool(false))]), .operations([.moveSpread(ExactString(spreads[3]), after: ExactString(spreads[4]))]),
                .operations([title]), .undo, .undo, .redo]
            for edit in edits {
                let outcome = await book.ask(edit), edit = try XCTUnwrap(outcome.edit, "\(name), \(edit): \(outcome)")
                XCTAssertNotNil(RenderID(edit.revision.id), "the service takes it")
                let result = try await book.queue.saveNow()
                XCTAssertEqual(result.revision, edit.revision)
                XCTAssertEqual(edit.follower.project, try book.file("project.json"))
                XCTAssertEqual(edit.follower.photos, try book.file("photos.json"))
            }
            await book.session.close()
        }
    }

    /// An export asks for a save right after an edit that has not even begun.
    func testSavingNowIncludesTheEditsBefore() async throws {
        let gate = Gate(), book = try await open(EditGolden("everything")) { TestRules(rules: $0, gate: gate) }, start = await book.revision
        let edits = [1.0, 2].map { book.queue.submit(EditRequest(basedOn: start, edit: .operations([count($0)]), ifStale: .apply)) }
        async let saving = book.queue.saveNow()
        for n in 1...2 {
            _ = await gate.begun(n)
            await gate.letGo()
        }
        let saved = try await saving, last = try await applied(edits[1])
        XCTAssertEqual(saved.revision, last.revision)
        XCTAssertEqual(try book.file("project.json"), last.follower.project)
        await book.session.close()
    }

    func testWhenTheServiceHasToReadTheFolder() async throws {
        let golden = try EditGolden("everything"), book = try await open(golden) { TestRules(rules: $0) }
        let photo = try XCTUnwrap(JSONParser.parse(golden.photos).object?.keys.first)
        func check(_ operation: EditOperation, _ wanted: Bool, undo: Bool, redo: Bool, _ what: String) async throws {
            for (edit, wanted) in [(EditRequest.Edit.operations([operation]), wanted), (.undo, undo), (.redo, redo), (.undo, undo)] {
                let outcome = await book.ask(edit)
                let applied = try XCTUnwrap(outcome.edit, "\(what): \(outcome)")
                XCTAssertEqual(applied.follower.needsReload, wanted, "\(what), \(edit)")
            }
        }
        try await check(.moveSpread("every", after: "pages"), false, undo: false, redo: false, "a move")
        try await check(count(7), false, undo: false, redo: false, "a parameter")
        try await check(.setParameter(ParameterAddress(sheet: nil, key: "count"), to: .number(3)), false, undo: false, redo: false, "a parameter of the document")
        try await check(.switchLayout("every", to: "panorama"), false, undo: false, redo: false, "a layout")
        try await check(title, false, undo: false, redo: false, "the title")
        try await check(operation(#"{"op":"select_format","format":"landscape"}"#), false, undo: false, redo: false, "the format")
        try await check(operation(#"{"op":"set_photo_metadata","photo":"\#(photo)","values":{"title":"New"}}"#), false, undo: false, redo: false, "the title of a photo")
        try await check(operation(#"{"op":"remove_sources","kind":"photo","sources":["\#(photo)"]}"#), false, undo: true, redo: false, "a photo that goes")
        try await check(operation(#"{"op":"remove_sources","kind":"text","sources":["arrival"]}"#), false, undo: true, redo: false, "a text that goes")
        try await check(test(#""text":{"path":"texts/arrival.md","content":"Another text.\n"}"#), true, undo: true, redo: true, "a text's content")
        try await check(test(#""photos":{"\#(photo).path":"photos/elsewhere.jpg"}"#), true, undo: true, redo: true, "where a photo is")
        try await check(test(#""project":{"texts.more":"texts/more.md"},"text":{"path":"texts/more.md","content":"More.\n"}"#), true, undo: true, redo: true, "a new text")
        try await check(test(#""project":{"template.version":"99.0.0"}"#), true, undo: true, redo: true, "the template")
        // An import that is undone leaves the photo listed, so then nothing changes.
        let added = await book.ask(try test(#""photos":{"added.path":"photos/added.jpg"}"#))
        XCTAssertEqual(added.edit?.follower.needsReload, true, "a new photo")
        let current = await book.queue.current()
        XCTAssertTrue(current.needsReload)
        XCTAssertEqual(current.revision, added.edit?.revision)
        await book.session.abandon()
    }

    // MARK: Beside another change

    private func heading(_ spread: ExactString, _ text: ExactString) -> EditOperation { .setParameter(ParameterAddress(sheet: spread, key: "heading"), to: .text(text)) }
    /// What the user does in the book from before `other`: `code` is why it is refused, nil if it is carried out.
    private func beside(_ first: [EditOperation], _ other: EditOperation, _ users: [EditOperation], _ code: String?, _ what: String, _ line: UInt = #line) async throws {
        let book = try await open(EditGolden("everything"))
        for operation in first {
            let outcome = await book.ask(operation)
            XCTAssertNil(outcome.refusal, "\(what)", line: line)
        }
        // Each is an edit that the book takes when nothing came between.
        let control = await book.ask(.operations(users))
        XCTAssertNil(control.refusal, "\(what)", line: line)
        if control.edit != nil { _ = await book.ask(.undo) }
        let start = await book.revision
        let others = await book.ask(other)
        XCTAssertNotNil(others.edit, "\(what): \(others)", line: line)
        let before = await book.session.current.snapshot.project
        let outcome = await book.queue.request(EditRequest(basedOn: start, edit: .operations(users), ifStale: .applyBeside))
        XCTAssertEqual(outcome.refusal?.code, code, "\(what): \(outcome)", line: line)
        let after = await book.session.current.snapshot.project
        XCTAssertEqual(after == before, code != nil, what, line: line)
        await book.session.abandon()
    }

    /// In the book the user saw it changes nothing there, in the one of now it would.
    func testAnEditThatRepeatsWhatItSawDoesNotTakeBackANewerValue() async throws {
        let stale = EditRefusal.stale, agents = heading("coast", "By the agent"), clear = try operation(#"{"op":"clear_box","spread":"coast","box":"hero"}"#)
        let first = [heading("coast", "The coast")], same = heading("coast", "The coast"), more = count(7)
        try await beside(first, agents, [same, more], stale, "one that says the old value beside another")
        try await beside(first, agents, [same], stale, "one that only says the old value")
        let photo = try XCTUnwrap(JSONParser.parse(EditGolden("everything").photos).object?.keys.first)
        try await beside([clear], .placePhoto(ExactString(photo), in: "hero", of: "coast", page: nil), [clear], stale, "a box that was empty")
        try await beside(first, agents, [count(7)], nil, "another sheet")
    }

    func testNothingGoesInAcrossAnotherFormatOrTemplate() async throws {
        let stale = EditRefusal.stale, format = EditOperation.selectFormat("landscape"), jacket = EditOperation.selectFormat("blurbJacket"), square = EditOperation.selectFormat("square")
        let photo = try XCTUnwrap(JSONParser.parse(EditGolden("everything").photos).object?.keys.first)
        let crop = try operation(#"{"op":"set_crop","spread":"coast","box":"hero","centerX":0.25,"centerY":0.5,"zoom":1.5}"#)
        let cover = try operation(#"{"op":"set_crop","cover":true,"box":"hero","centerX":0.25,"centerY":0.5,"zoom":1.5}"#)
        let place = EditOperation.placePhoto(ExactString(photo), in: "hero", of: coverID, page: nil), onCoast = EditOperation.placePhoto(ExactString(photo), in: "hero", of: "coast", page: nil)
        try await beside([onCoast], format, [crop], stale, "a crop on a spread")
        try await beside([jacket, place], square, [cover], stale, "a crop on the jacket")
        try await beside([], format, [title], stale, "the title")
        try await beside([], heading("coast", "By the agent"), [format], stale, "a format, after another sheet changed")
        // Without them the crop is fine.
        try await beside([onCoast], count(6), [crop], nil, "a crop beside another sheet")
        try await beside([jacket, place], count(6), [cover], nil, "a crop on the jacket beside a sheet")
    }

    func testNothingGoesInAcrossOtherTemplateFiles() async throws {
        for changesTemplate in [false, true] {
            let book = try await open(EditGolden("everything"))
            _ = await book.ask(heading("coast", "One"))
            let seen = await book.revision
            if changesTemplate {
                try Data("export default { changed: true };\n".utf8).write(to: book.folder.appendingPathComponent("template/index.tsx"))
                await book.session.checkOutside()
            }
            _ = await book.ask(heading("coast", "By the agent"))
            let outcome = await book.queue.request(EditRequest(basedOn: seen, edit: .operations([count(7)]), ifStale: .applyBeside))
            XCTAssertEqual(outcome.refusal?.code, changesTemplate ? EditRefusal.stale : nil, "\(outcome)")
            await book.session.abandon()
        }
    }

    // MARK: The follower

    private func title(_ project: Data) throws -> String? { try JSONParser.parse(project).object?.string("title") }
    private func setTitle(_ title: String) throws -> EditOperation { try operation(#"{"op":"set_title","title":"\#(title)"}"#) }
    private func writeTitle(_ title: String, _ book: Open) throws {
        let project = try XCTUnwrap(JSONParser.parse(book.file("project.json")).object)
        project["title"] = .string(title)
        try Data(JSONText.file(project)).write(to: book.folder.appendingPathComponent("project.json"))
    }

    /// Whoever follows the photos says how they are: another file at the place of one is no reason to read the book again.
    func testAnotherPhotoFileNeedsNoReload() async throws {
        let book = try await open(EditGolden("everything")), follower = book.queue.follow(), first = try await follower.book()
        try FileManager.default.createDirectory(at: book.folder.appendingPathComponent("photos"), withIntermediateDirectories: true)
        try Data("another".utf8).write(to: book.folder.appendingPathComponent("photos/new.jpg"))
        await book.session.checkOutside()
        let photo = try await follower.book()
        XCTAssertGreaterThan(photo.number, first.number)
        XCTAssertFalse(photo.needsReload)
        try FileManager.default.createDirectory(at: book.folder.appendingPathComponent("files"), withIntermediateDirectories: true)
        try Data("another".utf8).write(to: book.folder.appendingPathComponent("files/new.csv"))
        await book.session.checkOutside()
        let file = try await follower.book()
        XCTAssertTrue(file.needsReload)
    }

    /// An edit nobody has fetched yet, then another program's change: the follower ends with the latter, as the session does.
    func testTheFollowerEndsWithTheLatestBookWhoeverChangedIt() async throws {
        let book = try await open(EditGolden("everything")), follower = book.queue.follow(), first = try await follower.book()
        XCTAssertTrue(first.needsReload)
        let mine = try await applied(book.queue.submit(EditRequest(basedOn: first.revision, edit: .operations([setTitle("Mine")]), ifStale: .apply))).follower
        try await book.queue.saveNow()
        try writeTitle("Theirs", book)
        await book.session.checkOutside()
        let now = await book.queue.current(), sent = try await follower.book()
        XCTAssertEqual(try title(sent.project), "Theirs")
        XCTAssertEqual([sent.revision.id, String(sent.number)], [now.revision.id, String(now.number)])
        XCTAssertLessThan(first.number, mine.number)
        XCTAssertLessThan(mine.number, now.number, "whoever has the book of the session leaves out the edit before it")

        try Data("Their text.\n".utf8).write(to: book.folder.appendingPathComponent("texts/arrival.md"))
        await book.session.checkOutside()
        let text = try await follower.book()
        XCTAssertGreaterThan(text.number, sent.number)
        XCTAssertTrue(text.needsReload)

        // What changes the book besides, each without an edit of the queue.
        var last = text
        func check(_ expected: String, _ what: String) async throws {
            let book = try await follower.book()
            XCTAssertEqual(try title(book.project), expected, what)
            XCTAssertGreaterThan(book.number, last.number, what)
            last = book
        }
        _ = await book.ask(try setTitle("Unsaved"))
        try await check("Unsaved", "an edit")
        try writeTitle("Theirs again", book)
        await book.session.checkOutside()
        let state = await book.session.current
        _ = try await book.session.resolve(try XCTUnwrap(state.outsideChange).id, keeping: .outside)
        try await check("Theirs again", "a decided conflict")
        _ = try await book.session.revert(to: .opened)
        try await check(XCTUnwrap(title(first.project)), "the book as it was opened")
        await book.session.abandon()
    }

    /// The service was started again: whoever fed the old one was cancelled.
    func testAListenerComesAndGoes() async throws {
        let book = try await open(EditGolden("everything")), follower = book.queue.follow(), first = try await follower.book()
        for n in 1...3 {
            let listening = Task { await follower.next() }, session = book.session
            try await soon("the listener's wait") { while await session.waitingElsewhere.updates == 0 { await Task.yield() } }
            listening.cancel()
            let none = try await soon("a cancelled wait") { await listening.value }
            XCTAssertNil(none)
            let edit = await book.ask(try setTitle("Edit \(n)")), new = book.queue.follow(), start = try await new.book()
            XCTAssertEqual(start.revision, edit.edit?.revision)
            XCTAssertTrue(start.needsReload, "a new listener knows nothing")
            let next = try await follower.book()
            XCTAssertEqual(next.revision, edit.edit?.revision, "the old one goes on")
            XCTAssertFalse(next.needsReload)
            let second = await book.ask(try setTitle("Next \(n)")), sent = try await new.book()
            XCTAssertEqual(sent.revision, second.edit?.revision)
            XCTAssertFalse(sent.needsReload)
            _ = try await follower.book()
        }
        // One that waits is told, and then sent away when the book closes.
        let waiting = Task { await follower.next() }, edit = await book.ask(title), told = try await soon("the wait") { await waiting.value }
        XCTAssertEqual(told?.revision, edit.edit?.revision)
        XCTAssertGreaterThan(told?.number ?? 0, first.number)
        let last = Task { await follower.next() }
        await book.session.abandon()
        let end = try await soon("the last wait") { await last.value }, late = try await soon("a late listener") { await book.queue.follow().next() }
        XCTAssertNil(end)
        XCTAssertNil(late)
    }

    /// Only the latest book is kept for a listener that is behind, with the reload that one before it needed.
    func testAListenerThatIsBehind() async throws {
        let book = try await open(EditGolden("everything")) { TestRules(rules: $0) }, follower = book.queue.follow()
        _ = try await follower.book()
        func text(_ content: String) throws -> EditOperation { try test(#""text":{"path":"texts/arrival.md","content":"\#(content)\n"}"#) }
        func check(_ edits: [EditOperation], needsReload: Bool, _ what: String) async throws {
            var last: AppliedEdit?
            for edit in edits { last = try await applied(book.queue.submit(EditRequest(basedOn: book.revision, edit: .operations([edit]), ifStale: .apply))) }
            let sent = try await follower.book()
            XCTAssertEqual(sent.revision, last?.revision, what)
            XCTAssertEqual(sent.project, last?.follower.project, what)
            XCTAssertEqual(sent.needsReload, needsReload, what)
        }
        try await check([count(1), count(2), title], needsReload: false, "three edits")
        try await check([text("Another text."), count(3)], needsReload: true, "a text, and then something else")
        try await check([text("For a moment."), text("Another text.")], needsReload: true, "a text and back: the service may have read it in between")
        try await check([count(4)], needsReload: false, "the reload was passed on")
        try await check(try (0..<UpdateReport.mostSteps + 5).map { try setTitle("Edit \($0)") }, needsReload: true, "more than are looked at one by one")
        try await check([count(6)], needsReload: false, "it has caught up")
        await book.session.abandon()
    }

    /// Undo of an import leaves the photo listed, so the book stays; but it cannot be undone twice.
    func testTheFollowerHearsOfTheHistoryAlone() async throws {
        let book = try await open(EditGolden("everything")) { TestRules(rules: $0) }, follower = book.queue.follow()
        let outcome = await book.ask(try test(#""photos":{"added.path":"photos/added.jpg"}"#)), added = try XCTUnwrap(outcome.edit)
        let before = try await follower.book()
        XCTAssertTrue(before.history.canUndo)
        let undo = await book.ask(.undo)
        guard case .unchanged(_, let history, _) = undo else { return XCTFail("\(undo)") }
        let after = try await follower.book()
        XCTAssertEqual(after.history, history)
        XCTAssertFalse(after.history.canUndo)
        XCTAssertTrue(after.history.canRedo)
        XCTAssertEqual(after.revision, added.revision)
        XCTAssertFalse(after.needsReload)
        XCTAssertGreaterThan(after.number, before.number)
        await book.session.abandon()
    }

    // MARK: Closing

    func testClosingWaitsForTheEditsBefore() async throws {
        let book = try await open(EditGolden("everything")), start = await book.revision
        let answers = try (1...20).map { book.queue.submit(EditRequest(basedOn: start, edit: .operations([try setTitle("Edit \($0)")]), ifStale: .apply)) }
        let closed = await book.session.close()
        XCTAssertEqual(closed, .closed)
        var last: AppliedEdit?
        for answer in answers { last = try await applied(answer) }
        XCTAssertEqual(try book.file("project.json"), last?.follower.project)
        let late = await book.queue.request(EditRequest(basedOn: start, edit: .operations([count(1)]), ifStale: .apply))
        XCTAssertEqual(late.refusal?.code, EditRefusal.closed)
    }

    /// The user is asked about another book meanwhile, and does not quit; or does.
    func testAnEditOfABookThatIsPreparedToClose() async throws {
        for quits in [false, true] {
            let book = try await open(EditGolden("everything")), problem = await book.session.prepareToClose()
            XCTAssertNil(problem)
            let session = book.session
            let edit = book.queue.submit(EditRequest(basedOn: await book.revision, edit: .operations([count(8)]))), next = book.queue.submit(EditRequest(basedOn: await book.revision, edit: .undo, ifStale: .apply))
            try await soon("the edit's wait") { while await session.waitingElsewhere.door == 0 { await Task.yield() } }
            if quits {
                let result = await book.session.finish()
                XCTAssertEqual(result, .closed)
                for answer in [edit, next] {
                    let outcome = try await soon("the edit") { await answer.value }
                    XCTAssertEqual(outcome.refusal?.code, EditRefusal.closed)
                }
            } else {
                await book.session.resume()
                _ = try await applied(edit)
                _ = try await applied(next)
                await book.session.abandon()
            }
        }
    }

    /// An edit that takes too long keeps the book open; it is not dropped.
    func testClosingDoesNotDropAnEditThatTakesLong() async throws {
        let gate = Gate(), book = try await open(EditGolden("everything")) { TestRules(rules: $0, gate: gate) }
        let edit = book.queue.submit(EditRequest(basedOn: await book.revision, edit: .operations([count(8)])))
        _ = await gate.begun(1)
        let result = await book.session.close(within: 0.05)
        XCTAssertEqual(result, .notSaved(.stillEditing))
        await gate.letGo()
        let project = try await applied(edit).follower.project
        let closed = await book.session.close()
        XCTAssertEqual(closed, .closed)
        XCTAssertEqual(try book.file("project.json"), project)
    }

    /// Quitting with a book that cannot be saved: it and the others stay open, and their edits count.
    func testQuittingWithSeveralBooks() async throws {
        let golden = try EditGolden("everything"), stuck = try await open(golden), others = [try await open(golden), try await open(golden)]
        _ = await stuck.ask(try setTitle("Mine"))
        try writeTitle("Theirs", stuck)
        await stuck.session.checkOutside()
        func submit(_ book: Open) async throws -> [EditAnswer] {
            let start = await book.revision
            return try (1...20).map { book.queue.submit(EditRequest(basedOn: start, edit: .operations([try setTitle("Edit \($0)")]), ifStale: .apply)) }
        }
        var answers: [EditAnswer] = []
        for book in others { answers += try await submit(book) }
        let unsaved = await BookSession.closeAll()
        XCTAssertEqual(unsaved.map { ObjectIdentifier($0.session) }, [ObjectIdentifier(stuck.session)])
        for answer in answers { _ = try await applied(answer) }
        for book in others {
            let next = await book.ask(title)
            XCTAssertNotNil(next.edit)
        }
        // The user decides, and quits again.
        let state = await stuck.session.current
        _ = try await stuck.session.resolve(try XCTUnwrap(state.outsideChange).id, keeping: .mine)
        answers = []
        for book in others { answers += try await submit(book) }
        let left = await BookSession.closeAll()
        XCTAssertEqual(left.count, 0)
        for answer in answers { _ = try await applied(answer) }
        for book in others { XCTAssertEqual(try title(book.file("project.json")), "Edit 20") }
    }

    // MARK: The template

    /// A broken template, whose error comes when the gate, if there is one, lets it.
    private struct Broken: TemplateDeclarationsSource {
        struct Failure: LocalizedError { var errorDescription: String? { "Template → version: Too short." } }
        var gate: Gate?
        func defaultFormatDeclarations(for book: BookSnapshot) async throws -> DefaultFormatDeclarations {
            await gate?.pass("template")
            throw Failure()
        }
    }

    /// The book opens without waiting for its template, which is then broken, and can be edited once that is repaired.
    func testABookWhoseTemplateDoesNotLoad() async throws {
        let golden = try EditGolden("everything"), made = try await open(golden), gate = Gate()
        await made.session.close()
        for (source, patience, message) in [
            (Broken(gate: gate), 0.05, "ImageFlow is still reading the template of this book. The book was not changed."),
            (Broken(), 20, "The template of this book cannot be read, so the book cannot be edited. Template → version: Too short.")] {
            let rules = SwiftBookRules(template: source, patience: patience), book = try await open(made.folder, rules), before = await book.revision
            let refusal = await book.ask(count(8)).refusal, after = await book.revision
            XCTAssertEqual(refusal?.code, EditRefusal.template)
            XCTAssertEqual(refusal?.message, message)
            XCTAssertEqual(before, after)
            // The app reads the template again when it changes. The book stays open.
            await rules.use(template: golden.declarations)
            let repaired = await book.ask(count(8))
            XCTAssertNotNil(repaired.edit, "\(repaired)")
            await book.session.abandon()
        }
        // It was asked once, by the opening, and still has not answered.
        let asked = await gate.begun(1)
        XCTAssertEqual(asked, ["template"])
        await gate.letGo()
    }

    /// It is shown all the same: its sheets are those of `project.json`.
    func testTheSheetsOfABookWhoseTemplateDoesNotLoad() async throws {
        let made = try await open(EditGolden("everything")), before = try await made.queue.sheets().list.rows.map(\.id).filter { $0 != coverID }
        await made.session.close()
        let book = try await open(made.folder, SwiftBookRules(template: Broken())), shown = try await book.queue.sheets()
        XCTAssertFalse(before.isEmpty)
        XCTAssertEqual(shown.list.rows.map(\.id), before)
        await book.session.abandon()
    }

    // MARK: Ids and commands

    func testRenderIDs() {
        XCTAssertNotNil(RenderID("0f8fad5b-d9cb-469f-a165-70867728950e"))
        for text in ["", "0F8FAD5B-D9CB-469F-A165-70867728950E", "0f8fad5b-d9cb-469f-a165-70867728950", "0f8fad5b-d9cb-469f-a165-70867728950g", String(repeating: "é", count: 18)] {
            XCTAssertNil(RenderID(text), text)
        }
    }

    func testTheCommandsOfThePanels() throws {
        func check(_ made: EditOperation, _ expected: String) throws {
            let expected = try operation(expected)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: made.fields.entries.map { ($0.key, $0.value) }), Dictionary(uniqueKeysWithValues: expected.fields.entries.map { ($0.key, $0.value) }))
        }
        try check(.moveSpread("a", after: "b"), #"{"op":"move_spread","spread":"a","after":"b"}"#)
        try check(.moveSpread("a", after: nil), #"{"op":"move_spread","spread":"a","after":null}"#)
        try check(.switchLayout("a", to: "grid"), #"{"op":"switch_layout","spread":"a","definition":"grid"}"#)
        try check(.switchLayout("a", page: .left, to: "grid"), #"{"op":"switch_layout","spread":"a","page":"left","definition":"grid"}"#)
        let kept = KeptContent.Item(location: "left", box: "b", boxLabel: nil, source: "p", isPhoto: true, displaced: 1, photosInSet: nil)
        try check(.placeKept(kept, of: "a", in: .init(page: .right, layout: "l", box: "c", label: "C", isPhoto: true, holds: nil), swapping: false),
                  #"{"op":"place_kept","spread":"a","item":{"location":"left","box":"b","source":"p","displaced":1},"to":{"page":"right","box":"c"}}"#)
        try check(.discardKept(kept, of: coverID), #"{"op":"discard_kept","cover":true,"item":{"location":"left","box":"b","source":"p","displaced":1}}"#)
        try check(.switchLayout(coverID, to: "jacket"), #"{"op":"switch_layout","cover":true,"definition":"jacket"}"#)
        func set(_ sheet: ExactString?, _ page: PageSide? = nil, _ owner: ParameterAddress.Owner = .layout) -> EditOperation {
            .setParameter(ParameterAddress(sheet: sheet, page: page, owner: owner, key: "k"), to: .number(1))
        }
        try check(set(nil), #"{"op":"set_parameter","scope":"document","key":"k","value":1}"#)
        try check(set("a", .right), #"{"op":"set_parameter","scope":"spread","spread":"a","page":"right","key":"k","value":1}"#)
        try check(set(coverID), #"{"op":"set_parameter","scope":"cover","key":"k","value":1}"#)
        try check(set(coverID, nil, .box("b")), #"{"op":"set_parameter","scope":"box","cover":true,"owner":"b","key":"k","value":1}"#)
        try check(set("a", .left, .element("e")), #"{"op":"set_parameter","scope":"element","spread":"a","page":"left","owner":"e","key":"k","value":1}"#)
    }

    /// What a layout change set aside is placed and discarded from a list that may be of an older book.
    func testContentSetAside() async throws {
        let book = try await open(EditGolden("starter"))
        func list(_ sheet: ExactString = "frames") async throws -> (content: KeptContent, revision: BookRevision) { let list = try await book.queue.keptContent(of: sheet); return try XCTUnwrap(list) }
        func place(_ item: KeptContent.Item, _ target: KeptContent.Target, seen: BookRevision) async -> EditOutcome {
            await book.queue.request(EditRequest(basedOn: seen, edit: .operations([.placeKept(item, of: "frames", in: target, swapping: target.holds != nil)]), ifStale: .applyIf(.init(target, of: "frames"))))
        }
        func discard(_ item: KeptContent.Item, seen: BookRevision) async -> EditOutcome {
            await book.queue.request(EditRequest(basedOn: seen, edit: .operations([.discardKept(item, of: "frames")]), ifStale: .apply))
        }
        let none = try await book.queue.keptContent(of: "gone"), nothing = try await list()
        XCTAssertNil(none)
        XCTAssertEqual([nothing.content.items.count, nothing.content.targets.count], [0, 9])

        _ = await book.ask(.switchLayout("frames", page: .left, to: "gridPage"), try operation(#"{"op":"clear_box","spread":"frames","page":"left","box":"hero"}"#))
        let (content, seen) = try await list(), item = content.items[0], empty = content.targets[0], full = content.targets[1]
        XCTAssertEqual(content.items.map(\.box.text).sorted(), ["eighth", "fifth", "ninth", "seventh", "sixth"])
        XCTAssertEqual([content.items[0].location, empty.box, full.box], ["left", "hero", "second"])
        XCTAssertNotNil(item.boxLabel)
        XCTAssertNil(empty.holds)

        // Something else has changed: both mean the same as before.
        _ = await book.ask(title)
        let placed = await place(item, empty, seen: seen), discarded = await discard(content.items[1], seen: seen)
        XCTAssertNotNil(placed.edit, "\(placed)")
        XCTAssertNotNil(discarded.edit, "\(discarded)")
        // The box is filled by now, and the two are no longer set aside.
        let filled = await place(content.items[2], empty, seen: seen), again = await discard(content.items[1], seen: seen), gone = await place(item, full, seen: seen)
        XCTAssertEqual(filled.refusal?.code, EditRefusal.changed)
        XCTAssertEqual(again.refusal?.code, "ITEM_NOT_FOUND")
        XCTAssertEqual(again.refusal?.message.contains("inspect_book"), false, "words for the user")
        XCTAssertEqual(gone.refusal?.code, "ITEM_NOT_FOUND")
        let swapped = await place(content.items[2], full, seen: seen), now = try await list().content
        XCTAssertNotNil(swapped.edit, "\(swapped)")
        XCTAssertEqual(now.items.count, 3)
        XCTAssertEqual(now.targets.prefix(2).map(\.holds), [item.source, content.items[2].source])
        XCTAssertEqual(now.items.first { $0.box == content.items[2].box }?.source, full.holds)
        await book.session.abandon()
    }

    /// The queue is part of what an iPad app can use: it needs neither AppKit nor the browser.
    func testTheSourcesImportFoundationAndTheBookOnly() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Editing")
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let imports = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").filter { $0.contains("import ") && !$0.contains("//") }
            XCTAssertEqual(Set(imports).subtracting(["import Foundation", "import ImageFlowBook", "import ImageFlowBookCore", "import ImageFlowBookRules"]), [], file.lastPathComponent)
        }
    }

    /// New Spread is chosen for the book after the edits before it, and may be sent for an older one: it names all it is about.
    func testSpreadsComeAndGo() async throws {
        let book = try await open(EditGolden("starter")), start = await book.revision
        func sheets() async throws -> [String] { try await book.rules.loaded(book.session.current.snapshot).spreads.map(\.id.text) }
        func ask(_ operation: EditOperation) async -> EditOutcome {
            await book.queue.request(EditRequest(basedOn: start, edit: .operations([operation]), ifStale: .apply))
        }
        let before = try await sheets(), closing = try XCTUnwrap(before.last)
        guard case .applied = await ask(.removeSpread("coast")) else { return XCTFail("not removed") }
        let gone = try await book.queue.newSpread(behind: "coast")
        XCTAssertNil(gone)
        let chosen = try await book.queue.newSpread(behind: ExactString(closing)), new = try XCTUnwrap(chosen)
        guard case .applied = await ask(new) else { return XCTFail("not added") }
        guard case .applied = await ask(.duplicateSpread("arriving")) else { return XCTFail("not duplicated") }
        guard case .applied = await ask(.swapPages("arriving")) else { return XCTFail("not swapped") }
        let after = try await sheets()
        XCTAssertEqual(after.count, before.count + 1)
        XCTAssertEqual(after.last, closing, "the closing page stays the last")
        guard case .refused(let refusal) = await ask(.removeSpread("coast")) else { return XCTFail("removed twice") }
        XCTAssertNotEqual(refusal.code, EditRefusal.stale)
        for _ in 0..<4 { _ = await book.queue.request(EditRequest(basedOn: start, edit: .undo, ifStale: .apply)) }
        let back = try await sheets()
        XCTAssertEqual(back, before)
        await book.session.abandon()
    }
}
