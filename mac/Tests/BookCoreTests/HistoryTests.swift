import XCTest
@testable import ImageFlowBookCore

/// The history of an open book, and what an edit leaves alone.
final class HistoryTests: XCTestCase {
    private func open(_ name: String = "everything", id: String? = nil) throws -> LiveSession {
        LiveSession(book: try Golden.edits(of: name).open(id: id))
    }
    private func title(_ value: String) throws -> JSON { try parameter("plain", value) }
    private func parameter(_ key: String, _ value: String) throws -> JSON { .list([.record([("op", .string("set_parameter")), ("scope", .string("document")), ("key", .string(key)), ("value", .string(value))])]) }
    private struct Files: Equatable { let project: [UInt8], photos: [UInt8]; init(_ book: LiveBook) { project = book.projectFile(); photos = book.photosFile() } }

    /// All batches of all cases in one session: a long history, taken back and repeated to the same bytes at every step.
    func testUndoAndRedoGiveTheSameBytes() throws {
        for name in ["everything", "quirks", "single-pages"] {
            var session = try open(name, id: "11111111-2222-4333-8444-555555555555")
            // The first Undo of a book writes where its photos are the way the app does (`PhotoTable.restored`), once.
            try session.apply(parameter("theme", name.ends(with: "quirks") ? "light" : "dark"))
            try session.undo()
            var states = [session.book]
            func add(_ operations: JSON, isWanted: (LiveEdit) -> Bool) throws {
                let random = states.count * 40
                guard states.count < 100, let edit = try? session.book.applying(operations, random: countedBytes(from: random)), !edit.change.isEmpty, isWanted(edit) else { return }
                try session.apply(operations, random: countedBytes(from: random))
                states.append(session.book)
            }
            // A case of each file in turn. The history is full before every file had its turn with a case that changes
            // something, so what this test must not miss, the commands about sources, is put in halfway.
            let files = try Golden.edits(of: name).files.map(\.cases), rounds = 0..<(files.map(\.count).max() ?? 0)
            var hasSources = false
            for item in rounds.flatMap({ n in files.compactMap { n < $0.count ? $0[n] : nil } }) {
                for step in item.array("steps")?.items.compactMap(\.object) ?? [] {
                    if states.count >= 50 && !hasSources {
                        hasSources = true
                        let batches = try sourceBatches(session.book), count = states.count
                        for batch in batches { try add(batch) { _ in true } }
                        XCTAssertEqual(states.count, count + batches.count, "\(name): each of them changes the book")
                    }
                    guard step.string("do") == nil, let operations = step["do"] else { continue }
                    // One that takes nearly everything out would leave the ones after it nothing to do.
                    try add(operations) { $0.book.spreads.count > 6 }
                }
            }
            XCTAssertEqual(states.count, 100, name)
            XCTAssertTrue(hasSources, name)
            func isBack(_ expected: LiveBook, after before: LiveBook) -> Bool {
                session.book.projectFile() == expected.projectFile() && session.book.photosFile() == photosFile(of: expected, after: before)
            }
            for round in 1...2 {
                for expected in states.dropLast().reversed() {
                    let before = session.book, change = try XCTUnwrap(session.undo())
                    XCTAssertTrue(isBack(expected, after: before), "\(name), round \(round): undo gives other bytes")
                    XCTAssertNil(ChangeCheck.problem(change, before, session.book), name)
                }
                XCTAssertNil(try session.undo())
                XCTAssertFalse(session.canUndo)
                for expected in states.dropFirst() {
                    let before = session.book, change = try XCTUnwrap(session.redo())
                    XCTAssertTrue(isBack(expected, after: before), "\(name), round \(round): redo gives other bytes")
                    XCTAssertNil(ChangeCheck.problem(change, before, session.book), name)
                }
                XCTAssertNil(try session.redo())
                XCTAssertFalse(session.canRedo)
            }
        }
    }

    /// A step for each command about sources. Two photos go at once, which are not beside each other.
    private func sourceBatches(_ book: LiveBook) throws -> [JSON] {
        func operation(_ name: String, _ fields: [(String, JSON)]) -> JSON { .record([("op", .string(name))] + fields) }
        func remove(_ kind: String, _ ids: [ExactString]) -> JSON { operation("remove_sources", [("kind", .string(kind)), ("sources", .list(ids.map { .string($0.text) }))]) }
        let photos = book.photos.record.entries.map(\.key), project = String(decoding: book.projectFile(), as: UTF8.self)
        let used = try XCTUnwrap(photos.first { project.contains("\"photo\": \"\($0.text)\"") }), other = try XCTUnwrap(photos.first { $0 != used })
        XCTAssertGreaterThan(photos.count, 4)
        return [.list([operation("set_photo_metadata", [("photo", .string(photos[0].text)), ("values", .record([("title", .string("Halfway"))]))])]),
                .list([operation("replace_source", [("source", .string(used.text)), ("with", .string(other.text))])]),
                .list([remove("photo", [photos[3], photos[1]])]),
                .list([remove("photo", [photos[0]])])]
    }
    /// photos.json as Undo and Redo leave it, by the rule of `ProjectSession.undo`: the photos there are keep the order they
    /// have, and those that come back follow, in the order they had among themselves.
    private func photosFile(of expected: LiveBook, after before: LiveBook) -> [UInt8] {
        let stay = before.photos.record.entries.map(\.key).filter { expected.photos[$0] != nil }
        let back = expected.photos.record.entries.map(\.key).filter { before.photos[$0] == nil }
        return JSONText.file(Record(JObject((stay + back).compactMap { id in expected.photos[id].map { (id.text, .object($0.object)) } })))
    }

    func testLabelsAndLimit() throws {
        var session = LiveSession(book: try open().book, historyLimit: 3)
        for n in 1...5 { try session.apply(title("\(n)"), label: "Edit \(n)") }
        XCTAssertEqual(session.undoLabel, "Edit 5")
        for _ in 1...3 { XCTAssertNotNil(try session.undo()) }
        XCTAssertNil(try session.undo(), "only three steps are kept")
        XCTAssertEqual(session.book.parameters["plain"]?.text, "2")
        XCTAssertEqual(session.redoLabel, "Edit 3")
        // A new edit takes the place of what was undone; one that changes nothing, or is refused, does not.
        try session.apply(title("2"), label: "Nothing")
        XCTAssertThrowsError(try session.apply(.list([])))
        XCTAssertEqual(session.redoLabel, "Edit 3")
        try session.apply(title("other"), label: "Another")
        XCTAssertFalse(session.canRedo)
        XCTAssertEqual(session.undoLabel, "Another")
    }

    func testABookGetsItsIDWithTheFirstChangeAndKeepsItWhenThatIsUndone() throws {
        var session = try open("starter")
        XCTAssertNil(session.book.id)
        try session.apply(parameter("theme", "dark"), makeID: { "made-id" })
        XCTAssertEqual(session.book.id, "made-id")
        try session.undo()
        XCTAssertEqual(session.book.id, "made-id")
        try session.apply(parameter("theme", "dark"), makeID: { "another" })
        XCTAssertEqual(session.book.id, "made-id")
    }

    func testAnEditSharesWhatItDoesNotTouch() throws {
        var session = try open()
        let before = session.book, bytes = Files(before)
        let edit = try session.apply(.list([.record([("op", .string("set_parameter")), ("scope", .string("spread")), ("spread", .string("every")), ("key", .string("count")), ("value", .number(7))])]))
        XCTAssertEqual(edit.change.spreads.map(\.id), ["every"])
        XCTAssertEqual(zip(before.spreads, session.book.spreads).filter { $0 !== $1 }.count, 1)
        XCTAssertTrue(before.photos === session.book.photos)
        XCTAssertTrue(Files(before) == bytes, "the earlier state changed")
        try session.undo()
        XCTAssertTrue(before.spreads.elementsEqual(session.book.spreads, by: ===), "Undo gives the sheets there were")
    }

    /// What a page gets for one step of a slider.
    func testTheRecordOfAChange() throws {
        var session = try open()
        let edit = try session.apply(.list([.record([("op", .string("set_parameter")), ("scope", .string("box")), ("spread", .string("every")), ("owner", .string("hero")), ("key", .string("ratio")), ("value", .number(0.5))])]))
        XCTAssertEqual(shown(.object(edit.change.record().object)), #"{"spreads":[{"index":6,"id":"every"}],"parameters":[{"sheet":"every","box":"hero","key":"ratio","value":0.5}],"files":["project.json"]}"#)
        let full = edit.change.record(with: session.book)
        XCTAssertEqual(full["spreads"]?.list?.first?.record?["state"]?.record, session.book.sheet("every")?.record)
        let back = try XCTUnwrap(session.undo())
        XCTAssertEqual(back.parameters.first?.value, .number(1), "the value it had")
        let moved = try session.apply(.list([.record([("op", .string("move_spread")), ("spread", .string("every")), ("after", .string("pages"))])])).change
        XCTAssertEqual(moved.order, .moved(id: "every", from: 6, to: 7))
        XCTAssertTrue(moved.spreads.isEmpty)
    }

    /// A parameter of a spread that the same batch removes is not named: it did not go back to its default.
    func testAParameterOfARemovedSpread() throws {
        var session = try open()
        func set(_ value: Double) -> JSON { .record([("op", .string("set_parameter")), ("scope", .string("box")), ("spread", .string("every")), ("owner", .string("hero")), ("key", .string("ratio")), ("value", .number(value))]) }
        let edit = try session.apply(.list([set(0.5), .record([("op", .string("remove_spread")), ("spread", .string("every"))])]))
        XCTAssertEqual(shown(.object(edit.change.record().object)), #"{"replaced":{"start":6,"count":1,"ids":[]},"files":["project.json"]}"#)
        XCTAssertEqual(edit.affectedSpreads, ["every"], "the answer still names the spread, as the TypeScript rules do")
        let back = try XCTUnwrap(session.undo())
        XCTAssertEqual(back.parameters.map(\.value), [.number(1)])
    }

    /// All of a batch or nothing of it, and an error that says which operation it was.
    func testARefusedBatchChangesNothing() throws {
        var session = try open()
        let before = Files(session.book)
        let operations = JSON.list([.record([("op", .string("set_parameter")), ("scope", .string("document")), ("key", .string("plain")), ("value", .string("new"))]),
                                    .record([("op", .string("move_spread")), ("spread", .string("nowhere")), ("after", .null)])])
        XCTAssertThrowsError(try session.apply(operations)) { error in
            XCTAssertEqual(error as? CommandError, CommandError("SPREAD_NOT_FOUND", "Spread nowhere does not exist.", operationIndex: 1))
        }
        XCTAssertTrue(Files(session.book) == before)
        XCTAssertFalse(session.canUndo)
    }
    /// An operation of the TypeScript rules that has no command here says so, and does not pass for a mistake.
    func testAnOperationWithoutACommand() throws {
        func problem(_ name: String, known: [any BookCommand.Type]) -> CommandError? {
            do { _ = try readOperations(.list([.record([("op", .string(name)), ("title", .string("New"))])]), limit: nil, known: known); return nil } catch { return error as? CommandError }
        }
        XCTAssertNil(problem("set_title", known: [SetTitle.self]))
        XCTAssertEqual(problem("set_title", known: []), CommandError("UNSUPPORTED_OPERATION", "The operation set_title is not available here yet.", operationIndex: 0))
        XCTAssertEqual(problem("nope", known: [])?.code, "INVALID_OPERATION")
    }
    /// More operations than an agent may send, as the editor needs for a drop of many photos: one step of the history.
    func testTheEditorsOwnBatchHasNoLimit() throws {
        var session = try open()
        let start = Files(session.book), every = session.book.spreads.map(\.id)
        func numbered(_ count: Int) -> JSON { .list((1...count).map { n in .record([("op", .string("set_title")), ("title", .string("Title \(n)"))]) }) }
        XCTAssertThrowsError(try session.apply(numbered(101))) { XCTAssertEqual($0 as? CommandError, CommandError(invalid: "Too big: expected array to have <=100 items")) }
        XCTAssertTrue(Files(session.book) == start)
        let edit = try session.apply(numbered(250), limit: nil)
        XCTAssertEqual(edit.messages.count, 250)
        XCTAssertEqual(edit.affectedSpreads, every)
        XCTAssertEqual(session.book.title, "Title 250")
        // The same as in batches an agent may send.
        var parts = try open()
        for part in 0..<3 {
            let some = numbered(250).array?.items.dropFirst(part * 100).prefix(100) ?? []
            try parts.apply(.list(Array(some)))
        }
        XCTAssertTrue(Files(parts.book) == Files(session.book))
        try session.undo()
        XCTAssertTrue(Files(session.book) == start)
        XCTAssertThrowsError(try session.apply(.list([]), limit: nil)) { XCTAssertEqual(($0 as? CommandError)?.code, "INVALID_OPERATION") }
    }

    /// What the editor selects after a batch: the new spreads in the order they were made, not that of the book.
    func testABatchSaysWhichSpreadsItMade() throws {
        var session = try open()
        func insert(_ after: String, _ ref: String) -> JSON { .record([("op", .string("insert_spread")), ("definition", .string("panorama")), ("after", .string(after)), ("ref", .string(ref))]) }
        let edit = try session.apply(.list([insert("days", "z"), insert("every", "gone"), insert("days", "b"), .record([("op", .string("remove_spread")), ("spread", .string("$gone"))])]))
        XCTAssertEqual(edit.created, ["z", "b"].compactMap { edit.references[$0]?.text })
        let place = try XCTUnwrap(session.book.position(of: "days"))
        XCTAssertEqual(session.book.spreads[place + 1...place + 2].map(\.id), edit.created.reversed())
        XCTAssertEqual(edit.references.entries.map(\.key), ["z", "gone", "b"])
        for id in edit.references.entries.compactMap(\.value.text) { XCTAssertNotNil(id.text.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", options: .regularExpression), id.text) }
    }

    /// What the page is told of a title, a format and an import.
    func testTheRecordOfTheBooksOwnFields() throws {
        var session = try open()
        func operation(_ name: String, _ key: String, _ value: String) -> JSON { .list([.record([("op", .string(name)), (key, .string(value))])]) }
        XCTAssertEqual(shown(.object(try session.apply(operation("set_title", "title", "New")).change.record().object)), #"{"fields":{"title":"New"},"files":["project.json"]}"#)
        XCTAssertEqual(shown(.object(try session.apply(operation("select_format", "format", "landscape")).change.record().object)), #"{"fields":{"format":"landscape"},"files":["project.json"]}"#)
        XCTAssertEqual(session.book.context.template.formatID, "landscape")
        XCTAssertNil(session.book.sheet(coverID).flatMap { _ in session.book.context.defaultCover }, "this format has no cover")
        let back = try XCTUnwrap(session.undo())
        XCTAssertEqual(shown(.object(back.record().object)), #"{"fields":{"format":null},"files":["project.json"]}"#)
        XCTAssertNotNil(session.book.context.defaultCover)

        let photos = session.book.photos.record.object, first = try XCTUnwrap(photos.keys.first)
        photos["new_photo"] = .record([("path", .string("photos/new.jpg"))])
        photos[first] = nil
        let next = try LiveBook(project: session.book.projectFile(), photos: JSONText.file(Record(photos)), template: session.book.context.template)
        let change = try XCTUnwrap(session.record(next, label: "Import", changesSources: true))
        XCTAssertEqual(shown(.object(change.record().object)), #"{"sources":{"photos":{"new_photo":{"path":"photos/new.jpg"},""# + first + #"":null}},"files":["photos.json"]}"#)
        XCTAssertEqual(session.undoLabel, "Import")
        XCTAssertNil(session.record(next), "nothing changed")
    }

    /// Sources that a command takes out by putting a list back without them: the step knows by itself which are gone.
    func testACommandThatTakesSourcesOut() throws {
        struct RemoveSources: BookCommand {
            static let name = "test", shape = OperationShape([])
            let photo: String, text: String, file: String
            init(photo: String, text: String, file: String) { self.photo = photo; self.text = text; self.file = file }
            init(_ fields: OperationFields) throws { self.init(photo: "", text: "", file: "") }
            func run(in run: inout CommandRun) throws {
                func without(_ id: String, _ record: Record?) -> JObject { let list = (record?.object ?? JObject()).shallowCopy(); list[id] = nil; return list }
                run.save(photos: run.book.photos.removing([ExactString(photo)]))
                try run.save(texts: without(text, run.book.texts.value.record))
                try run.save(files: without(file, run.book.files.value.record))
                run.changed("Removed", [])
                run.leftUnchanged("As it was")
            }
        }
        let book = try open().book
        let photo = try XCTUnwrap(book.photos.record.entries.first?.key), text = try XCTUnwrap(book.texts.value.record?.entries.first?.key), file = try XCTUnwrap(book.files.value.record?.entries.first?.key)
        let edit = try book.applying([RemoveSources(photo: photo.text, text: text.text, file: file.text)], random: .system, makeID: { "id" })
        XCTAssertTrue(edit.removesSources)
        XCTAssertEqual(edit.unchanged, ["As it was"])
        XCTAssertEqual(edit.change.sources.map(\.id), [photo, text, file])
        XCTAssertTrue(edit.change.sources.allSatisfy { $0.entry == nil })
        // A photo comes back after those there are, a text and a file where they were (as in `ProjectSession.undo`).
        var direct = LiveSession(book: book)
        direct.record(edit.book, changesSources: edit.removesSources)
        try direct.undo()
        let photoIDs = book.photos.record.entries.map(\.key)
        XCTAssertEqual(direct.book.photos.record.entries.map(\.key), Array(photoIDs.dropFirst()) + [photo])
        XCTAssertEqual(direct.book.texts.value.record?.entries.map(\.key), book.texts.value.record?.entries.map(\.key))
        XCTAssertEqual(direct.book.files.value.record?.entries.map(\.key), book.files.value.record?.entries.map(\.key))
        // Going back brings them, going forth again takes them out, and only them: another photo came between.
        var session = LiveSession(book: book)
        session.record(edit.book, changesSources: edit.removesSources)
        XCTAssertNotNil(try session.undo())
        XCTAssertNotNil(session.book.photos[photo])
        let photos = session.book.photos.record.object
        photos["between"] = .record([("path", .string("photos/between.jpg"))])
        session.record(try LiveBook(project: session.book.projectFile(), photos: JSONText.file(Record(photos)), template: book.context.template), isUndoable: false)
        try session.redo()
        XCTAssertNil(session.book.photos[photo])
        XCTAssertNotNil(session.book.photos["between"])
        XCTAssertNil(session.book.texts.value.record?[text])
        XCTAssertNil(session.book.files.value.record?[file])
    }

    func testEveryCommandHasItsOwnName() {
        XCTAssertEqual(Set(bookCommands.map { ExactString($0.name) }).count, bookCommands.count)
    }
}
