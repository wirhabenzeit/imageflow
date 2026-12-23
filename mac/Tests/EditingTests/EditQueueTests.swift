import XCTest
import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules
import ImageFlowEditing

final class EditQueueTests: EditingTestCase {
    private let title = EditOperation(Record(JObject([("op", .string("set_title")), ("title", .string("Another title"))])))
    private func test(_ what: String) throws -> EditOperation { EditOperation(Record(try XCTUnwrap(JSONParser.parse(Data((#"{"op":"test","# + what + "}").utf8)).object))) }
    private func operation(_ text: String) throws -> EditOperation { EditOperation(Record(try XCTUnwrap(JSONParser.parse(Data(text.utf8)).object))) }
    private func count(_ value: Double) -> EditOperation { .setParameter(ParameterAddress(sheet: "every", key: "count"), to: .number(value)) }

    private func applied(_ answer: Task<EditOutcome, Never>) async throws -> AppliedEdit {
        let outcome = await answer.value
        return try XCTUnwrap(outcome.edit, "\(outcome)")
    }

    // MARK: Order

    func testOneEditAtATimeInTheOrderTheyCame() async throws {
        let gate = Gate(), book = try await open(EditGolden("everything")) { TestRules(rules: $0, gate: gate) }, start = await book.revision
        // From one thread and without waiting, as clicks come.
        let answers = (1...4).map { n in book.queue.submit(EditRequest(basedOn: start, edit: .operations([count(Double(n))]), label: "Edit \(n)")) }
        let undo = book.queue.submit(EditRequest(basedOn: start, edit: .undo))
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
        // The follower's feed has each of them once, in order.
        var fed: [BookRevision] = []
        for await edit in book.queue.applied {
            fed.append(edit.revision)
            if fed.count == 5 { break }
        }
        XCTAssertEqual(fed, edits.map(\.revision))
        await book.session.abandon()
    }

    func testARepeatedRequestGetsTheFirstAnswer() async throws {
        let gate = Gate(), book = try await open(EditGolden("everything")) { TestRules(rules: $0, gate: gate) }, start = await book.revision
        let id = OperationID()
        func send(_ value: Double) -> Task<EditOutcome, Never> { book.queue.submit(EditRequest(operationID: id, basedOn: start, edit: .operations([count(value)]))) }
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
        let refused = await book.queue.request(EditRequest(basedOn: start, edit: .operations([count(1)]), ifStale: .refuse))
        XCTAssertEqual(refused.refusal?.code, EditRefusal.stale)
        XCTAssertEqual(refused.refusal?.message, "The book changed. Try again using the current book.")
        let undo = await book.queue.request(EditRequest(basedOn: start, edit: .undo, ifStale: .refuse))
        XCTAssertEqual(undo.refusal?.code, EditRefusal.stale)
        let unchanged = await book.revision
        XCTAssertEqual(unchanged, now)

        let applied = await book.queue.request(EditRequest(basedOn: start, edit: .operations([count(1)])))
        let project = try JSONParser.parse(try XCTUnwrap(applied.edit).follower.project).object
        XCTAssertEqual(project?.string("title"), "Another title", "it is an edit of the book as it is now")
        let current = await book.queue.request(EditRequest(basedOn: try XCTUnwrap(applied.edit).revision, edit: .operations([count(2)]), ifStale: .refuse))
        XCTAssertNotNil(current.edit)
        await book.session.abandon()
    }

    /// The session refuses an edit computed for a book that has moved on; the queue then asks again with the new one.
    func testAnotherChangeWhileAnEditWaits() async throws {
        let gate = Gate(), book = try await open(EditGolden("everything")) { TestRules(rules: $0, gate: gate) }, start = await book.revision
        // Not through the queue, which the queue's edit has to wait for.
        let other = Task { try await book.session.apply(Data(#"{"operations":[{"op":"set_title","title":"By another way"}],"label":"other"}"#.utf8), basedOn: start) }
        _ = await gate.begun(1)
        let edit = book.queue.submit(EditRequest(basedOn: start, edit: .operations([count(1)]), label: "queue"))
        await gate.letGo()
        _ = try await other.value
        let begun = await gate.begun(2)
        XCTAssertEqual(begun, ["other", "queue"])
        await gate.letGo()
        let project = try await JSONParser.parse(applied(edit).follower.project).object
        XCTAssertEqual(project?.string("title"), "By another way")
        await book.session.abandon()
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
            guard case .unchanged(let revision, let history) = await book.ask(edit) else { XCTFail("\(edit)"); continue }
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
        let edits = [1.0, 2].map { book.queue.submit(EditRequest(basedOn: start, edit: .operations([count($0)]))) }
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

    func testAReloadOutlivesABookThatWasLeftOut() async throws {
        let book = try await open(EditGolden("everything")) { TestRules(rules: $0) }
        let text = await book.ask(try test(#""text":{"path":"texts/arrival.md","content":"Another text.\n"}"#)), move = await book.ask(.moveSpread("every", after: "pages"))
        let first = try XCTUnwrap(text.edit).follower, second = try XCTUnwrap(move.edit).follower
        XCTAssertFalse(second.needsReload)
        let sent = second.insteadOf(first)
        XCTAssertTrue(sent.needsReload)
        XCTAssertEqual(sent.project, second.project)
        XCTAssertEqual(sent.revision, second.revision)
        XCTAssertFalse(second.insteadOf(second).needsReload)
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
}
