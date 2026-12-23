import XCTest
@testable import ImageFlowBook

/// What becomes of the session's own saves when the process ends in them, or another program writes at the same time.
final class BookBackgroundTests: BookTestCase {
    // MARK: - A process that ends

    /// Two saves of the session's own, with edits before, between and during them. What a crash leaves at each step is opened as the
    /// next launch would: it is a whole revision, and none before the last that was called safe.
    /// Without the full run, only for every kind of change at once and the same name in another case.
    func testACrashAtAnyStepOfASaveOfItsOwnLeavesAWholeRevision() async throws {
        for index in BookSaveTests.edits.indices where isFullRun || [2, 4].contains(index) {
            let folder = try makeBook("\(index).imageflow"), id = Self.id, clock = ManualClock()
            let session = try await open(folder, saving: clock.saving)
            let states = Listener(session.durability)
            let crashes = Box<[(save: Int, step: SaveStep, URL, BookLocations)]>([]), saves = Box(0)
            @Sendable func crash(_ step: SaveStep) throws {
                let (copy, places) = try afterACrash(of: folder, id: id, number: index * 1000 + crashes.value.count)
                crashes.value.append((saves.value, step, copy, places))
            }
            let gate = Gate { $0 == .replaced("project.json") || $0 == .replaced("texts/intro.md") || $0 == .replaced("texts/old.md") }
            await session.setProbe { step in
                if step == .checked { saves.value += 1 }
                try crash(step)
                try gate.probe(step)
            }
            var whole = [await session.current.snapshot.documents]
            try await edit(session, ["texts/other.md": "Never on disk by itself"])
            whole.append(try await edit(session, BookSaveTests.edits[index].files).snapshot.documents)
            // With edits that no save has begun to write.
            try crash(.noted)
            try await clock.sleeper(for: 0.3)
            clock.advance(0.3)
            _ = try await gate.next()
            // The next edits come while the first save is half done.
            whole.append(try await edit(session, ["project.json": Self.project("Second"), "photos.json": "{ \"three\": {} }", "texts/late.md": "Late"]).snapshot.documents)
            gate.open()
            let firstSafe = try await states.first { $0.durable != nil && $0.writing == nil && saves.value == 1 && $0.current != $0.durable && $0.pending.contains("texts/late.md") && !$0.pending.contains("texts/other.md") }
            XCTAssertTrue(firstSafe.hasUnsavedEdits)
            try await clock.sleeper(for: 0.3)
            clock.advance(0.3)
            _ = try await states.first { $0.pending == [] && $0.durable == $0.current && saves.value == 2 }
            await session.close()

            XCTAssertEqual(saves.value, 2)
            XCTAssertGreaterThan(crashes.value.count, 20)
            for (save, step, copy, places) in crashes.value {
                let there = "\(BookSaveTests.edits[index].name), save \(save), \(step)"
                let reopened = try await BookSession.open(copy, locations: places, rules: TestRules())
                let state = await reopened.current
                XCTAssertEqual(reopened.openNotices, [], there)
                let isBefore: Bool
                switch step {
                case .checked, .staged, .recording: isBefore = true
                // The first save is of these files and one more, so it has a record, as the second has.
                case .looked: isBefore = false
                default: isBefore = false
                }
                XCTAssertEqual(state.snapshot.documents, whole[isBefore ? save - 1 : save], there)
                // Undo is kept in memory only.
                XCTAssertEqual(state.history, BookHistoryState(undo: nil, redo: nil), there)
                XCTAssertEqual(state.durability.durable, state.snapshot.revision)
                await reopened.close()
                XCTAssertEqual(try contents(copy).keys.filter { $0.contains(".tmp") }, [], there)
            }
        }
    }

    /// The process ends again while the next launch finishes the save.
    func testACrashWhileASaveIsFinished() async throws {
        let folder = try makeBook(), id = Self.id, clock = ManualClock()
        let session = try await open(folder, saving: clock.saving)
        let crash = Box<(URL, BookLocations)?>(nil)
        await session.setProbe { [self] in if $0 == .replaced("texts/intro.md") { crash.value = try afterACrash(of: folder, id: id, number: 0) } }
        let edited = try await edit(session, BookSaveTests.edits[2].files)
        await session.close()
        let (half, places) = try XCTUnwrap(crash.value)
        let state = try XCTUnwrap(try StateFolder(existing: BookClaim.url(id, places)))
        XCTAssertNotEqual(try BookDisk.read(half).documents, edited.snapshot.documents)
        let again = Box<[(SaveStep, URL, BookLocations)]>([])
        let saver = BookSaver(folder: half.path, state: state) { [self] step in
            // As `afterACrash`, of the crashed book.
            let copy = work.appendingPathComponent("again-\(again.value.count).imageflow", isDirectory: true)
            let books = places.books.deletingLastPathComponent().appendingPathComponent("again-\(again.value.count)")
            try FileManager.default.copyItem(at: half, to: copy)
            try FileManager.default.copyItem(at: places.books, to: books)
            let there = try XCTUnwrap(try StateFolder(existing: BookClaim.url(id, BookLocations(books: books))))
            var home = try XCTUnwrap(try BookHome.read(there))
            (home.path, home.folder) = (copy.path, try FolderIdentity(copy.path))
            try home.write(there.path)
            again.value.append((step, copy, BookLocations(books: books)))
        }
        XCTAssertEqual(try saver.recover(), [])
        XCTAssertGreaterThan(again.value.count, 6)
        for (step, copy, places) in again.value {
            let reopened = try await BookSession.open(copy, locations: places, rules: TestRules())
            let documents = await reopened.current.snapshot.documents
            XCTAssertEqual(documents, edited.snapshot.documents, "\(step)")
            await reopened.close()
        }
    }

    // MARK: - Another program at the same time

    private struct Race { let session: BookSession, clock: ManualClock, states: Listener<BookDurability>, events: Listener<BookEvent> }
    private func race(_ folder: URL) async throws -> Race {
        let clock = ManualClock(), session = try await open(folder, saving: clock.saving)
        return Race(session: session, clock: clock, states: Listener(session.durability), events: Listener(session.events))
    }
    private func rest(_ race: Race) async throws {
        try await race.clock.sleeper(for: 0.3)
        race.clock.advance(0.3)
    }
    @Sendable private static func conflict(_ event: BookEvent) -> Bool { if case .conflict = event { return true } else { return false } }

    /// The other program changes a file with edits, before the save, or at a step of it up to the exchange of that file. Its version stays
    /// on disk, the session's in memory, and nothing more is saved until the user has decided.
    func testAnOutsideChangeOfAnEditedFileBeforeItIsReplaced() async throws {
        for step in [nil, SaveStep.checked, .staged("project.json"), .recording, .recorded, .exchanged("photos.json"), .replaced("photos.json")] {
            for side in [BookSession.Side.mine, .outside] {
                let there = "\(step.map { "\($0)" } ?? "before"), \(side)"
                let folder = try makeBook("\(UUID().uuidString).imageflow"), race = try await race(folder), session = race.session
                let mine = Self.project("Mine")
                try await edit(session, ["project.json": mine, "photos.json": "{ \"two\": {} }"])
                let gate = Gate { $0 == step }
                var newest = mine
                if step == nil { try write(Self.project("Theirs"), folder, "project.json") } else { await session.setProbe(gate.probe) }
                try await rest(race)
                if step != nil {
                    _ = try await gate.next()
                    try write(Self.project("Theirs"), folder, "project.json")
                    // And an edit that the save knows nothing of.
                    newest = Self.project("Mine, later")
                    try await edit(session, ["project.json": newest])
                    gate.open()
                }
                _ = try await race.events.first(where: Self.conflict)
                let blocked = try await race.states.first { $0.problem == .unresolvedConflict(["photos.json", "project.json"]) && $0.writing == nil }
                XCTAssertNil(blocked.durable, there)
                XCTAssertTrue(blocked.hasUnsavedEdits, there)
                XCTAssertEqual(text(folder, "project.json"), Self.project("Theirs"), there)
                XCTAssertEqual(text(folder, "photos.json"), Self.photos, "\(there): half of the save stayed")
                XCTAssertEqual(try contents(folder).keys.filter { $0.contains(".tmp") }, [], there)
                XCTAssertNil(try pending(), there)
                // More edits are taken, and none is saved.
                try await edit(session, ["texts/intro.md": "More"])
                try await race.clock.only()
                var state = await session.current
                XCTAssertEqual(state.snapshot.project, Data(newest.utf8), there)
                let change = try XCTUnwrap(state.outsideChange)
                XCTAssertNil(change.problem)

                _ = try await session.resolve(change.id, keeping: side)
                let decided = await session.current.snapshot.revision
                try await rest(race)
                _ = try await race.states.first { $0.durable == decided && !$0.hasUnsavedEdits }
                XCTAssertEqual(text(folder, "project.json"), side == .mine ? newest : Self.project("Theirs"), there)
                XCTAssertEqual(text(folder, "texts/intro.md"), "More", there)
                if side == .outside {
                    // What the user gave up is a step of Undo away.
                    _ = try await session.undo()
                    state = await session.current
                    XCTAssertEqual(state.snapshot.project, Data(newest.utf8), there)
                    XCTAssertTrue(state.hasUnsavedEdits, there)
                }
                await session.close()
                let said = await race.events.rest()
                XCTAssertEqual(said.filter(Self.conflict).count, 1, there)
                XCTAssertFalse(said.contains { if case .saveFailed = $0 { return true } else { return false } }, "\(there): \(said)")
            }
        }
    }

    /// The other program writes a file that this save has replaced already. The edit was on disk, and theirs is a later version of it.
    func testAnOutsideChangeAfterTheFileIsReplaced() async throws {
        for later in [false, true] {
            let folder = try makeBook("\(later).imageflow"), race = try await race(folder), session = race.session
            let gate = Gate { $0 == .replaced("project.json") }
            await session.setProbe(gate.probe)
            try await edit(session, ["project.json": Self.project("Mine"), "texts/intro.md": "Mine"])
            try await rest(race)
            _ = try await gate.next()
            try write(Self.project("Theirs"), folder, "project.json")
            if later { try await edit(session, ["project.json": Self.project("Mine, later")]) }
            gate.open()
            if later {
                // The next save finds it, or the look that the system asks for; here it is the save.
                _ = try await race.states.first { $0.writing == nil && $0.pending == ["project.json"] }
                try await rest(race)
                _ = try await race.events.first(where: Self.conflict)
                XCTAssertEqual(text(folder, "project.json"), Self.project("Theirs"))
                let state = await session.current
                XCTAssertEqual(state.snapshot.project, Data(Self.project("Mine, later").utf8))
                XCTAssertNil(state.durability.durable)
                await session.abandon()
                XCTAssertEqual(text(folder, "project.json"), Self.project("Theirs"))
            } else {
                _ = try await race.states.first(from: 1) { !$0.hasUnsavedEdits }
                await session.checkOutside()
                let state = await session.current
                XCTAssertNil(state.outsideChange)
                XCTAssertEqual(state.snapshot.project, Data(Self.project("Theirs").utf8))
                XCTAssertEqual(state.history, BookHistoryState(undo: nil, redo: nil, shortened: true), "Undo would write over their version")
                XCTAssertEqual(state.durability.durable, state.snapshot.revision)
                await session.close()
                let said = await race.events.rest()
                XCTAssertEqual(said, [.reloaded(state.snapshot.revision, paths: ["project.json"])])
                XCTAssertEqual(text(folder, "project.json"), Self.project("Theirs"))
            }
        }
    }

    /// Files without edits are taken in, whenever they change, and the save goes its way.
    func testAnOutsideChangeOfAnotherFile() async throws {
        for step in [nil, SaveStep.checked, .recorded, .replaced("photos.json"), .synced] {
            let there = step.map { "\($0)" } ?? "before"
            let folder = try makeBook("\(UUID().uuidString).imageflow"), race = try await race(folder), session = race.session
            let edited = try await edit(session, ["project.json": Self.project("Mine"), "photos.json": "{ \"two\": {} }"])
            let gate = Gate { $0 == step }
            if step == nil {
                try write("Theirs", folder, "texts/intro.md")
                // The look comes before the save: no revision is on disk until the next one.
                await session.checkOutside()
                let state = await session.current
                XCTAssertNil(state.durability.durable)
                XCTAssertEqual(state.durability.pending, ["photos.json", "project.json"])
                XCTAssertNotEqual(state.snapshot.revision, edited.snapshot.revision)
            } else { await session.setProbe(gate.probe) }
            try await rest(race)
            if step != nil {
                _ = try await gate.next()
                try write("Theirs", folder, "texts/intro.md")
                gate.open()
            }
            _ = try await race.states.first(from: 1) { !$0.hasUnsavedEdits && $0.durable != nil }
            await session.checkOutside()
            let state = await session.current
            XCTAssertEqual(state.durability.durable, state.snapshot.revision, there)
            XCTAssertEqual(try BookDisk.read(folder).documents, state.snapshot.documents, there)
            XCTAssertEqual(text(folder, "texts/intro.md"), "Theirs", there)
            XCTAssertEqual(text(folder, "project.json"), Self.project("Mine"), there)
            XCTAssertEqual(state.history.undo, "Edit", there)
            await session.close()
        }
    }

    /// The change is seen before the save's time has come. The save does not come, until the conflict is over.
    func testAConflictHoldsBackTheSaveThatWasPlanned() async throws {
        let folder = try makeBook(), race = try await race(folder), session = race.session
        try await edit(session, ["texts/intro.md": "Mine"])
        try await race.clock.only(0.3, 2)
        try write("Theirs", folder, "texts/intro.md")
        await session.checkOutside()
        try await race.clock.only()
        XCTAssertEqual(text(folder, "texts/intro.md"), "Theirs")
        // The other program takes its change back.
        try write("Hello\n", folder, "texts/intro.md")
        await session.checkOutside()
        try await rest(race)
        _ = try await race.states.first(from: 1) { !$0.hasUnsavedEdits }
        XCTAssertEqual(text(folder, "texts/intro.md"), "Mine")
        await session.close()
        let said = await race.events.rest()
        XCTAssertEqual(said.count, 2)
        XCTAssertEqual(said.last, .conflictEnded)
    }

    /// An edit is computed on the book it was made for, although a change from outside is found meanwhile.
    func testAnEditBeingComputedIsNotMixedWithAnOutsideChange() async throws {
        let folder = try makeBook(), rules = HeldRules()
        let session = try await open(folder, rules: rules, saving: ManualClock().timed(.onRequest))
        let opened = await session.current.snapshot
        let edit = Task { try await session.apply(self.command([:], append: ["texts/intro.md": "Mine"]), basedOn: opened.revision) }
        _ = try await rules.computing.next()
        try write(Self.project("Theirs"), folder, "project.json")
        let look = Task { await session.checkOutside() }
        // The change is read and found good. It has every chance to be taken in too early.
        _ = try await rules.validated.first { $0.documents["project.json"] == Data(Self.project("Theirs").utf8) }
        for _ in 1...200 { _ = await session.current; await Task.yield() }
        rules.computing.open()
        let commit = try await edit.value
        XCTAssertEqual(commit.before.revision, opened.revision)
        XCTAssertEqual(commit.snapshot.project, opened.project)
        await look.value
        let documents = await session.current.snapshot.documents
        XCTAssertEqual(documents["texts/intro.md"], Data("Hello\nMine".utf8))
        XCTAssertEqual(documents["project.json"], Data(Self.project("Theirs").utf8))
        await session.close()
    }
}

/// `TestRules` that stop before they answer to an edit.
private struct HeldRules: BookRules {
    let computing = Gate()
    let validated: Listener<BookSnapshot>
    private let report: AsyncStream<BookSnapshot>.Continuation
    init() {
        let (stream, report) = AsyncStream<BookSnapshot>.makeStream()
        (validated, self.report) = (Listener(stream), report)
    }
    func validate(_ book: BookSnapshot) async throws { report.yield(book) }
    func apply(_ commands: Data, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        try await offMain { try computing.probe(.checked) }
        return try await TestRules().apply(commands, to: book, context: context)
    }
    func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        BookChange(edits: step.edits(direction), label: step.label)
    }
}
