import XCTest
@testable import ImageFlowBook

/// What the session says is safe is, what it cannot save it says, and what another program writes is not lost.
final class BookSafetyTests: BookTestCase {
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
            gate.release(failing: noSpace)
            _ = try await book.events.first { $0 == .saveFailed(.diskFull) }
            await session.setProbe { if $0 == .checked { throw noSpace } }
            // Said once, and nothing before.
            try await book.clock.sleeper(for: 2)
            book.clock.advance(2)
            try await book.clock.sleeper(for: 5)
            await session.abandon()
            let said = await book.events.rest()
            XCTAssertEqual(said, [.saveFailed(.diskFull)])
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
        await session.abandon()
        let said = await book.events.rest()
        XCTAssertEqual(said, [])
    }

    // MARK: - A save that ended half-way

    /// Replaces project.json and can then neither go on nor back.
    private func interrupt(_ book: OpenBook, _ folder: URL, _ files: [String: String?]) async throws {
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
            await session.close()
            let said = await book.events.rest()
            XCTAssertEqual(said, [])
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
            XCTAssertEqual(saved.revision, before.current)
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
        let said = await book.events.rest()
        XCTAssertEqual(said, [], "closing is no fault of another program")
        // Whoever else waited hears that it was closed.
        book = try await opened(try makeBook("Other.imageflow"))
        let third = book.session, copy = work.appendingPathComponent("Copy.imageflow")
        let (within, begun) = AsyncStream<Void>.makeStream(), letting = DispatchSemaphore(value: 0), place = await third.current.snapshot.folder
        DispatchQueue.global().async {
            NSFileCoordinator().coordinate(writingItemAt: place, options: [], error: nil) { _ in begun.yield(); letting.wait() }
        }
        for await _ in within { break }
        let copying = Task { await self.error { try await third.copy(to: copy) } }
        try await until("it waits") { await third.waitsForOthers }
        result = try await closes(third)
        XCTAssertEqual(result, .closed)
        let refused = await copying.value
        XCTAssertEqual(refused, .closed)
        letting.signal()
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

    /// A program that has the file open writes into it when the save has looked at it already, up to the instant before it is deleted.
    func testAWriteIntoTheDisplacedFileIsAConflict() async throws {
        let theirs = Self.project("Theirs", id: "0f8fad5b-d9cb-469f-a165-70867728950e")
        let edits: [[String: String?]] = [["project.json": "mine"], ["project.json": "mine", "photos.json": "{}"], ["texts/old.md": nil], ["texts/old.md": "Mine"]]
        for way in BookSaver.Way.allCases where try way != .exchange || exchanges(work) {
            // Without the full run, the ways of other volumes with one manifest and one text.
            for index in edits.indices where isFullRun || way == .exchange || index % 2 == 1 {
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

    // MARK: - Calls that did not come through

    /// How often a call is made before its error counts.
    private static let tries = 10
    private static let codes = [EINTR, EAGAIN]
    private func ways() throws -> [BookSaver.Way] { try BookSaver.Way.allCases.filter { try $0 != .exchange || exchanges(work) } }
    /// Whether an event says that something is wrong with the book.
    private static func isBad(_ event: BookEvent) -> Bool {
        switch event {
        case .saveFailed, .failed, .missing, .conflict: return true
        default: return false
        }
    }

    /// Another program puts a file in place of the one that is being read, which changes the time stamp of the old one.
    func testAFileThatIsReplacedWhileItIsReadIsReadAgain() async throws {
        for way in try ways() {
            let folder = try makeBook("\(way).imageflow"), book = try await opened(folder), session = book.session
            await session.setWay(way)
            let next = Box<String?>(nil), file = folder.appendingPathComponent("texts/intro.md")
            try await BookFiles.$fault.withValue({ call, path in
                guard call == .read, path == file.path, let text = next.value else { return nil }
                next.value = nil
                do { try Data(text.utf8).write(to: file, options: .atomic) } catch { XCTFail("\(error)") }
                return nil
            }) {
                try await edit(session, ["texts/intro.md": "Mine"])
                next.value = "Hello\n"
                try await session.save()
                XCTAssertNil(next.value)
                XCTAssertEqual(text(folder, "texts/intro.md"), "Mine")

                next.value = "Taken in"
                await session.checkOutside()
                let state = await session.current
                XCTAssertEqual(state.snapshot.documents["texts/intro.md"], Data("Taken in".utf8))

                try await edit(session, ["texts/intro.md": "Mine again"])
                next.value = "Theirs"
                await assertThrows(.unresolvedConflict(["texts/intro.md"])) { try await session.save() }
                XCTAssertEqual(text(folder, "texts/intro.md"), "Theirs")
            }
            await session.abandon()
            let bad = await book.events.rest().filter { Self.isBad($0) }
            guard bad.count == 1, case .conflict(let change) = bad[0] else { return XCTFail("\(bad)") }
            XCTAssertEqual(change.paths, ["texts/intro.md"])
        }
    }

    /// Each call fails twice, for each file, and then does what it should.
    func testACallThatIsInterruptedIsMadeAgain() async throws {
        for way in try ways() {
            for code in Self.codes {
                let folder = try makeBook("\(way) \(code).imageflow"), failed = Box<[String: Int]>([:]), made = Box<Set<BookFiles.Call>>([])
                try await BookFiles.$fault.withValue({ call, path in
                    made.value.insert(call)
                    let key = "\(call) \(path)", count = failed.value[key] ?? 0
                    failed.value[key] = count + 1
                    return count < 2 ? code : nil
                }) {
                    let book = try await opened(folder), session = book.session
                    await session.setWay(way)
                    try await edit(session, ["texts/intro.md": "Mine"])
                    try await session.save()
                    try await edit(session, ["texts/new/one.md": "New", "texts/old.md": nil, "project.json": Self.project("After")])
                    let saved = try await session.save()
                    try write("Theirs", folder, "texts/intro.md")
                    failed.value = [:]
                    await session.checkOutside()
                    let state = await session.current
                    XCTAssertNotEqual(state.snapshot.revision, saved.revision)
                    XCTAssertEqual(state.snapshot.documents["texts/intro.md"], Data("Theirs".utf8))
                    XCTAssertEqual(try BookDisk.read(folder).documents, state.snapshot.documents)
                    let answer = try await closes(session)
                    XCTAssertEqual(answer, .closed)
                    let said = await book.events.rest()
                    XCTAssertEqual(said.filter { Self.isBad($0) }, [])
                }
                XCTAssertEqual(made.value, [.open, .look, .read, .write, .flush, .rename, .remove, .list, .lock])
                XCTAssertEqual(try contents(folder).keys.filter { $0.contains(".tmp") }, [])
                XCTAssertNil(text(folder, "texts/old.md"))
                XCTAssertEqual(text(folder, "texts/new/one.md"), "New")
            }
        }
    }

    /// The system says that a rename was interrupted, and has made it. Made again, an exchange would bring the old file back.
    func testARenameThatWasMadeAllTheSameIsNotMadeAgain() async throws {
        for way in try ways() where way != .replace {
            let folder = try makeBook("\(way).imageflow"), session = try await open(folder), made = Box(0)
            await session.setWay(way)
            try await edit(session, ["texts/intro.md": "Mine"])
            let file = folder.path + "/texts/intro.md", aside = folder.path + "/" + BookPath.aside("texts/intro.md")
            try await BookFiles.$fault.withValue({ call, path in
                guard call == .rename, made.value == 0, path == (way == .aside ? aside : file) else { return nil }
                made.value += 1
                if way == .aside { XCTAssertEqual(rename(file, aside), 0) } else { Self.exchangeStaged(folder, file) }
                return EINTR
            }) { _ = try await session.save() }
            XCTAssertEqual(made.value, 1)
            XCTAssertEqual(text(folder, "texts/intro.md"), "Mine")
            XCTAssertEqual(try contents(folder).keys.filter { $0.contains(".tmp") }, [])
            await session.close()
        }
    }

    /// The exchange was made although the system says it was interrupted, and before that shows, another program puts its version in place.
    func testAVersionThatArrivesAfterAnInterruptedExchangeIsNotLost() async throws {
        guard try exchanges(work) else { throw XCTSkip("no exchange here") }
        let folder = try makeBook(), session = try await open(folder), made = Box(0), file = folder.path + "/texts/intro.md"
        try await edit(session, ["texts/intro.md": "Mine"])
        try await BookFiles.$fault.withValue({ call, path in
            guard call == .rename, made.value == 0, path == file else { return nil }
            made.value += 1
            Self.exchangeStaged(folder, file)
            do { try Data("Theirs".utf8).write(to: URL(fileURLWithPath: file), options: .atomic) } catch { XCTFail("\(error)") }
            return EINTR
        }) { _ = try await session.save() }
        XCTAssertEqual(made.value, 1)
        XCTAssertEqual(text(folder, "texts/intro.md"), "Theirs")
        await session.checkOutside()
        let state = await session.current
        XCTAssertEqual(state.snapshot.documents["texts/intro.md"], Data("Theirs".utf8))
        XCTAssertEqual(try contents(folder).keys.filter { $0.contains(".tmp") }, [])
        await session.close()
    }

    /// As above, but nothing can be looked at for a while: nobody knows which file is where, so none is removed.
    func testAnExchangeOfWhichNothingIsKnownRemovesNothing() async throws {
        guard try exchanges(work) else { throw XCTSkip("no exchange here") }
        let folder = try makeBook(), session = try await open(folder), made = Box(0), isBusy = Box(false), file = folder.path + "/texts/intro.md"
        try await edit(session, ["texts/intro.md": "Mine"])
        try await BookFiles.$fault.withValue({ call, path in
            if isBusy.value && (call == .look && path.hasPrefix(folder.path + "/") || call == .rename && path == file) { return EAGAIN }
            guard call == .rename, made.value == 0, path == file else { return nil }
            made.value += 1
            do { try Data("Theirs".utf8).write(to: URL(fileURLWithPath: file), options: .atomic) } catch { XCTFail("\(error)") }
            Self.exchangeStaged(folder, file)
            isBusy.value = true
            return EINTR
        }) {
            guard case .saveInterrupted? = await error({ try await session.save() }) else { return XCTFail("not interrupted") }
            isBusy.value = false
            try await session.save()
        }
        XCTAssertEqual(text(folder, "texts/intro.md"), "Mine")
        let left = try contents(folder).keys.filter { $0.contains(".tmp") }
        XCTAssertEqual(left.map { text(folder, $0) }, ["Theirs"])
        await session.close()
    }

    private static func exchangeStaged(_ folder: URL, _ file: String) {
        let staged = (try? BookFiles.names(in: folder.path).filter(BookPath.isStaging)) ?? []
        XCTAssertEqual(staged.count, 1)
        XCTAssertEqual(renamex_np(folder.path + "/" + (staged.first ?? ""), file, UInt32(RENAME_SWAP)), 0)
    }

    /// The number of a refused lock's file is taken by another thread as soon as it is free. It must stay that thread's.
    func testARefusedLockClosesItsFileOnce() throws {
        let path = work.path + "/lock", own = Darwin.open(work.path, O_RDONLY | O_CLOEXEC)
        defer { Darwin.close(own) }
        var taken = 0, lost = 0
        for _ in 0..<300 {
            let number = Box<Int32>(-1), got = Box(false), isOver = Box(false)
            let ended = DispatchSemaphore(value: 0), ready = DispatchSemaphore(value: 0)
            try BookFiles.$fault.withValue({ call, _ in
                guard call == .lock else { return nil }
                // The lock's own file: the one that is open at `path`.
                for file in Int32(0)..<256 where (try? BookFiles.info(of: file, "")) != nil && (try? BookFiles.place(of: file, "")) == path { number.value = file }
                let wanted = number.value
                Thread.detachNewThread {
                    ready.signal()
                    while true {
                        let last = isOver.value, file = fcntl(own, F_DUPFD_CLOEXEC, wanted)
                        if file == wanted { got.value = true; break }
                        Darwin.close(file)
                        if last { break }
                    }
                    ended.signal()
                }
                ready.wait()
                return ENOTSUP
            }) { XCTAssertThrowsError(try FileLock(path)) }
            isOver.value = true
            ended.wait()
            XCTAssertGreaterThanOrEqual(number.value, 0)
            guard got.value else { continue }
            taken += 1
            if fcntl(number.value, F_GETFD) == -1 { lost += 1 } else { Darwin.close(number.value) }
        }
        XCTAssertGreaterThan(taken, 0)
        XCTAssertEqual(lost, 0)
    }

    /// A file that cannot be read for longer is not gone, not changed and not empty. The save fails and is made again later. With 0
    /// the calls succeed, but the file is written anew each time.
    func testAFileThatCannotBeReadNowIsSavedLater() async throws {
        for code in Self.codes + [0] {
            let folder = try makeBook("\(code).imageflow"), book = try await opened(folder), session = book.session
            let isBusy = Box(false)
            try await BookFiles.$fault.withValue({ call, path in
                guard isBusy.value, call == .read, path.hasSuffix("/texts/intro.md") else { return nil }
                if code != 0 { return code }
                let file = URL(fileURLWithPath: path)
                do { try Data(contentsOf: file).write(to: file, options: .atomic) } catch { XCTFail("\(error)") }
                return nil
            }) {
                try await edit(session, ["texts/intro.md": "Mine"])
                isBusy.value = true
                book.clock.advance(0.3)
                let event = try await book.events.first { Self.isBad($0) }
                guard case .saveFailed(.saveFailed) = event else { return XCTFail("\(event)") }
                var state = await session.current
                XCTAssertTrue(state.durability.hasUnsavedEdits)
                XCTAssertNil(state.outsideChange)
                XCTAssertEqual(text(folder, "texts/intro.md"), "Hello\n")
                XCTAssertEqual(try contents(folder).keys.filter { $0.contains(".tmp") }, [])

                isBusy.value = false
                try await book.clock.sleeper(for: 2)
                book.clock.advance(2)
                let saved = state.snapshot.revision
                _ = try await book.states.first { $0.durable == saved && !$0.hasUnsavedEdits }
                XCTAssertEqual(text(folder, "texts/intro.md"), "Mine")

                // The same of a look: the book stays as it is, and the next look finds what there is.
                try write("Theirs", folder, "texts/intro.md")
                isBusy.value = true
                await session.checkOutside()
                state = await session.current
                XCTAssertEqual(state.snapshot.documents["texts/intro.md"], Data("Mine".utf8))
                isBusy.value = false
                await session.checkOutside()
                state = await session.current
                XCTAssertEqual(state.snapshot.documents["texts/intro.md"], Data("Theirs".utf8))
            }
            let answer = try await closes(session)
            XCTAssertEqual(answer, .closed)
            let said = await book.events.rest()
            XCTAssertFalse(said.contains(.missing))
        }
    }

    /// Nothing can be asked for a while, as of a disk that is about to go or come. The book is not `missing` by that.
    func testABookThatCannotBeLookedAtNowIsNotMissing() async throws {
        let folder = try makeBook(), book = try await opened(folder), session = book.session, isBusy = Box(false)
        try await BookFiles.$fault.withValue({ _, path in isBusy.value && (path == "the book" || path.hasPrefix(folder.path)) ? EAGAIN : nil }) {
            try await edit(session, ["texts/intro.md": "Mine"])
            isBusy.value = true
            guard case .saveFailed? = await error({ try await session.save() }) else { return XCTFail("not a failed save") }
            await session.checkOutside()
            do {
                _ = try await session.rescue(to: work.appendingPathComponent("Rescue.imageflow"))
                XCTFail("rescued as if it were gone")
            } catch { XCTAssertTrue(BookFiles.isTransient(error), "\(error)") }
            XCTAssertNil(text(work, "Rescue.imageflow/project.json"))
            isBusy.value = false
            try await session.save()
        }
        XCTAssertEqual(text(folder, "texts/intro.md"), "Mine")
        let answer = try await closes(session)
        XCTAssertEqual(answer, .closed)
        let said = await book.events.rest()
        XCTAssertFalse(said.contains(.missing))
    }

    /// The only copy of what another program wrote stays where it is until it can be given a name of its own.
    func testAVersionThatCannotBeKeptNowIsNotRemoved() async throws {
        let folder = try makeBook()
        try await change(folder, "Mine")
        let state = try XCTUnwrap(try StateFolder(existing: BookClaim.url(Self.id, locations)))
        let aside = BookPath.aside("texts/intro.md")
        try write("Theirs", folder, aside)
        let change = FileChange(path: "texts/intro.md", before: Data("Mine".utf8), after: Data("Newer".utf8))
        _ = try PendingSave.publish([change], slots: [:], state: state)
        let saver = BookSaver(folder: folder.path, state: state)
        try BookFiles.$fault.withValue({ call, path in call == .rename && path.contains("-kept-") ? EINTR : nil }) {
            XCTAssertThrowsError(try saver.recover())
        }
        XCTAssertEqual(text(folder, aside), "Theirs")
        let notices = try saver.recover()
        guard case .kept(path: "texts/intro.md", at: let place)? = notices.first else { return XCTFail("\(notices)") }
        XCTAssertEqual(try Data(contentsOf: place), Data("Theirs".utf8))
        XCTAssertEqual(text(folder, "texts/intro.md"), "Newer")
    }

    /// Nothing that asks whether something is there takes such an error for a no.
    func testAnErrorThatSaysNothingIsNoAnswer() async throws {
        let folder = try makeBook(), handle = try FolderHandle(folder), identity = try FolderIdentity(folder.path)
        let electron = try ElectronState(folder.path, locations)
        for code in Self.codes {
            func fails(_ calls: Set<BookFiles.Call>, _ what: String, _ body: () throws -> Void) throws {
                try BookFiles.$fault.withValue({ call, _ in calls.contains(call) ? code : nil }) {
                    XCTAssertThrowsError(try body(), what) { XCTAssertTrue(BookFiles.isTransient($0), "\(what): \($0)") }
                }
            }
            try fails([.look], "a file") { _ = try BookFiles.infoIfPresent(folder.path + "/project.json") }
            try fails([.look], "permission") { try BookFiles.checkWritable(folder.path) }
            try fails([.look], "the open folder") { _ = try handle.currentURL() }
            try fails([.look], "a folder seen before") { _ = try identity.place(lastSeen: folder.path) }
            try fails([.look], "what was taken over") { _ = try electron.isTaken }
            try fails([.list], "names") { _ = try BookFiles.names(in: folder.path + "/texts") }
            try fails([.open], "names of a folder") { _ = try BookFiles.names(in: folder.path + "/texts") }
            try fails([.open], "a file to hold") { _ = try HeldFile(folder.path + "/project.json") }
            try fails([.lock], "a lock") { _ = try FileLock(folder.path + "/lock") }
            try BookFiles.$fault.withValue({ call, _ in call == .list ? code : nil }) {
                XCTAssertThrowsError(try BookDisk.read(folder)) { error in
                    guard case .unreadable? = error as? BookError else { return XCTFail("\(error)") }
                }
            }
        }
        // The lock of 1.0 may be one that is held.
        let lock = folder.path + "/.imageflow/writer.lock"
        try FileManager.default.createDirectory(atPath: folder.path + "/.imageflow", withIntermediateDirectories: true)
        try write("{}", folder, ".imageflow/writer.lock")
        try BookFiles.$fault.withValue({ call, path in call == .read && path == lock ? EAGAIN : nil }) {
            XCTAssertThrowsError(try electron.isOpen(folder.path))
        }
    }

    /// An error that lasts longer than the tries, just where less would do: a flush that does not reach the disk, a displaced file that is not watched.
    func testNothingLessIsDoneInstead() async throws {
        for (way, call, name, passes) in [(nil, BookFiles.Call.flush, ".tmp", 0), (BookSaver.Way.replace, .open, "/texts/intro.md", 1)] {
            let folder = try makeBook("\(call).imageflow"), session = try await open(folder), count = Box(0)
            await session.setWay(way)
            try await edit(session, ["texts/intro.md": "Mine"])
            await BookFiles.$fault.withValue({ made, path in
                guard made == call, path.hasSuffix(name) else { return nil }
                count.value += 1
                return count.value > passes && count.value <= passes + Self.tries ? EINTR : nil
            }) {
                guard case .saveFailed? = await error({ try await session.save() }) else { return XCTFail("\(call): saved") }
            }
            XCTAssertEqual(count.value, passes + Self.tries, "\(call)")
            XCTAssertEqual(text(folder, "texts/intro.md"), "Hello\n")
            try await session.save()
            XCTAssertEqual(text(folder, "texts/intro.md"), "Mine")
            await session.close()
        }
    }

    /// Another program replaces a file again and again while it is saved without a pause. Each of its versions is seen by a save, or still there.
    /// `IMAGEFLOW_BOOK_STRESS` is how many it writes; otherwise 50, or 200 in the full run.
    func testNoOutsideWriteIsLostBesideConstantSaves() throws {
        let given = ProcessInfo.processInfo.environment["IMAGEFLOW_BOOK_STRESS"].flatMap(Int.init) ?? (isFullRun ? 200 : 50)
        for way in [nil, BookSaver.Way.aside] {
            let lost = try stress(work.appendingPathComponent("Stress \(way == nil)", isDirectory: true), given, way)
            print("Outside writes beside saves: \(lost.count) of \(given) lost, \(way.map { "\($0)" } ?? "as the volume can")")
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
        let ended = DispatchSemaphore(value: 0), unread = Box(0)
        Thread.detachNewThread {
            let saver = BookSaver(folder: folder.path, state: nil, way: way)
            while !stop.value {
                do {
                    let before = try Data(contentsOf: URL(fileURLWithPath: path))
                    seen.value.insert(String(decoding: before, as: UTF8.self))
                    try saver.save([FileChange(path: "texts/a.md", before: before, after: Data("mine \(rounds.value)".utf8))])
                } catch BookError.changedOutside {} catch where BookFiles.isTransient(error) {
                    // Nothing was read, by this reader or by the save. Such a save is made again; it is no round in which theirs could be found.
                    unread.value += 1
                    continue
                } catch {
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
            let round = rounds.value, end = Date().addingTimeInterval(20)
            while !seen.value.contains(theirs) && rounds.value < round + 3 && problem.value == nil {
                usleep(100)
                if Date() > end { problem.value = BookError.stillSaving }
            }
            if !seen.value.contains(theirs) { lost.append(theirs) }
        }
        stop.value = true
        ended.wait()
        if let problem = problem.value { throw problem }
        if unread.value > 0 { print("Saves that could not read the file and were made again: \(unread.value)") }
        return lost
    }
}
