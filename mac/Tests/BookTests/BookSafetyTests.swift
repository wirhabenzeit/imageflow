import XCTest
@testable import ImageFlowBook

/// What the session says is safe is, what it cannot save it says, and what another program writes is not lost.
final class BookSafetyTests: BookTestCase {
    private struct Open { let session: BookSession, clock: ManualClock, states: Listener<BookDurability>, events: Listener<BookEvent> }
    private func opened(_ folder: URL, rules: any BookRules = TestRules()) async throws -> Open {
        let clock = ManualClock(), session = try await open(folder, rules: rules, saving: clock.saving)
        return Open(session: session, clock: clock, states: Listener(session.durability), events: Listener(session.events))
    }

    /// Lets others run until something is so.
    private func until(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(20)
        while await !condition() {
            if ContinuousClock.now > end { return try XCTUnwrap(nil as Void?, "never: \(what)", file: file, line: line) }
            await Task.yield()
        }
    }

    /// Closes a book, which is not to wait for the clock: it stands still.
    private func closes(_ session: BookSession) async throws -> BookCloseResult {
        try await RulesCall<BookCloseResult>.answer(within: 20) { await session.close() }
    }

    // MARK: - Failures that nobody hears

    /// The caller is gone when the save fails, and so is the one that asked to close.
    func testAFailureAfterTheCallerGaveUpIsAnEvent() async throws {
        for closes in [false, true] {
            let folder = try makeBook("\(closes).imageflow"), book = try await opened(folder), session = book.session
            let gate = Gate { $0 == .checked }
            await session.setProbe(gate.probe)
            try await edit(session, ["texts/intro.md": "Edited"])
            let caller = Task { () -> BookError? in
                guard closes else { return await self.error { try await session.save(within: 3) } }
                if case .notSaved(let reason) = await session.close(within: 3) { return reason } else { return nil }
            }
            _ = try await gate.next()
            try await book.clock.sleeper(for: 3)
            book.clock.advance(3)
            let answer = await caller.value
            XCTAssertEqual(answer, .stillSaving)
            XCTAssertEqual(book.events.all, [])
            gate.release(failing: noSpace)
            _ = try await book.events.first { $0 == .saveFailed(.diskFull) }
            await session.setProbe { if $0 == .checked { throw noSpace } }
            // Said once.
            try await book.clock.sleeper(for: 2)
            book.clock.advance(2)
            try await book.clock.sleeper(for: 5)
            XCTAssertEqual(book.events.all, [.saveFailed(.diskFull)])
        }
    }

    /// Who was told by `save` is not told again.
    func testAFailureThatACallerHeardIsNoEvent() async throws {
        let book = try await opened(try makeBook()), session = book.session
        await session.setProbe { if $0 == .checked { throw noSpace } }
        try await edit(session, ["texts/intro.md": "Edited"])
        await assertThrows(.diskFull) { try await session.save(within: 3) }
        try await book.clock.sleeper(for: 2)
        book.clock.advance(2)
        try await book.clock.sleeper(for: 5)
        XCTAssertEqual(book.events.all, [])
    }

    // MARK: - A save that ended half-way

    /// Replaces project.json and can then neither go on nor back.
    private func interrupt(_ book: Open, _ folder: URL, _ files: [String: String?]) async throws {
        await book.session.setProbe { step in
            guard step == .replaced("project.json") else { return }
            chmod(folder.path, 0o555)
            throw Injected()
        }
        try await edit(book.session, files)
        let failure = await error { try await book.session.save() }
        guard case .saveInterrupted? = failure else { throw Injected() }
        XCTAssertEqual(text(folder, "project.json"), files["project.json"])
        await book.session.setProbe { _ in }
    }

    /// The system reports the change, which is the session's own.
    func testAHalfDoneSaveIsNotAnotherProgramsChange() async throws {
        try XCTSkipUnless(keepsPermissions(), "the disk cannot be made to refuse")
        for several in [false, true] {
            let folder = try makeBook("\(several).imageflow")
            var files: [String: String?] = ["project.json": Self.project("One")]
            if several { files["texts/intro.md"] = "One" }
            let book = try await opened(folder), session = book.session
            try await interrupt(book, folder, files)
            let two = try await edit(session, ["project.json": Self.project("Two")])
            await session.checkOutside()
            let state = await session.current
            XCTAssertNil(state.outsideChange)
            XCTAssertTrue(state.hasUnsavedEdits)
            chmod(folder.path, 0o755)
            try await book.clock.only(2)
            book.clock.advance(2)
            _ = try await book.states.first { $0.durable == two.snapshot.revision && !$0.hasUnsavedEdits }
            XCTAssertEqual(try BookDisk.read(folder).documents, two.snapshot.documents)
            // Nor is there anything to say, least of all where the record is.
            XCTAssertEqual(book.events.all, [])
        }
    }

    /// What such a save put in place was perhaps not flushed. It is before it is called safe.
    func testAHalfDoneSaveIsFlushedBeforeItIsSafe() async throws {
        try XCTSkipUnless(keepsPermissions(), "the disk cannot be made to refuse")
        for looks in [false, true] {
            let folder = try makeBook("\(looks).imageflow"), book = try await opened(folder), session = book.session
            try await interrupt(book, folder, ["project.json": Self.project("One")])
            if looks { await session.checkOutside() }
            let before = await session.current.durability
            XCTAssertNotEqual(before.durable, before.current)
            chmod(folder.path, 0o755)
            let flushed = Box<[String]>([])
            let saved = try await BookFiles.$flushed.withValue({ flushed.value.append($0) }) { try await session.save() }
            XCTAssertEqual(saved, before.current)
            for path in ["/project.json", ""] { XCTAssertTrue(flushed.value.contains(folder.path + path), "\(flushed.value)") }
        }
    }

    /// The same after a crash, when all files are in place and only the record is left: it goes last.
    func testACrashedSaveIsFlushedBeforeItsRecordGoes() async throws {
        let folder = try makeBook()
        try await visit(folder)
        let state = try XCTUnwrap(try StateFolder(existing: try stateFolder()))
        _ = try PendingSave.publish([FileChange(path: "project.json", before: Data(Self.project("Before").utf8), after: Data(Self.project("Saved").utf8)),
                                     FileChange(path: "texts/a/new.md", before: nil, after: Data("New".utf8)),
                                     FileChange(path: "texts/old.md", before: Data("Old\n".utf8), after: nil)], slots: [:], state: state)
        try write(Self.project("Saved"), folder, "project.json")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("texts/a"), withIntermediateDirectories: true)
        try write("New", folder, "texts/a/new.md")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("texts/old.md"))
        let flushed = Box<[String]>([])
        let notices = try BookFiles.$flushed.withValue({ flushed.value.append($0) }) { try BookSaver(folder: folder.path, state: state).recover() }
        XCTAssertEqual(notices, [])
        XCTAssertEqual(flushed.value.last, state.path)
        XCTAssertEqual(Set(flushed.value.dropLast()), Set(["", "/project.json", "/texts", "/texts/a", "/texts/a/new.md"].map { folder.path + $0 }))
    }

    /// What finishing a save has done is told, although the folder cannot be read after it.
    func testWhatWasSetAsideIsToldAlsoWhenTheFolderCannotBeRead() async throws {
        try XCTSkipUnless(keepsPermissions(), "the disk cannot be made to refuse")
        let folder = try makeBook(), book = try await opened(folder), session = book.session
        try await interrupt(book, folder, ["project.json": Self.project("One"), "texts/intro.md": "One"])
        chmod(folder.path, 0o755)
        try write("Theirs", folder, "texts/intro.md")
        chmod(folder.path + "/photos", 0)
        let failure = await error { try await session.save() }
        chmod(folder.path + "/photos", 0o755)
        guard case .unreadable? = failure else { return XCTFail("\(String(describing: failure))") }
        _ = try await book.events.first { if case .notice(.saveSetAside(["texts/intro.md"], _)) = $0 { return true } else { return false } }
        await assertThrows(.unresolvedConflict(["texts/intro.md"])) { try await session.save() }
    }

    // MARK: - Books that are only in memory

    /// Without an edit, too, the last good book is lost with the session.
    func testABookWhoseManifestIsBrokenIsNotClosed() async throws {
        let folder = try makeBook(), book = try await opened(folder), session = book.session
        try write("{ \"schemaVersion\": 1, \"ti", folder, "project.json")
        await session.checkOutside()
        let now = await session.current.durability, both = ["photos.json", "project.json"]
        XCTAssertEqual(now, BookDurability(current: now.current, durable: nil, writing: nil, pending: both, hasUnsavedEdits: true, problem: .unresolvedConflict(both)))
        var result = await session.close()
        XCTAssertEqual(result, .notSaved(.unresolvedConflict(both)))
        let change = await session.current.outsideChange
        _ = try await session.resolve(try XCTUnwrap(change).id, keeping: .mine)
        result = await session.close()
        XCTAssertEqual(result, .closed)
        XCTAssertEqual(text(folder, "project.json"), Self.project("Before"))
    }

    func testABookWhoseFolderIsGoneIsNotClosed() async throws {
        for looks in [true, false] {
            let folder = try makeBook("\(looks).imageflow"), book = try await opened(folder), session = book.session
            let reader = try await open(folder, access: .readOnly)
            try FileManager.default.removeItem(at: folder)
            if looks {
                await session.checkOutside()
                let state = await session.current, now = state.durability
                XCTAssertEqual(now, BookDurability(current: now.current, durable: nil, writing: nil, pending: state.snapshot.documents.keys.sorted(),
                                                   hasUnsavedEdits: true, problem: .missing))
            }
            var result = await session.close()
            XCTAssertEqual(result, .notSaved(.missing), looks ? "it was known" : "nobody had looked yet")
            _ = try await book.events.first { $0 == .missing }
            // To write it elsewhere, and then to let go.
            _ = try await session.rescue(to: work.appendingPathComponent("Rescued \(looks).imageflow", isDirectory: true))
            await session.abandon()
            result = await session.close()
            XCTAssertEqual(result, .abandoned)
            result = await reader.close()
            XCTAssertEqual(result, .closed)
        }
    }

    // MARK: - Closing

    /// Someone else drops the edits while the book is being closed. The limit is not waited for twice.
    func testClosingSaysThatTheEditsWereDropped() async throws {
        for end in ["fails", "ends", "hangs"] {
            let folder = try makeBook(end + ".imageflow"), book = try await opened(folder), session = book.session
            let gate = Gate { $0 == .checked }
            await session.setProbe(gate.probe)
            try await edit(session, ["texts/intro.md": "Edited"])
            let closing = Task { await session.close(within: 7) }
            _ = try await gate.next()
            try await book.clock.sleeper(for: 7)
            let abandoned = Task { await session.abandon(within: 60) }
            try await book.clock.sleeper(for: 60)
            switch end {
            case "fails": gate.release(failing: noSpace)
            case "ends": gate.release()
            default: book.clock.advance(7)
            }
            let result = try await RulesCall<BookCloseResult>.answer(within: 20) { await closing.value }
            XCTAssertEqual(result, end == "ends" ? .closed : .abandoned, end)
            XCTAssertEqual(text(folder, "texts/intro.md"), end == "ends" ? "Edited" : "Hello\n", end)
            if end == "hangs" { gate.release() }
            await abandoned.value
        }
    }

    /// A look at the folder waits for another program, or for rules that hang. There is nothing to save, so nobody has to wait for it.
    func testAnUneditedBookClosesWhateverHoldsItUp() async throws {
        let folder = try makeBook(), id = Self.id
        let holding = DispatchSemaphore(value: 0)
        let (inside, entered) = AsyncStream<Void>.makeStream()
        var book = try await opened(folder)
        DispatchQueue.global().async {
            NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: nil) { _ in entered.yield(); holding.wait() }
        }
        for await _ in inside { break }
        let first = book.session
        let look = Task { await first.checkOutside() }
        try await until("it waits") { await first.waitsForOthers }
        var result = try await closes(first)
        XCTAssertEqual(result, .closed)
        await look.value
        holding.signal()

        let hangs = Box(false), asked = Box(false)
        var rules = TestRules()
        rules.silent = { asked.value = hangs.value; return hangs.value }
        book = try await opened(folder, rules: rules)
        let second = book.session
        hangs.value = true
        try write(Self.project("Theirs", id: id), folder, "project.json")
        let other = Task { await second.checkOutside() }
        try await until("the rules are asked") { asked.value }
        result = try await closes(second)
        XCTAssertEqual(result, .closed)
        await other.value
        hangs.value = false
        try await open(folder).close()
    }

    /// With an edit it has to wait, but not longer than it was told.
    func testAnEditedBookThatIsHeldUpIsNotClosed() async throws {
        let folder = try makeBook(), book = try await opened(folder), session = book.session
        let holding = DispatchSemaphore(value: 0)
        let (inside, entered) = AsyncStream<Void>.makeStream()
        DispatchQueue.global().async {
            NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: nil) { _ in entered.yield(); holding.wait() }
        }
        for await _ in inside { break }
        try await edit(session, ["texts/intro.md": "Edited"])
        async let closing = session.close(within: 7)
        try await until("it waits") { await session.waitsForOthers }
        try await book.clock.sleeper(for: 7)
        book.clock.advance(7)
        var result = await closing
        XCTAssertEqual(result, .notSaved(.stillSaving))
        holding.signal()
        result = await session.close()
        XCTAssertEqual(result, .closed)
        XCTAssertEqual(text(folder, "texts/intro.md"), "Edited")
    }

    /// Who opened the book has let go of it before the edit was saved.
    func testASessionThatNobodyHoldsSavesItsEdits() async throws {
        let folder = try makeBook(), clock = ManualClock()
        weak var watched: BookSession?
        var events: Listener<BookEvent>?
        do {
            let session = try await BookSession.open(folder, locations: locations, rules: TestRules(), saving: clock.saving)
            (watched, events) = (session, Listener(session.events))
            try await edit(session, ["texts/intro.md": "Edited"])
        }
        try await clock.sleeper(for: 0.3)
        XCTAssertNotNil(watched)
        clock.advance(0.3)
        // The streams end with the session.
        let rest = try XCTUnwrap(events)
        let said = try await RulesCall<[BookEvent]>.answer(within: 20) { await rest.rest() }
        XCTAssertEqual(said, [])
        try await until("it is gone") { watched == nil }
        XCTAssertEqual(text(folder, "texts/intro.md"), "Edited")
        try await open(folder).close()
    }

    /// The folder goes twice within the two seconds between two looks for it.
    func testOneTaskLooksForAMissingFolder() async throws {
        try XCTSkipUnless(keepsPermissions(), "the folder cannot be put out of reach")
        let folder = try makeBook("Place/Book.imageflow"), place = work.path + "/Place"
        let book = try await opened(folder), session = book.session
        defer { chmod(place, 0o755) }
        for _ in 1...2 {
            chmod(place, 0)
            await session.checkOutside()
            var state = await session.current
            XCTAssertEqual(state.durability.problem, .missing)
            try await book.clock.only(2)
            chmod(place, 0o755)
            await session.checkOutside()
            state = await session.current
            XCTAssertNil(state.durability.problem)
            XCTAssertEqual(state.durability.durable, state.snapshot.revision)
        }
        try await book.clock.only(2)
        book.clock.advance(2)
        try await book.clock.only()
        await session.close()
    }

    // MARK: - Another program in the last instant

    private func exchanges(_ folder: URL) throws -> Bool {
        for name in ["a", "b"] { try write(name, folder, name) }
        defer { for name in ["a", "b"] { unlink(folder.path + "/" + name) } }
        return BookSaver.exchange(folder.path + "/a", folder.path + "/b") == 0
    }

    /// A program that has the file open writes into it when the save has looked at it already, up to the instant before it is deleted.
    func testAWriteIntoTheDisplacedFileIsAConflict() async throws {
        let theirs = Self.project("Theirs", id: "0f8fad5b-d9cb-469f-a165-70867728950e")
        let edits: [[String: String?]] = [["project.json": "mine"], ["project.json": "mine", "photos.json": "{}"], ["texts/old.md": nil], ["texts/old.md": "Mine"]]
        for way in BookSaver.Way.allCases where try way != .exchange || exchanges(work) {
            for index in edits.indices {
                let path = index < 2 ? "project.json" : "texts/old.md"
                for step in [SaveStep.exchanged(path), .replaced(path), .synced, .forgotten] {
                    let there = "\(index), \(step), \(way)"
                    let folder = try makeBook("\(UUID().uuidString).imageflow"), session = try await open(folder)
                    let mine = Self.project("Mine"), written = index < 2 ? theirs : "Theirs"
                    await session.setWay(way)
                    let files = edits[index].mapValues { $0 == "mine" ? mine : $0 }
                    try await edit(session, files)
                    let file = try XCTUnwrap(FileHandle(forUpdatingAtPath: folder.path + "/" + path))
                    let isDone = Box(false)
                    await session.setProbe {
                        guard $0 == step, !isDone.value else { return }
                        isDone.value = true
                        try file.truncate(atOffset: 0)
                        try file.write(contentsOf: Data(written.utf8))
                    }
                    let failure = await error { try await session.save() }
                    try file.close()
                    let paths = index < 2 ? ["photos.json", "project.json"] : [path]
                    XCTAssertEqual(failure, .unresolvedConflict(paths), there)
                    XCTAssertEqual(text(folder, path), written, there)
                    // Found in time, it takes the whole save back.
                    if index == 1, step != .synced, step != .forgotten { XCTAssertEqual(text(folder, "photos.json"), Self.photos, there) }
                    var state = await session.current
                    XCTAssertEqual(state.snapshot.documents[path], files[path]!.map { Data($0.utf8) }, there)
                    XCTAssertNil(state.durability.durable, there)
                    XCTAssertEqual(try contents(folder).keys.filter { $0.contains(".tmp") }, [], there)
                    _ = try await session.resolve(try XCTUnwrap(state.outsideChange, there).id, keeping: .mine)
                    try await session.save()
                    state = await session.current
                    XCTAssertEqual(try BookDisk.read(folder).documents, state.snapshot.documents, there)
                    await session.close()
                }
            }
        }
    }

    /// Also where two files cannot be exchanged, a file that takes the place of the one the save has read is not overwritten.
    func testAFileReplacedAfterTheLookIsAConflict() async throws {
        for way in BookSaver.Way.allCases where try way != .exchange || exchanges(work) {
            let folder = try makeBook("\(way).imageflow"), session = try await open(folder)
            await session.setWay(way)
            await session.setProbe { if $0 == .looked("texts/intro.md") { try Data("Theirs".utf8).write(to: folder.appendingPathComponent("texts/intro.md"), options: .atomic) } }
            try await edit(session, ["texts/intro.md": "Mine"])
            await assertThrows(.unresolvedConflict(["texts/intro.md"])) { try await session.save() }
            XCTAssertEqual(text(folder, "texts/intro.md"), "Theirs")
            XCTAssertEqual(try contents(folder).keys.filter { $0.contains(".tmp") }, [])
            await session.abandon()
        }
    }

    /// The process, or the disk, went while a manifest was aside. Another Mac, which has no record of the save, can open the book.
    func testAManifestThatIsAsideIsBroughtBackOnAnotherMac() async throws {
        let folder = try makeBook(), id = Self.id
        try FileManager.default.moveItem(atPath: folder.path + "/project.json", toPath: folder.path + "/" + BookPath.aside("project.json"))
        guard case .interruptedSave? = await error({ try await self.open(folder, access: .readOnly) }) else { return XCTFail("read half a book") }
        let session = try await open(folder)
        XCTAssertEqual(text(folder, "project.json"), Self.project("Before", id: id))
        XCTAssertEqual(try contents(folder).keys.filter { $0.contains(".tmp") }, [])
        await session.close()
    }

    /// Another program replaces a file again and again while it is saved without a pause. Each of its versions is seen by a save, or still there.
    /// `IMAGEFLOW_BOOK_STRESS` is how many it writes.
    func testNoOutsideWriteIsLostBesideConstantSaves() throws {
        let given = ProcessInfo.processInfo.environment["IMAGEFLOW_BOOK_STRESS"].flatMap(Int.init)
        for way in [nil, BookSaver.Way.aside] {
            let lost = try stress(work.appendingPathComponent("Stress \(way == nil)", isDirectory: true), given ?? 200, way)
            print("Outside writes beside saves: \(lost.count) of \(given ?? 200) lost, \(way.map { "\($0)" } ?? "as the volume can")")
            // Where a name cannot be taken only if it is free, one can be: in the instant between the last look and the rename.
            let isSafe = try work.resourceValues(forKeys: [.volumeSupportsExclusiveRenamingKey]).volumeSupportsExclusiveRenaming == true
            if isSafe { XCTAssertEqual(lost, []) }
        }
    }

    private func stress(_ folder: URL, _ count: Int, _ way: BookSaver.Way?) throws -> [String] {
        let path = folder.path + "/texts/a.md"
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("texts"), withIntermediateDirectories: true)
        try write("start", folder, "texts/a.md")
        let seen = Box<Set<String>>([]), rounds = Box(0), stop = Box(false), problem = Box<Error?>(nil)
        let ended = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let saver = BookSaver(folder: folder.path, state: nil, way: way)
            while !stop.value {
                do {
                    let before = try Data(contentsOf: URL(fileURLWithPath: path))
                    seen.value.insert(String(decoding: before, as: UTF8.self))
                    try saver.save([FileChange(path: "texts/a.md", before: before, after: Data("mine \(rounds.value)".utf8))])
                } catch BookError.changedOutside {} catch {
                    problem.value = error
                    break
                }
                rounds.value += 1
            }
            ended.signal()
        }
        var lost: [String] = []
        var dice = SystemRandomNumberGenerator()
        for number in 1...count where problem.value == nil {
            usleep(UInt32.random(in: 0..<3000, using: &dice))
            let theirs = "theirs \(number)"
            try write(theirs, folder, "texts/a.md")
            // The round that runs now may have read the file before; the next one has to find it.
            let round = rounds.value
            while !seen.value.contains(theirs) && rounds.value < round + 3 && problem.value == nil { usleep(100) }
            if !seen.value.contains(theirs) { lost.append(theirs) }
        }
        stop.value = true
        ended.wait()
        if let problem = problem.value { throw problem }
        return lost
    }
}
