import XCTest
@testable import ImageFlowBook
import ImageFlowConcurrency
@testable import ImageFlowLocations

/// What a save that was cut off left aside, sessions that nobody holds, and what the app needs of the store to close and to quit.
final class BookRecoveryTests: BookTestCase {
    private func leftovers(_ folder: URL) throws -> [String] { try contents(folder).keys.filter { $0.contains(".tmp") } }
    private func putAside(_ folder: URL, _ path: String) throws {
        try FileManager.default.moveItem(atPath: folder.path + "/" + path, toPath: folder.path + "/" + BookPath.aside(path))
    }

    // MARK: - Files that are aside

    /// The process, or the disk, went while a text was aside, and the book is opened where no record of that save is.
    func testATextThatIsAsideIsBroughtBackOnAnotherMac() async throws {
        let long = "texts/new/" + String(repeating: "lang ", count: 40) + ".md"
        let folder = try makeBook()
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("texts/new"), withIntermediateDirectories: true)
        try write("Long", folder, long)
        try write(Self.project("Before").replacingOccurrences(of: "\"intro\":", with: "\"long\": \"\(long)\", \"intro\":"), folder, "project.json")
        for path in ["texts/intro.md", long] { try putAside(folder, path) }
        try FileManager.default.removeItem(at: folder.appendingPathComponent("texts/new"))

        // Read-only nothing is written, and the texts are there all the same.
        let before = try contents(folder), reader = try await open(folder, access: .readOnly)
        var documents = await reader.current.snapshot.documents
        XCTAssertEqual([documents["texts/intro.md"], documents[long]], [Data("Hello\n".utf8), Data("Long".utf8)])
        await reader.checkOutside()
        documents = await reader.current.snapshot.documents
        XCTAssertEqual(documents["texts/intro.md"], Data("Hello\n".utf8))
        XCTAssertEqual(try contents(folder), before)
        await reader.close()

        let session = try await open(folder)
        documents = await session.current.snapshot.documents
        XCTAssertEqual([documents["texts/intro.md"], documents[long]], [Data("Hello\n".utf8), Data("Long".utf8)])
        for path in ["texts/intro.md", long] { XCTAssertTrue(session.openNotices.contains(.broughtBack(path: path)), "\(session.openNotices)") }
        XCTAssertEqual(text(folder, "texts/intro.md"), "Hello\n")
        XCTAssertEqual(try leftovers(folder), [])
        await session.close()
        let again = try await open(folder)
        XCTAssertEqual(again.openNotices, [])
        await again.close()
    }

    /// While the book is open here: the text was not deleted.
    func testATextThatIsPutAsideWhileTheBookIsOpenIsNotDeleted() async throws {
        let folder = try makeBook(), book = try await opened(folder), session = book.session
        try putAside(folder, "texts/intro.md")
        await session.checkOutside()
        let state = await session.current
        XCTAssertEqual(state.snapshot.documents["texts/intro.md"], Data("Hello\n".utf8))
        XCTAssertEqual(text(folder, "texts/intro.md"), "Hello\n")
        await session.close()
        let said = await book.events.rest()
        XCTAssertEqual(said, [.notice(.broughtBack(path: "texts/intro.md"))])
    }

    /// Nobody knows whether an exchange was made, and the staging file cannot be renamed either. It may be the only copy of theirs, so
    /// neither the next save nor the next opening sweeps it. Without a note either, that holds until the app quits.
    func testAFileInDoubtThatCannotBeNamedIsNotSwept() async throws {
        guard try exchanges(work) else { throw XCTSkip("no exchange here") }
        for (reopens, notes) in [(false, true), (true, true), (false, false), (true, false)] {
            let folder = try makeBook("\(reopens)-\(notes).imageflow"), file = folder.path + "/texts/intro.md"
            let book = try await opened(folder), session = book.session, made = Box(false), isBusy = Box(false), cannotKeep = Box(true)
            try await edit(session, ["texts/intro.md": "Mine"])
            try await BookFiles.$fault.withValue({ call, path in
                if isBusy.value && (call == .look && path.hasPrefix(folder.path + "/") || call == .rename && path == file) { return EAGAIN }
                if !notes && call == .open && path.contains("/doubt-") { return EAGAIN }
                if cannotKeep.value && call == .rename && path.contains("-kept-") { return EAGAIN }
                guard call == .rename, !made.value, path == file else { return nil }
                made.value = true
                let staged = (try? BookFiles.names(in: folder.path).filter(BookPath.isStaging)) ?? []
                do { try Data("Theirs".utf8).write(to: URL(fileURLWithPath: file), options: .atomic) } catch { XCTFail("\(error)") }
                XCTAssertEqual(renamex_np(folder.path + "/" + (staged.first ?? ""), file, UInt32(RENAME_SWAP)), 0)
                isBusy.value = true
                return EINTR
            }) {
                guard case .saveInterrupted? = await error({ try await session.save() }) else { return XCTFail("not interrupted") }
                isBusy.value = false
                func left() throws -> [String?] { try leftovers(folder).map { text(folder, $0) } }
                let second = await error { try await session.save() }
                XCTAssertNotNil(second)
                XCTAssertEqual(try left(), ["Theirs"], "swept by the next save")
                cannotKeep.value = false
                var notices: [BookNotice] = []
                if reopens {
                    await session.abandon()
                    let next = try await open(folder)
                    notices = next.openNotices
                    await next.close()
                } else {
                    try await session.save()
                    await session.close()
                    notices = await book.events.rest().compactMap { if case .notice(let notice) = $0 { return notice } else { return nil } }
                }
                guard case .kept(path: "texts/intro.md", at: let place)? = notices.last else { return XCTFail("\(notices)") }
                XCTAssertEqual(try String(contentsOf: place, encoding: .utf8), "Theirs")
                XCTAssertEqual(try left(), ["Theirs"])
            }
        }
    }

    /// A staging file with another program's text, and state that says so, but not under this folder; or a note that was cut off.
    func testAFileInDoubtIsKeptWhereverTheBookIsOpened() async throws {
        enum Kind: String, CaseIterable { case here, moved, copied, unfinished, damaged }
        for kind in Kind.allCases {
            let folder = try makeBook("\(kind).imageflow"), id = Self.id, slot = BookPath.staging()
            try await visit(folder)
            try write("Theirs", folder, slot)
            let state = try XCTUnwrap(try StateFolder(existing: try stateFolder(id)))
            if kind == .unfinished {
                _ = try PendingSave.publish([FileChange(path: "texts/intro.md", before: Data("Hello\n".utf8), after: Data("Mine".utf8))],
                                            slots: ["texts/intro.md": slot], state: state)
            } else { try write(kind == .damaged ? "" : "\n\ntexts/intro.md", state.url, "doubt-" + slot) }
            var place = folder
            if ![.here, .damaged].contains(kind) { place = try copy(folder, "\(kind)-there.imageflow") }
            if [.moved, .unfinished].contains(kind) { try FileManager.default.removeItem(at: folder) }

            let session = try await open(place)
            let kept = session.openNotices.compactMap { notice -> (String, URL)? in if case .kept(let path, let url) = notice { return (path, url) } else { return nil } }
            XCTAssertEqual(kept.map(\.0), [kind == .damaged ? "texts" : "texts/intro.md"], "\(kind): \(session.openNotices)")
            XCTAssertEqual(try kept.first.map { try String(contentsOf: $0.1, encoding: .utf8) }, "Theirs", "\(kind)")
            XCTAssertEqual(try leftovers(place), kept.map { $0.1.lastPathComponent }, "\(kind)")
            await session.close()
            let again = try await visit(place)
            XCTAssertEqual(again.notices, [], "\(kind)")
            if kind == .copied {
                // The note is about the original, too.
                let original = try await visit(folder)
                guard case .kept? = original.notices.first else { XCTFail("\(original.notices)"); continue }
            }
        }
    }

    /// A save was cut off with the only old version aside, and then its folder went, or a file took the folder's place.
    func testAFileThatIsAsideWithoutItsFolderIsNotLost() async throws {
        let folder = try makeBook(), id = Self.id, path = "texts/a/b.md"
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("texts/a"), withIntermediateDirectories: true)
        try write("Old", folder, path)
        let session = try await open(folder), cuts = Box<[(URL, BookLocations)]>([])
        await session.setWay(.aside)
        await session.setProbe { [afterACrash] step in
            guard step == .looked(path) else { return }
            cuts.value = try (1...3).map { try afterACrash(of: folder, id: id, number: $0) }
        }
        try await edit(session, [path: "New"])
        try await session.save()
        await session.close()
        XCTAssertEqual(cuts.value.count, 3)
        for (place, _) in cuts.value { try FileManager.default.removeItem(at: place.appendingPathComponent("texts/a")) }

        // Where the record is, the save is finished.
        var (place, places) = cuts.value[0]
        var opened = try await BookSession.open(place, locations: places, rules: TestRules(), outsideChanges: .watched, saving: .onRequest)
        XCTAssertEqual(opened.openNotices, [])
        XCTAssertEqual(text(place, path), "New")
        XCTAssertEqual(try leftovers(place), [])
        await opened.close()

        // On another Mac the old version comes back.
        place = cuts.value[1].0
        opened = try await BookSession.open(place, locations: BookLocations(books: work.appendingPathComponent("other")), rules: TestRules(), outsideChanges: .watched, saving: .onRequest)
        XCTAssertEqual(opened.openNotices, [.broughtBack(path: path)])
        XCTAssertEqual(text(place, path), "Old")
        await opened.close()

        // It cannot be where it was, with the record or without. The book opens all the same.
        (place, places) = cuts.value[2]
        try write("A file", place, "texts/a")
        let bare = try makeBook("Bare.imageflow")
        try write("Old", bare, BookPath.aside(path))
        try write("A file", bare, "texts/a")
        for (place, places) in [(place, places), (bare, locations)] {
            opened = try await BookSession.open(place, locations: places, rules: TestRules(), outsideChanges: .watched, saving: .onRequest)
            guard case .kept(path: path, at: let kept)? = opened.openNotices.first else { return XCTFail("\(opened.openNotices)") }
            XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "Old")
            XCTAssertEqual(text(place, "texts/a"), "A file")
            XCTAssertEqual(try leftovers(place), [kept.lastPathComponent])
            await opened.close()
        }
    }

    // MARK: - Opening and reading

    /// Whoever has the folder has a manifest away for an instant, as a save on HFS+ does.
    func testOpeningDoesNotLookAtABookThatIsBeingSaved() async throws {
        for access in [BookAccess.edit, .readOnly] {
            let folder = try makeBook("\(access).imageflow"), file = folder.path + "/project.json"
            let asked = Box(0), go = DispatchSemaphore(value: 0)
            let (inside, entered) = AsyncStream<Void>.makeStream()
            DispatchQueue.global().async {
                NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: nil) { _ in
                    XCTAssertEqual(rename(file, file + ".away"), 0)
                    entered.yield()
                    go.wait()
                    XCTAssertEqual(rename(file + ".away", file), 0)
                }
            }
            for await _ in inside { break }
            let opening = BookFiles.$fault.withValue({ call, path in
                if call == .open && path == folder.path { asked.value += 1 }
                return nil
            }) { Task { [locations] in try await BookSession.open(folder, locations: locations, rules: TestRules(), outsideChanges: .watched, access: access, saving: .onRequest) } }
            // It is at the book, and now waits for its turn. If it did not, it would find no manifest and fail.
            try await until("it opens the folder") { asked.value > 0 }
            try await Task.sleep(nanoseconds: 100_000_000)
            go.signal()
            let session = try await opening.value
            await session.close()
        }
    }

    // MARK: - Sessions that nobody holds

    private func letGo(_ folder: URL, _ saving: BookSaving, _ use: (BookSession) async throws -> Void) async throws {
        let session = try await BookSession.open(folder, locations: locations, rules: TestRules(), outsideChanges: .reportedByHost, saving: saving)
        try await use(session)
    }

    /// No save is tried again, and nobody has the session. The app finds it when the book is opened again.
    func testASessionThatNobodyHoldsIsFoundByItsBook() async throws {
        let folder = try makeBook(), clock = ManualClock(), fails = Box(true)
        var saving = clock.saving
        saving.retries = []
        let none = await BookSession.session(at: folder)
        XCTAssertNil(none)
        try await letGo(folder, saving) { session in
            await session.setProbe { if fails.value && $0 == .checked { throw noSpace } }
            try await self.edit(session, ["texts/intro.md": "Mine"])
            let events = Listener(session.events)
            try await clock.sleeper(for: 0.3)
            clock.advance(0.3)
            _ = try await events.first { $0 == .saveFailed(.diskFull) }
        }
        try await clock.only()
        await assertThrows(.alreadyOpen) { try await self.open(folder) }
        let renamed = work.appendingPathComponent("Renamed.imageflow", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: renamed)
        let there = await BookSession.session(at: renamed), found = try XCTUnwrap(there)
        // Whoever comes now is told what is wrong.
        let events = Listener(found.events)
        _ = try await events.first { $0 == .saveFailed(.diskFull) }
        fails.value = false
        try await found.save()
        let result = try await closes(found)
        XCTAssertEqual(result, .closed)
        XCTAssertEqual(text(renamed, "texts/intro.md"), "Mine")
        let after = await BookSession.session(at: renamed)
        XCTAssertNil(after)
        XCTAssertTrue(BookSession.live.isEmpty)
        try await open(renamed).close()
    }

    /// Without an edit: the book on disk is broken or gone, and the session has the last good one.
    func testTheOnlyGoodVersionIsNotLetGo() async throws {
        for isGone in [false, true] {
            let folder = try makeBook("\(isGone).imageflow"), clock = ManualClock()
            weak var watched: BookSession?
            try await letGo(folder, clock.saving) { session in
                watched = session
                if isGone { try FileManager.default.removeItem(at: folder) } else { try self.write("{ broken", folder, "project.json") }
                await session.checkOutside()
            }
            let kept = try XCTUnwrap(BookSession.live.first, "dropped with the last good book")
            XCTAssertTrue(kept === watched)
            if isGone {
                _ = try await kept.rescue(to: work.appendingPathComponent("Rescued.imageflow"))
                await kept.abandon()
            } else {
                let state = await kept.current
                _ = try await kept.resolve(try XCTUnwrap(state.outsideChange).id, keeping: .mine)
                try await kept.save()
                XCTAssertEqual(text(folder, "project.json"), Self.project("Before"))
            }
        }
        // The one that is whole again is held by nobody any more.
        try await until("it is gone") { BookSession.live.isEmpty }
    }

    func testClosingAllBooksClosesAllOrNone() async throws {
        let (good, bad) = (try makeBook("Good.imageflow"), try makeBook("Bad.imageflow")), fails = Box(true)
        let (one, two) = (try await opened(good), try await opened(bad))
        await two.session.setProbe { if fails.value && $0 == .checked { throw noSpace } }
        for book in [one, two] { try await edit(book.session, ["texts/intro.md": "Mine"]) }
        var left = await BookSession.closeAll()
        XCTAssertEqual(left.map(\.reason), [.diskFull])
        XCTAssertTrue(left.first?.session === two.session)
        XCTAssertEqual(text(good, "texts/intro.md"), "Mine")
        // Both go on.
        for book in [one, two] { try await edit(book.session, ["texts/intro.md": "More"]) }
        await assertThrows(.alreadyOpen) { try await self.open(good) }
        fails.value = false
        left = await BookSession.closeAll()
        XCTAssertTrue(left.isEmpty)
        XCTAssertTrue(BookSession.live.isEmpty)
        for folder in [good, bad] {
            XCTAssertEqual(text(folder, "texts/intro.md"), "More")
            try await open(folder).close()
        }
    }

    /// Quitting all the same: what cannot be saved is dropped, and a save that hangs is not waited for longer than was said.
    func testAbandoningAllBooks() async throws {
        let (one, two) = (try await opened(try makeBook("One.imageflow")), try await opened(try makeBook("Two.imageflow")))
        let gate = Gate { $0 == .checked }
        await two.session.setProbe(gate.probe)
        for book in [one, two] { try await edit(book.session, ["texts/intro.md": "Mine"]) }
        try await two.clock.sleeper(for: 0.3)
        two.clock.advance(0.3)
        _ = try await gate.next()
        let quitting = Task { await BookSession.abandonAll(within: 9) }
        try await two.clock.sleeper(for: 9)
        two.clock.advance(9)
        try await FirstAnswer<Void>.answer(within: .seconds(60)) { await quitting.value }
        XCTAssertEqual(BookSession.live.count, 1, "its save still runs")
        gate.release()
        try await until("the save has ended") { BookSession.live.isEmpty }
    }

    // MARK: - Closing in two halves

    func testABookThatIsPreparedToCloseCanGoOn() async throws {
        let folder = try makeBook(), book = try await opened(folder), session = book.session
        try await edit(session, ["texts/intro.md": "Mine"])
        for _ in 1...2 {
            let problem = await session.prepareToClose()
            XCTAssertNil(problem)
        }
        XCTAssertEqual(text(folder, "texts/intro.md"), "Mine")
        await assertThrows(.closed) { try await self.edit(session, ["texts/intro.md": "Refused"]) }
        await assertThrows(.alreadyOpen) { try await self.open(folder) }
        await session.resume()
        await session.resume()
        try await edit(session, ["texts/intro.md": "More"])
        try await book.clock.sleeper(for: 0.3)

        // `finish` drops nothing: without the first half it is the whole.
        await session.setProbe { if $0 == .checked { throw noSpace } }
        var result = await session.finish()
        XCTAssertEqual(result, .notSaved(.diskFull))
        var problem = await session.prepareToClose()
        XCTAssertEqual(problem, .diskFull)
        try await edit(session, ["texts/intro.md": "Last"])
        await session.setProbe { _ in }
        problem = await session.prepareToClose()
        XCTAssertNil(problem)
        // Another program breaks the book in between.
        try write("{ broken", folder, "project.json")
        await session.checkOutside()
        result = await session.finish()
        guard case .notSaved = result else { return XCTFail("\(result)") }
        try write(Self.project("Before"), folder, "project.json")
        await session.checkOutside()
        result = await session.finish()
        XCTAssertEqual(result, .closed)
        XCTAssertEqual(text(folder, "texts/intro.md"), "Last")
        await session.resume()
        await assertThrows(.closed) { try await self.edit(session, [:]) }
        try await open(folder).close()
    }

    // MARK: - The system

    /// On an iPad the time after the user left the app is asked for once for all books, given back when the last one is safe, and asked for anew once it was up.
    func testTheTimeInTheBackgroundIsHeldOnce() async throws {
        let blocks = Box<[@Sendable (Bool) -> Void]>([]), ended = Box<Int>(0)
        let time = BackgroundTime { _, block in
            blocks.value.append(block)
            Thread.detachNewThread { block(false); ended.value += 1 }
        }
        time.hold(true)
        time.hold(true)
        XCTAssertEqual(blocks.value.count, 1)
        time.hold(false)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(ended.value, 0, "One book is still not safe")
        time.hold(false)
        try await until("the activity ends") { ended.value == 1 }
        // The time is up before the save is done.
        time.hold(true)
        XCTAssertEqual(blocks.value.count, 2)
        blocks.value[1](true)
        try await until("the activity that is up ends") { ended.value == 2 }
        time.hold(true)
        XCTAssertEqual(blocks.value.count, 3, "Another edit asks again")
        time.hold(false)
        time.hold(false)
        try await until("the last one ends") { ended.value == 3 }
    }

    /// The folder of a book that came from Files is the app's only while it says so: as long as the session is open, also where the book moved, and not after a book that did not open.
    func testTheFolderIsAccessedAsLongAsTheBookIsOpen() async throws {
        let calls = Box<[String]>([])
        let scope = SecurityScope(isNeeded: true, start: { url in calls.value.append("start " + url.lastPathComponent); return true }, stop: { url in calls.value.append("stop " + url.lastPathComponent) })
        let none = URL(fileURLWithPath: NSTemporaryDirectory() + UUID().uuidString)
        _ = await error { _ = try await BookSession.open(none, locations: self.locations, rules: TestRules(), outsideChanges: .reportedByHost, folderAccess: FileAccess(none, scope)) }
        XCTAssertEqual(calls.value, ["start " + none.lastPathComponent, "stop " + none.lastPathComponent])
        calls.value = []
        let folder = try makeBook(), session = try await BookSession.open(folder, locations: locations, rules: TestRules(), outsideChanges: .reportedByHost, folderAccess: FileAccess(folder, scope))
        XCTAssertEqual(calls.value, ["start " + folder.lastPathComponent])
        try await edit(session, ["texts/intro.md": "Mine"])
        try await session.save()
        let other = folder.deletingLastPathComponent().appendingPathComponent("Moved.imageflow")
        try FileManager.default.moveItem(at: folder, to: other)
        try await session.moved(to: other, folderAccess: FileAccess(other, scope))
        XCTAssertEqual(calls.value, ["start " + folder.lastPathComponent, "start Moved.imageflow", "stop " + folder.lastPathComponent])
        await session.close()
        XCTAssertEqual(calls.value.last, "stop Moved.imageflow")
        XCTAssertEqual(calls.value.count, 4)
    }

    /// From before an edit is answered until it is safe the system may not end the process.
    func testTheProcessIsHeldWhileSomethingIsUnsaved() async throws {
        let folder = try makeBook(), clock = ManualClock(), holds = Box<[Bool]>([])
        var saving = clock.saving
        saving.holdsProcess = { holds.value.append($0) }
        let session = try await open(folder, saving: saving, outsideChanges: .reportedByHost)
        await session.setProbe { if $0 == .checked { throw noSpace } }
        XCTAssertEqual(holds.value, [])
        try await edit(session, ["texts/intro.md": "Mine"])
        XCTAssertEqual(holds.value, [true])
        _ = await error { try await session.save() }
        XCTAssertEqual(holds.value, [true])
        await session.setProbe { _ in }
        try await session.save()
        XCTAssertEqual(holds.value, [true, false])
        try write("{ broken", folder, "project.json")
        await session.checkOutside()
        XCTAssertEqual(holds.value, [true, false, true])
        await session.abandon()
        XCTAssertEqual(holds.value, [true, false, true, false])

        // A save that was abandoned in the middle still writes.
        let other = try makeBook("Other.imageflow"), last = try await open(other, saving: saving, outsideChanges: .reportedByHost), gate = Gate { $0 == .checked }
        await last.setProbe(gate.probe)
        holds.value = []
        try await edit(last, ["texts/intro.md": "Mine"])
        let save = Task { try await last.save() }
        _ = try await gate.next()
        let abandoning = Task { await last.abandon(within: 9) }
        try await clock.sleeper(for: 9)
        clock.advance(9)
        await abandoning.value
        XCTAssertEqual(holds.value, [true])
        gate.release()
        _ = try? await save.value
        try await until("it is over") { holds.value == [true, false] }
    }
}
