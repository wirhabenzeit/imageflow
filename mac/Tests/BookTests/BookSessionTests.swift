import XCTest
@testable import ImageFlowBook

/// Opening, editing, Undo and saving, without interruptions.
final class BookSessionTests: BookTestCase {
    /// The books 1.0 is held to (tests/compat): opened, edited, saved, undone and saved again, they are what they were.
    func testCompatibilityBooksComeBackByteForByte() async throws {
        // All read and written by the same code, so one will do without the full run.
        for name in isFullRun ? ["starter", "calendar", "typography"] : ["starter"] {
            let folder = work.appendingPathComponent(name + ".imageflow")
            try FileManager.default.copyItem(at: repository.appendingPathComponent("tests/compat/books/" + name), to: folder)
            let before = try contents(folder)
            let session = try await open(folder)
            let snapshot = await session.current.snapshot
            for (path, bytes) in snapshot.documents { XCTAssertEqual(BookFiles.digest(bytes), before[path], path) }
            XCTAssertEqual(Set(snapshot.documents.keys).union(snapshot.resources.keys),
                           Set(before.keys.filter { !BookPath.ignores(($0 as NSString).lastPathComponent) && $0 != "assets-meta.json" }))
            try await session.save()
            XCTAssertEqual(try contents(folder), before)

            let project = String(decoding: snapshot.project, as: UTF8.self)
            let edited = project.replacingOccurrences(of: "\"title\": \"", with: "\"title\": \"New ", options: [], range: project.range(of: "\"title\": \""))
            try await edit(session, ["project.json": edited])
            try await session.save()
            var expected = before
            // These older books get an id with it. Nothing else of them changes.
            let id = await session.bookID
            func withID(_ project: String) -> String { BookFiles.digest(BookFormat.with(id: id!, Data(project.utf8))) }
            XCTAssertNotEqual(withID(edited), BookFiles.digest(Data(edited.utf8)))
            expected["project.json"] = withID(edited)
            XCTAssertEqual(try contents(folder), expected)

            _ = try await session.undo()
            try await session.save()
            expected["project.json"] = withID(project)
            XCTAssertEqual(try contents(folder), expected)
            await session.close()
        }
    }

    func testEditSaveReopen() async throws {
        let folder = try makeBook()
        chmod(folder.appendingPathComponent("project.json").path, 0o640)
        let session = try await open(folder)
        let first = await session.current
        let commit = try await session.apply(command(["project.json": Self.project("After"), "texts/new/deep.md": "New\n", "texts/old.md": nil]),
                                             basedOn: first.snapshot.revision, context: RulesContext(facts: Data("facts".utf8)))
        XCTAssertEqual(commit.paths, ["project.json", "texts/new/deep.md", "texts/old.md"])
        XCTAssertEqual(commit.reply, Data("facts".utf8))
        XCTAssertNotEqual(commit.snapshot.revision, first.snapshot.revision)
        XCTAssertNotNil(commit.snapshot.revision.id.range(of: "^[a-f0-9-]{36}$", options: .regularExpression), "what the render URLs accept")
        XCTAssertEqual(first.snapshot.project, Data(Self.project("Before").utf8), "an older snapshot changed")
        XCTAssertEqual(text(folder, "project.json"), Self.project("Before"), "written before save")
        var state = await session.current
        XCTAssertTrue(state.hasUnsavedEdits)

        try await session.save()
        state = await session.current
        XCTAssertFalse(state.hasUnsavedEdits)
        XCTAssertEqual(state.snapshot.revision, commit.snapshot.revision, "a save is no new revision")
        if try keepsPermissions() { XCTAssertEqual(try BookFiles.info(folder.appendingPathComponent("project.json").path).st_mode & 0o777, 0o640) }
        await session.close()

        let again = try await open(folder)
        let documents = await again.current.snapshot.documents
        XCTAssertEqual(documents, commit.snapshot.documents)
        XCTAssertEqual(try contents(folder).keys.sorted(), ["photos.json", "photos/one.jpg", "project.json", "template/index.tsx",
                                                            "texts/intro.md", "texts/new/deep.md"])
        await again.close()
    }

    func testUndoAndRedoAcrossSaves() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        try await edit(session, ["project.json": Self.project("One")], label: "First")
        try await session.save()
        try await edit(session, ["project.json": Self.project("Two"), "texts/extra.md": "Extra"], label: "Second")
        try await session.save()
        var history = await session.current.history
        XCTAssertEqual(history, BookHistoryState(undo: "Second", redo: nil, shortened: false))

        _ = try await session.undo()
        try await session.save()
        XCTAssertEqual(text(folder, "project.json"), Self.project("One"))
        XCTAssertNil(text(folder, "texts/extra.md"))
        _ = try await session.undo()
        history = await session.current.history
        XCTAssertEqual(history, BookHistoryState(undo: nil, redo: "First", shortened: false))
        let nothing = try await session.undo()
        XCTAssertNil(nothing)
        _ = try await session.redo()
        _ = try await session.redo()
        try await session.save()
        XCTAssertEqual(text(folder, "project.json"), Self.project("Two"))
        XCTAssertEqual(text(folder, "texts/extra.md"), "Extra")

        _ = try await session.undo()
        try await edit(session, ["project.json": Self.project("Three")], label: "Third")
        history = await session.current.history
        XCTAssertEqual(history, BookHistoryState(undo: "Third", redo: nil, shortened: false))
        // An edit that changes nothing is no step and no revision, and Redo stays.
        try await edit(session, ["project.json": Self.project("Four")], label: "Fourth")
        _ = try await session.undo()
        let revision = await session.current.snapshot.revision
        let same = try await edit(session, ["project.json": Self.project("Three")], label: "Nothing")
        XCTAssertEqual(same.paths, [])
        XCTAssertEqual(same.snapshot.revision, revision)
        history = await session.current.history
        XCTAssertEqual(history, BookHistoryState(undo: "Third", redo: "Fourth", shortened: false))
        await session.close()
    }

    /// The first edit of a book without an id gives it one, which Undo keeps. The step is still the store's own to repeat.
    func testRedoOfTheFirstEditOfABookWithoutAnID() async throws {
        let folder = try makeBook()
        try write(Self.project("Before", id: nil), folder, "project.json")
        let replays = Box<[BookStep.Direction]>([])
        let session = try await open(folder, rules: TestRules(replayed: { replays.value.append($0) }))
        let id = await session.bookID
        try await edit(session, ["project.json": Self.project("First", id: nil)])
        for _ in 1...2 {
            let undone = try await session.undo()
            XCTAssertEqual(undone?.snapshot.project, Data(Self.project("Before", id: id).utf8))
            let redone = try await session.redo()
            XCTAssertEqual(redone?.snapshot.project, Data(Self.project("First", id: id).utf8))
        }
        XCTAssertEqual(replays.value, [], "the rules were asked to repeat a step that nothing touched")
        await session.close()
    }

    /// The copy of the photo stays in the book folder, so the book keeps listing it, as Electron does.
    /// What a Book check is of (`ServiceFollower.checkedState`): unlike the revision, the same again after Undo.
    func testUndoReturnsToTheContentsThatWere() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        func contents() async -> String { await session.current.snapshot.contents }
        let first = await contents()
        try await edit(session, ["project.json": Self.project("After")])
        let second = await contents()
        XCTAssertNotEqual(first, second)
        try await session.save()
        let saved = await contents()
        XCTAssertEqual(saved, second, "a save changes nothing, nor does the id the book gets with it")
        _ = try await session.undo()
        let undone = await contents()
        XCTAssertEqual(undone, first)
        _ = try await session.redo()
        let redone = await contents()
        XCTAssertEqual(redone, second)
        try await edit(session, ["texts/new.md": "New\n"])
        let text = await contents()
        XCTAssertNotEqual(text, second)
        await session.close()
    }

    func testUndoOfAnImportKeepsThePhotoListed() async throws {
        let replays = Box<[BookStep.Direction]>([])
        let session = try await open(try makeBook(), rules: TestRules(replayed: { replays.value.append($0) }))
        let both = "{ \"one\": { \"path\": \"photos/one.jpg\" }, \"two\": { \"path\": \"photos/two.jpg\" } }\n"
        try await edit(session, ["project.json": Self.project("Placed"), "photos.json": both], label: "Import")
        let undone = try await session.undo()
        XCTAssertEqual(replays.value, [.undo])
        XCTAssertEqual(undone?.snapshot.project, Data(Self.project("Before").utf8))
        XCTAssertEqual(undone?.snapshot.photos, Data(both.utf8))
        // One that takes a photo out of the list comes back byte for byte, both ways.
        try await edit(session, ["photos.json": "{}\n"], label: "Remove")
        _ = try await session.undo()
        let redone = try await session.redo()
        XCTAssertEqual(redone?.snapshot.photos, Data("{}\n".utf8))
        XCTAssertEqual(replays.value, [.undo])
        await session.close()
    }

    /// Neither an edit, nor Undo, nor another program takes the book's id away while it is open.
    func testTheBookIDStays() async throws {
        let folder = try makeBook()
        let id = Self.id
        let session = try await open(folder)
        for other in [nil, UUID().uuidString] {
            let commit = try await edit(session, ["project.json": Self.project("Mine \(other ?? "")", id: other)])
            XCTAssertEqual(BookFormat.id(of: commit.snapshot.project), id)
        }
        _ = try await session.undo()
        _ = try await session.undo()
        try await session.save()
        XCTAssertEqual(text(folder, "project.json"), Self.project("Before"))
        for other in [nil, UUID().uuidString] {
            try write(Self.project("Theirs", id: other), folder, "project.json")
            await session.checkOutside()
            let state = await session.current
            XCTAssertNil(state.outsideChange)
            XCTAssertFalse(state.hasUnsavedEdits, "the id is no edit")
            XCTAssertEqual(BookFormat.id(of: state.snapshot.project), id)
            // The next save writes it back, whatever else it saves.
            try await edit(session, ["texts/intro.md": "Edited \(other ?? "")"])
            try await session.save()
            XCTAssertEqual(BookFormat.id(of: try Data(contentsOf: folder.appendingPathComponent("project.json"))), id)
        }
        await session.close()
    }

    /// Half a surrogate pair, which JavaScript reads and writes and Foundation refuses.
    func testWhatJavaScriptWritesIsReadAndKept() async throws {
        let folder = try makeBook()
        for title in ["Cut \\ud83d", "\\ud83d\\ude00", "1e999"] {
            let project = Self.project(title).replacingOccurrences(of: "1.50", with: "1e999")
            try write(project, folder, "project.json")
            let session = try await open(folder)
            let read = await session.current.snapshot.project
            XCTAssertEqual(read, Data(project.utf8))
            let edited = project.replacingOccurrences(of: "photo", with: "text")
            try await edit(session, ["project.json": edited])
            try await session.save()
            XCTAssertEqual(text(folder, "project.json"), edited)
            await session.close()
        }
    }

    func testJSONIsWhatJavaScriptAccepts() {
        for text in ["{}", " { \"a\" : [ ] }\n", "{\"a\":[1,-0.5e+3,{\"b\":null}],\"c\":true}", "{\"\\u0061\":\"x\",\"b\":\"\\\"\"}",
                     "{\"a\":" + String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000) + "}"] {
            XCTAssertNotNil(JSONObject(Data(text.utf8)), String(text.prefix(40)))
        }
        for text in ["", "[]", "1", "{", "{}x", "{,}", "{\"a\"}", "{\"a\":}", "{\"a\":1,}", "{\"a\":01}", "{\"a\":.5}", "{\"a\":+1}", "{\"a\":[1,]}", "{\"a\":[1}",
                     "{\"a\":\"\n\"}", "{\"a\":\"\\x\"}", "{\"a\":\"\\u12\"}", "{\"a\":nul}", "{'a':1}", "{\"a\":1.}", "\u{feff}{}"] {
            XCTAssertNil(JSONObject(Data(text.utf8)), text)
        }
        let object = JSONObject(Data("{\"a\":1,\"\\u0061\":7.0,\"s\":\"\\ud83d\\ude00\\n\"}".utf8))
        XCTAssertEqual(object?.integer("a"), 7, "the last one counts")
        XCTAssertEqual(object?.string("s"), "😀\n")
        for (before, after) in [("{}", "{\"k\":\"v\"}"), ("{\"t\":1}", "{\"t\":1,\"k\":\"v\"}"), ("{ \"x\" : 0, \"t\" : 1 }", "{ \"x\" : 0, \"t\" : 1, \"k\": \"v\" }"),
                                ("{\"k\": 5}", "{\"k\": \"v\"}")] {
            XCTAssertEqual(JSONObject(Data(before.utf8)).map { String(decoding: $0.setting("k", to: "v", after: "t"), as: UTF8.self) }, after)
        }
    }

    // MARK: - Rules that do not answer

    /// No test here waits for time to pass; where one would hang if the store is wrong, it fails after a minute.
    private func soon<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        try await RulesCall<T>.answer(within: 60, body)
    }

    func testRulesThatNeverAnswerAreGivenUpInTime() async throws {
        let folder = try makeBook(), clock = ManualClock(), asked = Box(0)
        let session = try await open(folder, rules: TestRules(hanging: { asked.value += 1 }), patience: 7, saving: clock.savingAndRules)
        try await edit(session, ["project.json": Self.project("Committed")])
        let hanging = try command([:], hangs: true)
        let revision = await session.current.snapshot.revision
        let given = Task { await self.error { try await session.apply(hanging, basedOn: revision) } }
        try await until("the rules are asked") { asked.value == 1 }
        // Waits behind the edit, which it would include. After the limit what was committed is saved.
        let save = Task { try await session.save() }
        try await until("the save waits") { await session.waiting.edits == 1 }
        try await clock.sleeper(for: 7)
        clock.advance(6.9)
        try await clock.only(0.1)
        XCTAssertEqual(text(folder, "project.json"), Self.project("Before"), "given up too soon")
        clock.advance(0.1)
        let late = try await soon { await given.value }
        XCTAssertEqual(late, .rulesSilent)
        _ = try await soon { try await save.value }
        XCTAssertEqual(text(folder, "project.json"), Self.project("Committed"))
        await session.close()
    }

    /// By cancelling the edit, and by closing the book, at once: the time stands still.
    func testRulesThatNeverAnswerAreGivenUpWhenNobodyWaits() async throws {
        let folder = try makeBook(), asked = Box(0)
        let patient = try await open(folder, rules: TestRules(hanging: { asked.value += 1 }), saving: ManualClock().savingAndRules)
        let hanging = try command([:], hangs: true)
        let current = await patient.current.snapshot.revision
        let edit = Task { try await patient.apply(hanging, basedOn: current) }
        try await until("the rules are asked") { asked.value == 1 }
        edit.cancel()
        // Else the next edit would wait behind it for ever.
        do { _ = try await soon { try await edit.value }; return XCTFail("applied") } catch {
            guard error is CancellationError else { return XCTFail("\(error)") }
        }
        try await self.edit(patient, ["project.json": Self.project("Last")])
        let last = await patient.current.snapshot.revision
        let (first, second) = (Task { try await patient.apply(hanging, basedOn: last) }, Task { try await patient.apply(hanging, basedOn: last) })
        try await until("the rules are asked and an edit waits") {
            guard asked.value == 2 else { return false }
            return await patient.waiting.edits == 1
        }
        let save = Task { try await patient.save() }
        try await until("the save waits") { await patient.waiting.edits == 2 }
        let result = try await closes(patient)
        XCTAssertEqual(result, .closed)
        _ = try await soon { try await save.value }
        XCTAssertEqual(text(folder, "project.json"), Self.project("Last"), "a save asked for before the close was dropped")
        for task in [first, second] { await assertThrows(.closed) { try await self.soon { try await task.value } } }
    }

    func testRulesThatDoNotAnswerWhetherABookIsGood() async throws {
        let folder = try makeBook(), locations = self.locations, clock = ManualClock()
        let silent = Box(true), asked = Box(0)
        let rules = TestRules(silent: { asked.value += 1; return silent.value })
        let refused = Task { await self.error { try await BookSession.open(folder, locations: locations, rules: rules, rulesPatience: 7, saving: clock.savingAndRules) } }
        try await until("the rules are asked") { asked.value == 1 }
        try await clock.sleeper(for: 7)
        clock.advance(7)
        let reason = try await soon { await refused.value }
        XCTAssertEqual(reason, .rulesSilent)
        silent.value = false
        let session = try await open(folder, rules: rules, patience: 7, saving: clock.savingAndRules)
        try await edit(session, ["texts/intro.md": "Mine"])
        silent.value = true
        asked.value = 0
        try write(Self.project("Theirs"), folder, "project.json")
        let look = Task { await session.checkOutside() }
        try await until("the rules are asked") { asked.value == 1 }
        try await clock.sleeper(for: 7)
        clock.advance(7)
        try await soon { await look.value }
        var state = await session.current
        XCTAssertNil(state.outsideChange, "silence is no fault of the book")
        XCTAssertEqual(state.snapshot.project, Data(Self.project("Before").utf8))
        try await session.save()
        XCTAssertEqual(text(folder, "texts/intro.md"), "Mine")
        silent.value = false
        await session.checkOutside()
        state = await session.current
        XCTAssertEqual(state.snapshot.project, Data(Self.project("Theirs").utf8))
        await session.close()
    }

    // MARK: - Names

    func testNamesThatDifferOnlyInCase() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        for files: [String: String?] in [["texts/New.md": "a", "texts/new.md": "b"], ["texts/Sub/a.md": "a", "texts/sub/b.md": "b"],
                                         ["texts/caf\u{e9}.md": "a", "texts/CAFE\u{301}.md": "b"], ["texts/a": "a", "texts/a/b.md": "b"], ["texts/old.md/x.md": "x"]] {
            let refused = await error { try await self.edit(session, files) }
            guard case .invalidChange = refused else { XCTFail("\(files.keys) gave \(String(describing: refused))"); continue }
        }
        // A new name for the same text is no collision, whichever way it goes.
        for (from, to) in [("old", "OLD"), ("OLD", "Old")] {
            try await edit(session, ["texts/\(from).md": nil, "texts/\(to).md": "Old\n"])
            try await session.save()
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path + "/texts").sorted(), ["\(to).md", "intro.md"].sorted())
        }
        _ = try await session.undo()
        try await session.save()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path + "/texts").sorted(), ["OLD.md", "intro.md"])
        // A folder that became empty is in nobody's way.
        try await edit(session, ["texts/sub/a.md": "a"])
        try await session.save()
        try await edit(session, ["texts/sub/a.md": nil])
        try await session.save()
        try await edit(session, ["texts/Sub": "a"])
        try await session.save()
        XCTAssertEqual(text(folder, "texts/Sub"), "a")

        // Another program gets there first, where the volume takes one name for the other.
        if try work.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames == true { await session.close(); return }
        for side in [BookSession.Side.mine, .outside] {
            try await edit(session, ["texts/note.md": "Mine"])
            try write("Theirs", folder, "texts/Note.md")
            await assertThrows(.unresolvedConflict(["texts/Note.md", "texts/note.md"])) { try await session.save() }
            let change = await session.current.outsideChange
            _ = try await session.resolve(try XCTUnwrap(change).id, keeping: side)
            try await session.save()
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path + "/texts")
            XCTAssertEqual(names.filter { $0.lowercased() == "note.md" }, [side == .mine ? "note.md" : "Note.md"])
            XCTAssertEqual(text(folder, "texts/note.md") ?? text(folder, "texts/Note.md"), side == .mine ? "Mine" : "Theirs")
            try await edit(session, side == .mine ? ["texts/note.md": nil] : ["texts/Note.md": nil])
            try await session.save()
        }
        await session.close()
    }

    func testUndoKeepsAChangeThatIsNotUndoable() async throws {
        let replays = Box<[BookStep.Direction]>([])
        let session = try await open(try makeBook(), rules: TestRules(replayed: { replays.value.append($0) }))
        try await edit(session, ["project.json": Self.project("Placed"), "photos.json": "{ \"one\": {}, \"two\": {} }"], label: "Place")
        try await edit(session, ["photos.json": "{ \"one\": {}, \"two\": { \"located\": true } }"], label: "Locate", undoable: false)
        let label = await session.current.history.undo
        XCTAssertEqual(label, "Place")
        let undone = try await session.undo()
        XCTAssertEqual(replays.value, [.undo])
        XCTAssertEqual(undone?.snapshot.project, Data(Self.project("Before").utf8))
        XCTAssertTrue(String(decoding: undone!.snapshot.photos, as: UTF8.self).contains("located"))
        let redone = try await session.redo()
        XCTAssertEqual(replays.value, [.undo, .redo])
        XCTAssertEqual(redone?.snapshot.project, Data(Self.project("Placed").utf8))
        await session.close()
    }

    func testHistoryIsBounded() async throws {
        let session = try await open(try makeBook())
        for number in 1...105 { try await edit(session, ["project.json": Self.project("\(number)")]) }
        var steps = 0
        while try await session.undo() != nil { steps += 1 }
        XCTAssertEqual(steps, 100)
        let project = await session.current.snapshot.project
        XCTAssertEqual(project, Data(Self.project("5").utf8))
        await session.close()
    }

    func testAStaleEditIsRejectedAndEditsTakeTurns() async throws {
        let session = try await open(try makeBook())
        let start = await session.current.snapshot.revision
        try await edit(session, ["project.json": Self.project("Newer")])
        await assertThrows(.staleRevision) { try await session.apply(self.command(["project.json": Self.project("Stale")]), basedOn: start) }
        var project = await session.current.snapshot.project
        XCTAssertEqual(project, Data(Self.project("Newer").utf8))

        // Chosen against the same revision and sent at once: one is carried out, whichever comes first.
        let revision = await session.current.snapshot.revision
        let commands = try (0..<8).map { _ in try command([:], append: ["project.json": "\n"], delay: 1_000_000) }
        let done = await withTaskGroup(of: Bool.self) { group in
            for command in commands { group.addTask { (try? await session.apply(command, basedOn: revision)) != nil } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        XCTAssertEqual(done, 1)
        project = await session.current.snapshot.project
        XCTAssertEqual(project, Data((Self.project("Newer") + "\n").utf8))
        await session.close()
    }

    func testAChangeTheStoreMustNotWriteLeavesTheBook() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        let before = await session.current.snapshot.revision
        for files: [String: String?] in [["../outside.md": "x"], ["texts/../project.json": "x"], ["/tmp/x": "x"], ["template/index.tsx": "x"],
                                         ["texts/.imageflow-write-x.tmp": "x"], ["project.json": nil], ["project.json": "{"],
                                         ["project.json": Self.project("Future", version: 8)], ["photos.json": "[]"],
                                         ["texts/INTRO.md": "x"], ["texts/large.md": String(repeating: "x", count: 5 << 20 + 1)]] {
            let refused = await error { try await self.edit(session, files) }
            guard case .invalidChange = refused else { XCTFail("\(files.keys) gave \(String(describing: refused))"); continue }
        }
        let state = await session.current
        XCTAssertEqual(state.snapshot.revision, before)
        XCTAssertFalse(state.hasUnsavedEdits)
        await session.close()
    }

    func testWhatIsNoBookIsRefusedAndLeftAlone() async throws {
        let folder = try makeBook()
        await assertThrows(.notABook("There is nothing at \(work.path)/None.")) { try await self.open(self.work.appendingPathComponent("None")) }
        await assertThrows(.notABook("project.json is not a folder.")) { try await self.open(folder.appendingPathComponent("project.json")) }
        await assertThrows(.notABook("Missing book file: project.json.")) { try await self.open(self.work) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: locations.books.path), "state for a folder that is no book")

        for (project, expected) in [(Self.project("Future", version: 8), BookError.newerFormat(8)),
                                    ("{ \"schemaVersion\": 1", .unreadable(file: "project.json", reason: "It contains invalid JSON.")),
                                    ("{ \"schemaVersion\": 1 }", .unreadable(file: "project.json", reason: "It does not hold a book."))] {
            try write(project, folder, "project.json")
            await assertThrows(expected) { try await self.open(folder) }
            XCTAssertEqual(text(folder, "project.json"), project)
        }
        XCTAssertEqual(BookError.newerFormat(8).localizedDescription, "This book was saved by a newer version of ImageFlow (book format 8; "
            + "this version reads formats up to 7). Update ImageFlow to open it. The book was not changed.")

        try write(Self.project("rules-refuse"), folder, "project.json")
        do { _ = try await open(folder); XCTFail("opened") } catch { XCTAssertTrue(error is TestRules.Refused) }

        // A link out of the book is not followed; one inside it is, as in Electron.
        try write(Self.project("Elsewhere"), work, "elsewhere.json")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("project.json"))
        symlink("../elsewhere.json", folder.appendingPathComponent("project.json").path)
        await assertThrows(.unreadable(file: "project.json", reason: "It points outside the book folder.")) { try await self.open(folder) }
        unlink(folder.appendingPathComponent("project.json").path)
        try write(Self.project("Linked"), folder, "real.json")
        symlink("real.json", folder.appendingPathComponent("project.json").path)
        let session = try await open(folder)
        try await edit(session, ["project.json": Self.project("Saved")])
        try await session.save()
        XCTAssertEqual(text(folder, "project.json"), Self.project("Saved"))
        XCTAssertEqual(text(folder, "real.json"), Self.project("Linked"))
        await session.close()
    }

    func testOneWriterAtATimeAndReadersThatWriteNothing() async throws {
        let folder = try makeBook()
        let before = try contents(folder)
        let reader = try await open(folder, access: .readOnly)
        XCTAssertFalse(FileManager.default.fileExists(atPath: locations.books.path))
        await assertThrows(.readOnly) { try await self.edit(reader, ["texts/intro.md": "x"]) }
        await assertThrows(.readOnly) { try await reader.save() }

        let writer = try await open(folder)
        await assertThrows(.alreadyOpen) { try await self.open(folder) }
        // A copy is another book.
        let copy = work.appendingPathComponent("Copy.imageflow")
        try FileManager.default.copyItem(at: folder, to: copy)
        let other = try await open(copy)
        await assertThrows(.alreadyOpen) { try await self.open(folder) }
        await writer.close()
        await assertThrows(.closed) { try await self.edit(writer, ["texts/intro.md": "x"]) }
        let next = try await open(folder)
        for session in [reader, other, next] { await session.close() }
        XCTAssertEqual(try contents(folder), before)
    }

    /// The name Electron files a book's state under (desktop/source-identity.ts), by the commands it asks.
    func testElectronsStateIsFound() throws {
        func run(_ tool: String, _ arguments: [String]) throws -> String {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: output, as: UTF8.self)
        }
        for folder in [try makeBook(), repository] {
            let device = try XCTUnwrap(run("/bin/df", ["-P", folder.path]).split(separator: "\n").last?.split(separator: " ").first)
            let info = try run("/usr/sbin/diskutil", ["info", "-plist", String(device)])
            let plist = try PropertyListSerialization.propertyList(from: Data(info.utf8), format: nil) as? [String: Any]
            let volume = try XCTUnwrap(plist?["VolumeUUID"] as? String).lowercased()
            let file = try BookFiles.info(folder.path)
            XCTAssertEqual(try FolderIdentity.electronKey(of: folder.path), "volume-\(volume)-\(file.st_ino)-\(nanoseconds(file.st_birthtimespec))")
            XCTAssertEqual(FolderIdentity(electronKey: try FolderIdentity.electronKey(of: folder.path)), try FolderIdentity(folder.path))
        }
    }
}
