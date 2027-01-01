import XCTest
@testable import ImageFlowBook
import ImageFlowConcurrency

/// What the session says is safe is, what it cannot save it says, and what another program writes is not lost.
final class BookSafetyTests: BookTestCase {
    // MARK: - Failures that nobody hears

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
        let copying = Task { await BookSafetyTests.error { try await third.copy(to: copy) } }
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
            let session = try await BookSession.open(folder, locations: locations, rules: TestRules(), outsideChanges: .reportedByHost, saving: clock.saving)
            (watched, events) = (session, Listener(session.events))
            try await edit(session, ["texts/intro.md": "Edited"])
        }
        try await clock.sleeper(for: 0.3)
        XCTAssertNotNil(watched)
        clock.advance(0.3)
        // The streams end with the session.
        let rest = try XCTUnwrap(events)
        let said = try await FirstAnswer<[BookEvent]>.answer(within: .seconds(20)) { await rest.rest() }
        XCTAssertEqual(said, [])
        try await until("it is gone") { watched == nil }
        XCTAssertEqual(text(folder, "texts/intro.md"), "Edited")
        try await open(folder).close()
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

    private static func exchangeStaged(_ folder: URL, _ file: String) {
        let staged = (try? BookFiles.names(in: folder.path).filter(BookPath.isStaging)) ?? []
        XCTAssertEqual(staged.count, 1)
        XCTAssertEqual(renamex_np(folder.path + "/" + (staged.first ?? ""), file, UInt32(RENAME_SWAP)), 0)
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

    /// A folder with one text, or none.
    private func textFolder(_ text: String?) throws -> URL {
        let folder = work.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("texts"), withIntermediateDirectories: true)
        if let text { try write(text, folder, "texts/a.md") }
        return folder
    }
    private static func hidden(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(BookPath.stagingPrefix) } }
    /// As another program does it: with calls of its own.
    private static func land(_ text: String, _ folder: URL, _ name: String) {
        let outside = folder.path + ".outside"
        XCTAssertTrue(FileManager.default.createFile(atPath: outside, contents: Data(text.utf8)))
        XCTAssertEqual(rename(outside, folder.path + "/" + name), 0)
    }
    /// Theirs is there once, in its place or kept and told of, and nothing else is left.
    private func assertKept(_ folder: URL, _ path: String, _ notices: [BookNotice], _ there: String, line: UInt = #line) {
        let names = Self.hidden(folder), found = ([path] + names).filter { text(folder, $0) == "Theirs" }
        XCTAssertEqual(found.count, 1, there, line: line)
        XCTAssertEqual(names.filter { !$0.contains("-kept-") }, [], there, line: line)
        let told = notices.compactMap { if case .kept(path, let place) = $0 { return place.lastPathComponent } else { return nil } }
        XCTAssertEqual(Set(told), Set(names), there, line: line)
    }

    /// A save is taken back while another program writes the file itself. Where two files cannot be exchanged, that takes two renames.
    func testAWriteWhileASaveIsTakenBackIsNotLost() async throws {
        let path = "texts/a.md"
        for way in [BookSaver.Way.exchange, .aside] where try way != .exchange || exchanges(work) {
            for before in ["Before", nil] {
                var isReached = true, number = 0
                while isReached {
                    number += 1
                    let there = "\(way), \(before ?? "new"), call \(number)", folder = try textFolder(before), isBack = Box(false), calls = Box(0)
                    var saver = BookSaver(folder: folder.path, state: nil, way: way)
                    saver.probe = { if $0 == .synced { isBack.value = true; throw noSpace } }
                    try BookFiles.$fault.withValue({ [number] _, _ in
                        guard isBack.value else { return nil }
                        calls.value += 1
                        if calls.value == number { Self.land("Theirs", folder, path) }
                        return nil
                    }) { XCTAssertThrowsError(try saver.save([FileChange(path: path, before: before.map { Data($0.utf8) }, after: Data("Mine".utf8))])) }
                    isReached = calls.value >= number
                    guard isReached else { break }
                    try saver.endAsides()
                    assertKept(folder, path, saver.found.all, there)
                }
                XCTAssertGreaterThan(number, 5)
            }
        }
    }

    /// The way back fails, too, and theirs arrives at the hidden name after that: at once, or before any call of the next save that finishes the first.
    func testAWriteAfterAnInterruptedSaveIsNotLost() async throws {
        guard try exchanges(work) else { throw XCTSkip("no exchange here") }
        let path = "texts/a.md"
        var isReached = true, number = -1
        while isReached {
            number += 1
            let folder = try textFolder("Before"), shared = Box<String?>(nil), isBack = Box(false), calls = Box(0), state = try newState()
            var saver = BookSaver(folder: folder.path, state: state)
            saver.probe = {
                if $0 == .exchanged(path) { shared.value = Self.hidden(folder).first }
                if $0 == .synced { isBack.value = true; throw noSpace }
            }
            try BookFiles.$fault.withValue({ call, file in isBack.value && call == .rename && file == folder.path + "/" + path ? EIO : nil }) {
                XCTAssertThrowsError(try saver.save([FileChange(path: path, before: Data("Before".utf8), after: Data("Mine".utf8))])) {
                    guard case BookError.saveInterrupted = $0 else { return XCTFail("\($0)") }
                }
            }
            let name = try XCTUnwrap(shared.value)
            if number == 0 { Self.land("Theirs", folder, name) }
            let next = BookSaver(folder: folder.path, state: state)
            _ = try BookFiles.$fault.withValue({ [number] _, _ in
                calls.value += 1
                if calls.value == number { Self.land("Theirs", folder, name) }
                return nil
            }) { try next.recover() }
            isReached = calls.value >= number
            guard isReached else { break }
            try next.endAsides()
            assertKept(folder, path, next.found.all, "call \(number)")
        }
        XCTAssertGreaterThan(number, 5)
    }

    private func newState() throws -> StateFolder {
        let url = work.appendingPathComponent("state-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return try XCTUnwrap(try StateFolder(existing: url))
    }

    /// The process is killed before any call of a save after theirs has arrived. What is on the disk at that instant is opened by a process that knows only what
    /// is written there.
    func testAKillDoesNotLoseWhatAnotherProgramWrote() async throws {
        let path = "texts/a.md"
        for way in [BookSaver.Way.exchange, .aside] where try way != .exchange || exchanges(work) {
            for after in ["Mine", nil] {
                // It is displaced, it takes the hidden name while the save goes well, or while it is taken back.
                for (step, fails) in [(SaveStep.looked(path), false), (.forgotten, false), (.exchanged(path), true)] {
                    let folder = try textFolder("Before"), state = try newState(), isThere = Box(false), shared = Box<String?>(nil), kills = Box<[(URL, URL)]>([])
                    let kill = { @Sendable [work = work!] in
                        do {
                            let copy = (work.appendingPathComponent(UUID().uuidString), work.appendingPathComponent(UUID().uuidString))
                            try FileManager.default.copyItem(at: folder, to: copy.0)
                            try FileManager.default.copyItem(at: state.url, to: copy.1)
                            kills.value.append(copy)
                        } catch { XCTFail("\(error)") }
                    }
                    var saver = BookSaver(folder: folder.path, state: state, way: way)
                    saver.probe = {
                        if $0 == .exchanged(path) { shared.value = Self.hidden(folder).first { Self.text(folder, $0) == "Before" } }
                        if $0 == step, !isThere.value {
                            if case .looked = step { Self.land("Theirs", folder, path) } else if let name = shared.value {
                                // Its second name is where the first was not used again.
                                Self.land("Theirs", folder, Self.hidden(folder).contains(name) ? name : Self.hidden(folder).first ?? name)
                            }
                            isThere.value = true
                        }
                        if $0 == .synced && fails { throw noSpace }
                    }
                    BookFiles.$fault.withValue({ _, _ in
                        if isThere.value { kill() }
                        return nil
                    }) { _ = try? saver.save([FileChange(path: path, before: Data("Before".utf8), after: after.map { Data($0.utf8) })]) }
                    kill()
                    XCTAssertGreaterThan(kills.value.count, 5)
                    for (number, (copy, url)) in kills.value.enumerated() {
                        let state = try XCTUnwrap(try StateFolder(existing: url))
                        let there = "\(way), \(after ?? "removed"), \(step), call \(number)"
                        let kept = try KeptFiles.notices(state, in: copy.path)
                        BookSaver.forgetNames()
                        let next = BookSaver(folder: copy.path, state: state, way: way)
                        try next.recover()
                        try next.endAsides()
                        assertKept(copy, path, next.found.all + kept, there)
                        let now = text(copy, path)
                        XCTAssertTrue([after, "Before", "Theirs"].contains(now), "\(there): \(now ?? "none")")
                        XCTAssertEqual(try BookFiles.names(in: state.path).filter { $0.hasPrefix(BookSaver.doubtPrefix) }, [], there)
                    }
                }
            }
        }
    }

    /// The same while the next opening ends that save: theirs arrives before any of its calls, and that process is killed before any of the calls after it.
    func testAKillOfTheNextOpeningDoesNotLoseItEither() throws {
        guard try exchanges(work) else { throw XCTSkip("no exchange here") }
        let path = "texts/a.md", folder = try textFolder("Before"), state = try newState(), shared = Box<String?>(nil), left = Box<(URL, URL)?>(nil)
        let copy = { @Sendable [work = work!] (folder: URL, state: URL) -> (URL, URL) in
            let to = (work.appendingPathComponent(UUID().uuidString), work.appendingPathComponent(UUID().uuidString))
            do {
                try FileManager.default.copyItem(at: folder, to: to.0)
                try FileManager.default.copyItem(at: state, to: to.1)
            } catch { XCTFail("\(error)") }
            return to
        }
        var saver = BookSaver(folder: folder.path, state: state)
        saver.probe = {
            guard $0 == .exchanged(path) else { return }
            (shared.value, left.value) = (Self.hidden(folder).first, copy(folder, state.url))
        }
        try saver.save([FileChange(path: path, before: Data("Before".utf8), after: Data("Mine".utf8))])
        let name = try XCTUnwrap(shared.value), first = try XCTUnwrap(left.value)
        var isReached = true, number = 0
        while isReached {
            number += 1
            let (folder, url) = copy(first.0, first.1), calls = Box(0), kills = Box<[(URL, URL)]>([])
            let state = try XCTUnwrap(try StateFolder(existing: url))
            BookSaver.forgetNames()
            try BookFiles.$fault.withValue({ [number] _, _ in
                calls.value += 1
                if calls.value == number { Self.land("Theirs", folder, name) }
                // What comes to a name after more calls than these has been looked at.
                if calls.value > number && calls.value < number + 12 { kills.value.append(copy(folder, url)) }
                return nil
            }) { _ = try BookSaver(folder: folder.path, state: state).recover() }
            isReached = calls.value >= number
            for (index, (folder, url)) in kills.value.enumerated() {
                let state = try XCTUnwrap(try StateFolder(existing: url)), kept = try KeptFiles.notices(state, in: folder.path)
                BookSaver.forgetNames()
                let next = BookSaver(folder: folder.path, state: state)
                try next.recover()
                assertKept(folder, path, next.found.all + kept, "call \(number), \(index)")
            }
        }
        XCTAssertGreaterThan(number, 5)
    }

    /// A hidden file that cannot be moved, as it is locked or somebody holds it open. With what is known in it, it is in nobody's way. Theirs stops the opening, not a save.
    func testAHiddenFileThatIsStuckDoesNotStopTheBook() async throws {
        for content in ["Mine", "Theirs"] {
            let folder = try makeBook(content + ".imageflow"), session = try await open(folder), shared = Box<String?>(nil), path = "texts/intro.md"
            await session.setProbe { if $0 == .exchanged(path), shared.value == nil { shared.value = Self.hidden(folder).first } }
            try await edit(session, [path: "Mine"])
            try await session.save()
            let name = try XCTUnwrap(shared.value), file = folder.path + "/" + name
            try write(content, folder, name)
            XCTAssertEqual(chflags(file, UInt32(UF_IMMUTABLE)), 0)
            defer { chflags(file, 0) }
            await session.checkOutside()
            // Each look does not try again.
            XCTAssertEqual(BookSaver.isUnsettled(name, in: folder.path), content == "Theirs")
            try await edit(session, [path: "Newer"])
            try await session.save()
            XCTAssertEqual(text(folder, path), "Newer")
            let answer = try await closes(session)
            XCTAssertEqual(answer, .closed)
            for _ in 1...2 {
                BookSaver.forgetNames()
                if content == "Mine" { try await open(folder).close() } else {
                    do {
                        try await open(folder).close()
                        XCTFail("opened, and what is there may be the only copy")
                    } catch { XCTAssertEqual((error as NSError).code, Int(EPERM), "\(error)") }
                }
                XCTAssertEqual(text(folder, name), content)
            }
            chflags(file, 0)
            BookSaver.forgetNames()
            let next = try await open(folder)
            if content == "Theirs" { assertKept(folder, path, next.openNotices, content) } else { XCTAssertEqual(Self.hidden(folder), []) }
            await next.close()
        }
    }

    /// Nobody can say then what a hidden file is, so it is kept.
    func testANoteThatCannotBeReadDoesNotStopTheOpening() async throws {
        let folder = try makeBook(), session = try await open(folder), shared = Box<String?>(nil)
        await session.setProbe { if $0 == .exchanged("texts/intro.md") { shared.value = Self.hidden(folder).first } }
        try await edit(session, ["texts/intro.md": "Mine"])
        try await session.save()
        await session.close()
        Self.land("Theirs", folder, try XCTUnwrap(shared.value))
        let state = try stateFolder(Self.id), notes = try BookFiles.names(in: state.path).filter { $0.hasPrefix(BookSaver.namesPrefix) }
        XCTAssertEqual(notes.count, 1)
        for name in notes { XCTAssertEqual(chmod(state.path + "/" + name, 0), 0) }
        BookSaver.forgetNames()
        let next = try await open(folder)
        assertKept(folder, "texts", next.openNotices, "")
        await next.close()
    }

    /// The clock was set back: the notes of earlier saves are later than now.
    func testTheNoteOfThisSaveIsNotTakenForAnOldOne() throws {
        guard try exchanges(work) else { throw XCTSkip("no exchange here") }
        let folder = try textFolder("Before"), state = try newState(), shared = Box<String?>(nil), path = "texts/a.md"
        for number in 0..<9 { try write("{}", state.url, BookSaver.namesPrefix + "900000000000000\(number)-x.json") }
        var saver = BookSaver(folder: folder.path, state: state)
        saver.probe = { if $0 == .exchanged(path) { shared.value = Self.hidden(folder).first } }
        try saver.save([FileChange(path: path, before: Data("Before".utf8), after: Data("Mine".utf8))])
        XCTAssertEqual(try BookFiles.names(in: state.path).filter { $0.hasPrefix(BookSaver.namesPrefix) }.count, 8)
        Self.land("Theirs", folder, try XCTUnwrap(shared.value))
        BookSaver.forgetNames()
        let next = BookSaver(folder: folder.path, state: state)
        try next.recover()
        assertKept(folder, path, next.found.all, "")
    }

    /// Nobody looks after the save on closing: the session does before it ends. What comes later is found by the next opening, also of another process.
    func testAWriteAtAHiddenNameAroundClosingIsKept() async throws {
        for isLater in [false, true] {
            let folder = try makeBook("\(isLater).imageflow"), session = try await open(folder), shared = Box<String?>(nil), path = "texts/intro.md"
            await session.setProbe {
                if $0 == .exchanged(path) { shared.value = Self.hidden(folder).first }
                if $0 == .noted, !isLater, let name = shared.value { Self.land("Theirs", folder, name) }
            }
            try await edit(session, [path: "Mine"])
            let answer = try await closes(session)
            XCTAssertEqual(answer, .closed)
            if isLater { Self.land("Theirs", folder, try XCTUnwrap(shared.value)) } else { XCTAssertEqual(Self.hidden(folder).filter { !$0.contains("-kept-") }, []) }
            BookSaver.forgetNames()
            let next = try await open(folder)
            assertKept(folder, path, next.openNotices, "\(isLater)")
            XCTAssertEqual(text(folder, path), "Mine")
            await next.close()
        }
    }

    /// `Data.write` with `.atomic` may take the hidden name of a file for that of the file it replaces, and put its version there at any time later.
    /// Here it comes before each call that the saver makes since the file got the name: after the exchange, when it is taken back, and under its second name.
    func testAWriteThatLandsOnAHiddenNameIsNotLost() async throws {
        let path = "texts/a.md"
        for way in [BookSaver.Way.exchange, .aside] where try way != .exchange || exchanges(work) {
            let cases: [(before: String?, after: String?, step: SaveStep, holds: String, fails: Bool)] = [
                ("Before", "Mine", .exchanged(path), "Before", false), ("Before", "Mine", .exchanged(path), "Before", true),
                ("Before", nil, .exchanged(path), "Before", false), ("Before", nil, .exchanged(path), "Before", true),
                ("Before", "Mine", .forgotten, "Before", false), ("Before", nil, .forgotten, "Before", false), (nil, "Mine", .returned(path), "Mine", true)]
            for (index, one) in cases.enumerated() {
                var isReached = true, number = 0
                while isReached {
                    number += 1
                    let there = "\(way), \(index), call \(number)", folder = try textFolder(one.before), shared = Box<String?>(nil), calls = Box(0)
                    var saver = BookSaver(folder: folder.path, state: nil, way: way)
                    saver.probe = {
                        if $0 == one.step, shared.value == nil { shared.value = Self.hidden(folder).first { Self.text(folder, $0) == one.holds } }
                        if $0 == .synced && one.fails { throw noSpace }
                    }
                    BookFiles.$fault.withValue({ [number] _, _ in
                        guard let name = shared.value else { return nil }
                        calls.value += 1
                        if calls.value == number { Self.land("Theirs", folder, name) }
                        return nil
                    }) { _ = try? saver.save([FileChange(path: path, before: one.before.map { Data($0.utf8) }, after: one.after.map { Data($0.utf8) })]) }
                    isReached = calls.value >= number
                    // The last comes when the save is over.
                    if !isReached { Self.land("Theirs", folder, try XCTUnwrap(shared.value, there)) }
                    try saver.endAsides()
                    assertKept(folder, path, saver.found.all, there)
                    let now = text(folder, path)
                    if now != "Theirs" { XCTAssertEqual(now, one.fails ? one.before : one.after, there) }
                }
                XCTAssertGreaterThan(number, 5)
            }
        }
        // The next look at an open book finds it.
        let home = try makeBook(), book = try await opened(home), session = book.session, folder = home, shared = Box<String?>(nil)
        await session.setProbe {
            if $0 == .exchanged("texts/intro.md") { shared.value = try BookFiles.names(in: folder.path).first { $0.hasPrefix(BookPath.stagingPrefix) } }
        }
        try await edit(session, ["texts/intro.md": "Mine"])
        try await session.save()
        try write("Theirs", folder, try XCTUnwrap(shared.value))
        await session.checkOutside()
        _ = try await book.events.first { if case .notice(.kept("texts/intro.md", _)) = $0 { return true } else { return false } }
        await session.close()
    }

    /// Another program replaces a file again and again while it is saved without a pause. Each of its versions is seen by a save, or still there:
    /// in its place, or kept. On macOS 26, 14 of 2,000 were lost before a displaced file got another name for the last look.
    /// `IMAGEFLOW_BOOK_STRESS` is how many it writes; otherwise 1,000, or 200 in the full run, which waits for the disk.
    func testNoOutsideWriteIsLostBesideConstantSaves() throws {
        let given = ProcessInfo.processInfo.environment["IMAGEFLOW_BOOK_STRESS"].flatMap(Int.init) ?? (isFullRun ? 200 : 1000)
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
        let ended = DispatchSemaphore(value: 0), unread = Box(0), saver = BookSaver(folder: folder.path, state: nil, way: way)
        Thread.detachNewThread {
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
            usleep(UInt32.random(in: 0..<500, using: &dice))
            let theirs = "theirs \(number)"
            try write(theirs, folder, "texts/a.md")
            // The round that runs now may have read the file before; the next one has to find it.
            let round = rounds.value, end = Date().addingTimeInterval(20)
            while !seen.value.contains(theirs) && rounds.value < round + 3 && problem.value == nil {
                usleep(100)
                if Date() > end { problem.value = BookError.stillSaving }
            }
            if !seen.value.contains(theirs), try !BookFiles.names(in: folder.path).contains(where: { $0.contains("-kept-") && text(folder, $0) == theirs }) { lost.append(theirs) }
        }
        stop.value = true
        ended.wait()
        if let problem = problem.value { throw problem }
        // Of each that is kept the user is told.
        try saver.endAsides()
        XCTAssertEqual(saver.found.all.compactMap { if case .kept(_, let place) = $0 { return place.lastPathComponent } else { return nil } }.sorted(), Self.hidden(folder).sorted())
        if unread.value > 0 { print("Saves that could not read the file and were made again: \(unread.value)") }
        return lost
    }
}
