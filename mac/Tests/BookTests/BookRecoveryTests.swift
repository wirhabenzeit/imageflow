import XCTest
@testable import ImageFlowBook

/// What a save that was cut off left aside, sessions that nobody holds, and what the app needs of the store to close and to quit.
final class BookRecoveryTests: BookTestCase {
    private func leftovers(_ folder: URL) throws -> [String] { try contents(folder).keys.filter { $0.contains(".tmp") } }
    private func putAside(_ folder: URL, _ path: String) throws {
        try FileManager.default.moveItem(atPath: folder.path + "/" + path, toPath: folder.path + "/" + BookPath.aside(path))
    }

    // MARK: - Files that are aside

    func testTheNameOfAFileThatIsAsideSaysWhichItIs() {
        let long = "texts/" + String(repeating: "lang ", count: 40) + ".md"
        for path in ["texts/intro.md", "project.json", "texts/ein Ordner/Ærø?>~.md"] {
            let name = BookPath.aside(path)
            XCTAssertTrue(BookPath.isAside(name) && BookPath.ignores(name) && !BookPath.isStaging(name))
            XCTAssertEqual(BookPath.path(ofAside: name, known: []), path)
        }
        XCTAssertLessThan(BookPath.aside(long).utf8.count, 255)
        XCTAssertNil(BookPath.path(ofAside: BookPath.aside(long), known: ["texts/intro.md"]))
        XCTAssertEqual(BookPath.path(ofAside: BookPath.aside(long), known: ["texts/intro.md", long]), long)
        // A path that is not of the book, or not the one the digest is of, is none.
        for path in ["../outside.md", "photos/one.jpg"] { XCTAssertNil(BookPath.path(ofAside: BookPath.aside(path), known: [path])) }
        let other = BookPath.aside("texts/a.md").prefix(53) + BookPath.aside("texts/b.md").dropFirst(53)
        XCTAssertNil(BookPath.path(ofAside: String(other), known: []))
    }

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

    /// The file has a successor, or nobody knows which file it is: both versions stay.
    func testAFileThatIsAsideBesideAnotherIsKeptAndReported() async throws {
        let folder = try makeBook(), long = "texts/" + String(repeating: "lang ", count: 40) + ".md"
        try write("Aside", folder, BookPath.aside("texts/intro.md"))
        try write("Old\n", folder, BookPath.aside("texts/old.md"))
        try write("Unknown", folder, BookPath.aside(long))
        let session = try await open(folder)
        var kept: [String: String] = [:]
        for case .kept(let path, let place) in session.openNotices { kept[path] = try String(contentsOf: place, encoding: .utf8) }
        XCTAssertEqual(kept, ["texts/intro.md": "Aside", "texts": "Unknown"], "the one that is the same is not worth a word")
        XCTAssertEqual(text(folder, "texts/intro.md"), "Hello\n")
        XCTAssertEqual(try leftovers(folder).count, 2)
        XCTAssertEqual(try leftovers(folder).filter(BookPath.isAside), [])
        await session.close()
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

    /// A save finds a file aside that it does not know. It is kept, and said, also when the save then fails.
    func testAFileThatASaveFindsAsideIsReported() async throws {
        for fails in [false, true] {
            let folder = try makeBook("\(fails).imageflow"), book = try await opened(folder), session = book.session
            await session.setWay(.aside)
            try write("Aside", folder, BookPath.aside("texts/intro.md"))
            try await edit(session, ["texts/intro.md": "Mine"])
            if fails { await session.setProbe { if $0 == .looked("texts/intro.md") { throw noSpace } } }
            let problem = await error { try await session.save() }
            XCTAssertEqual(problem, fails ? .diskFull : nil)
            let event = try await book.events.first { if case .notice(.kept) = $0 { return true } else { return false } }
            guard case .notice(.kept(path: "texts/intro.md", at: let place)) = event else { return XCTFail("\(event)") }
            XCTAssertEqual(try String(contentsOf: place, encoding: .utf8), "Aside")
            XCTAssertEqual(text(folder, "texts/intro.md"), fails ? "Hello\n" : "Mine")
            await session.abandon()
        }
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
        await session.setProbe { step in
            guard step == .looked(path) else { return }
            cuts.value = try (1...3).map { try self.afterACrash(of: folder, id: id, number: $0) }
        }
        try await edit(session, [path: "New"])
        try await session.save()
        await session.close()
        XCTAssertEqual(cuts.value.count, 3)
        for (place, _) in cuts.value { try FileManager.default.removeItem(at: place.appendingPathComponent("texts/a")) }

        // Where the record is, the save is finished.
        var (place, places) = cuts.value[0]
        var opened = try await BookSession.open(place, locations: places, rules: TestRules(), saving: .onRequest)
        XCTAssertEqual(opened.openNotices, [])
        XCTAssertEqual(text(place, path), "New")
        XCTAssertEqual(try leftovers(place), [])
        await opened.close()

        // On another Mac the old version comes back.
        place = cuts.value[1].0
        opened = try await BookSession.open(place, locations: BookLocations(books: work.appendingPathComponent("other")), rules: TestRules(), saving: .onRequest)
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
            opened = try await BookSession.open(place, locations: places, rules: TestRules(), saving: .onRequest)
            guard case .kept(path: path, at: let kept)? = opened.openNotices.first else { return XCTFail("\(opened.openNotices)") }
            XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "Old")
            XCTAssertEqual(text(place, "texts/a"), "A file")
            XCTAssertEqual(try leftovers(place), [kept.lastPathComponent])
            await opened.close()
        }
    }

    /// Said on another Mac. On this one the save is finished, and there is nothing to say.
    func testAManifestThatIsPutBackIsReported() async throws {
        let folder = try makeBook(), id = Self.id, session = try await open(folder), cut = Box<(URL, BookLocations)?>(nil)
        await session.setWay(.aside)
        await session.setProbe { if $0 == .looked("project.json") { cut.value = try self.afterACrash(of: folder, id: id, number: 1) } }
        try await edit(session, ["project.json": Self.project("Mine")])
        try await session.save()
        await session.close()
        let (place, places) = try XCTUnwrap(cut.value), there = try copy(place, "There.imageflow")
        for (place, places, notices, title) in [(place, places, [], "Mine"), (there, BookLocations(books: work.appendingPathComponent("other")), [BookNotice.broughtBack(path: "project.json")], "Before")] {
            let opened = try await BookSession.open(place, locations: places, rules: TestRules(), saving: .onRequest)
            XCTAssertEqual(opened.openNotices, notices)
            XCTAssertEqual(text(place, "project.json"), Self.project(title, id: id))
            await opened.close()
        }
    }

    // MARK: - Opening and reading

    /// A program makes a backup: it renames the file that is being read, and writes a new one.
    func testAFileThatIsRenamedWhileItIsReadIsReadAnew() throws {
        let folder = try makeBook(), file = folder.path + "/texts/intro.md", isOpen = Box(false), done = Box(false)
        let bytes = try BookFiles.$fault.withValue({ call, path in
            guard path == file, !done.value else { return nil }
            if call == .open { isOpen.value = true }
            if call == .look && isOpen.value {
                done.value = true
                XCTAssertEqual(rename(file, file + "~"), 0)
                do { try Data("New".utf8).write(to: URL(fileURLWithPath: file)) } catch { XCTFail("\(error)") }
            }
            return nil
        }) { try BookFiles.read(file, maximum: 1000, exactName: true) }
        XCTAssertTrue(done.value)
        XCTAssertEqual(bytes, Data("New".utf8))

        // Another case is still another name, and a file with two names has both.
        if link(file, folder.path + "/texts/second.md") == 0 {
            for name in ["intro.md", "second.md"] { XCTAssertEqual(try BookFiles.read(folder.path + "/texts/" + name, maximum: 1000, exactName: true), bytes) }
        }
        XCTAssertThrowsError(try BookFiles.read(folder.path + "/texts/INTRO.md", maximum: 1000, exactName: true)) { XCTAssertTrue(BookFiles.isMissing($0), "\($0)") }
    }

    /// The manifest cannot be put back. The app is told what to do, and that works.
    func testABookThatCannotBeWrittenWithAManifestAsideOpensReadOnly() async throws {
        try XCTSkipUnless(keepsPermissions(), "the folder cannot be locked")
        let folder = try makeBook()
        try putAside(folder, "project.json")
        chmod(folder.path, 0o555)
        defer { chmod(folder.path, 0o755) }
        await assertThrows(.notWritable("Book.imageflow")) { try await self.open(folder) }
        XCTAssertEqual(try names(), [])
        let session = try await open(folder, access: .readOnly)
        let documents = await session.current.snapshot.documents
        XCTAssertEqual(documents["project.json"], Data(Self.project("Before").utf8))
        XCTAssertNotNil(documents["photos.json"])
        await session.close()
    }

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
            }) { Task { try await self.open(folder, access: access) } }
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
        let session = try await BookSession.open(folder, locations: locations, rules: TestRules(), saving: saving)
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

    /// A book with nothing to save breaks on the disk while another one is still saving. It is not closed, and goes on.
    func testABookThatBreaksWhileAllCloseGoesOn() async throws {
        let (one, two) = (try await opened(try makeBook("One.imageflow")), try await opened(try makeBook("Two.imageflow")))
        let session = one.session, folder = await session.current.snapshot.folder, good = try XCTUnwrap(text(folder, "project.json"))
        let gate = Gate { $0 == .checked }
        await two.session.setProbe(gate.probe)
        try await edit(two.session, ["texts/intro.md": "Mine"])
        let quitting = Task { await BookSession.closeAll() }
        _ = try await gate.next()
        try await until("it is prepared") { await session.isPrepared }
        try write("{ broken", folder, "project.json")
        await session.checkOutside()
        gate.open()
        let left = await quitting.value
        XCTAssertEqual(left.count, 1)
        XCTAssertTrue(left.first?.session === session)
        XCTAssertTrue(BookSession.live.allSatisfy { $0 === session }, "the other one is closed")
        try write(good, folder, "project.json")
        await session.checkOutside()
        try await edit(session, ["texts/intro.md": "Later"])
        // It also saves by itself again.
        try await one.clock.sleeper(for: 0.3)
        one.clock.advance(0.3)
        _ = try await one.states.first(from: 1) { !$0.hasUnsavedEdits && $0.durable == $0.current && $0.problem == nil && $0.pending == [] && self.text(folder, "texts/intro.md") == "Later" }
        await session.close()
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
        try await RulesCall<Void>.answer(within: 60) { await quitting.value }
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

    /// From before an edit is answered until it is safe the system may not end the process.
    func testTheProcessIsHeldWhileSomethingIsUnsaved() async throws {
        let folder = try makeBook(), clock = ManualClock(), holds = Box<[Bool]>([])
        var saving = clock.saving
        saving.holdsProcess = { holds.value.append($0) }
        let session = try await open(folder, saving: saving)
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
        let other = try makeBook("Other.imageflow"), last = try await open(other, saving: saving), gate = Gate { $0 == .checked }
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

    /// Each listener hears everything from the present state on.
    func testEachListenerBeginsWithHowThingsAre() async throws {
        let folder = try makeBook(), book = try await opened(folder), session = book.session
        let first = await session.current.durability
        try await edit(session, ["project.json": Self.project("Mine")])
        let edited = await session.current.durability
        let late = Listener(session.durability)
        try write(Self.project("Theirs"), folder, "project.json")
        await session.checkOutside()
        let found = await session.current.outsideChange, change = try XCTUnwrap(found)
        let conflict = Listener(session.events)
        _ = try await conflict.first { $0 == .conflict(change) }
        _ = try await session.resolve(change.id, keeping: .mine)
        let after = Listener(session.events)
        try await session.save()
        try write("Theirs", folder, "texts/old.md")
        await session.checkOutside()
        let end = await session.current
        await session.close()
        let (all, some) = (await book.states.rest(), await late.rest())
        XCTAssertEqual(all.first, first)
        XCTAssertEqual(all.dropFirst().first, edited)
        XCTAssertEqual(some, Array(all.dropFirst()))
        XCTAssertEqual(some.last, end.durability)
        let reloaded = BookEvent.reloaded(end.snapshot.revision, paths: ["texts/old.md"])
        let (heard, told, rest) = (await book.events.rest(), await conflict.rest(), await after.rest())
        XCTAssertEqual(heard, [.conflict(change), reloaded])
        XCTAssertEqual(told, heard)
        XCTAssertEqual(rest, [reloaded], "the conflict was over")
        let over = await Listener(session.durability).rest()
        XCTAssertEqual(over, [end.durability])
    }

    /// A notice that comes before anybody listens is not lost, and not said twice.
    func testANoticeWaitsForTheFirstListener() async throws {
        let folder = try makeBook()
        let session = try await BookSession.open(folder, locations: locations, rules: TestRules(), saving: ManualClock().saving)
        try putAside(folder, "texts/intro.md")
        await session.checkOutside()
        let (first, second) = (Listener(session.events), Listener(session.events))
        await session.close()
        let (heard, later) = (await first.rest(), await second.rest())
        XCTAssertEqual(heard, [.notice(.broughtBack(path: "texts/intro.md"))])
        XCTAssertEqual(later, [])
    }

    /// It takes no more and more memory, and still hears how things are in the end.
    func testAListenerThatDoesNotListenMissesOnlyTheOldest() async {
        let hub = Listeners([0]), most = Listeners<Int>.most, stream = hub.stream()
        for number in 1...most + 5 { hub.tell(number, keeps: true) { _ in [number] } }
        hub.end()
        let heard = await Listener(stream).rest()
        XCTAssertEqual(heard, Array(6...most + 5))
    }

    /// The date that `NSDocument` compares, from every way of saving.
    func testASaveSaysWhenTheFolderWasModified() async throws {
        func date(_ folder: URL) throws -> Date? { try FileManager.default.attributesOfItem(atPath: folder.path)[.modificationDate] as? Date }
        for way in BookSaver.Way.allCases where try way != .exchange || exchanges(work) {
            let folder = try makeBook("\(way).imageflow"), session = try await open(folder)
            await session.setWay(way)
            var state = await session.current
            XCTAssertEqual(state.folderModified, try date(folder))
            for files in [["texts/intro.md": "Mine"], ["texts/intro.md": "More", "project.json": Self.project("After"), "texts/new.md": "New"]] {
                // So that it shows in the date also where that is only of whole seconds.
                XCTAssertNoThrow(try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: folder.path))
                let edited = try await edit(session, files)
                let saved = try await session.save()
                XCTAssertEqual(saved.revision, edited.snapshot.revision)
                XCTAssertEqual(saved.folderModified, try date(folder), "\(way)")
                XCTAssertGreaterThan(try XCTUnwrap(saved.folderModified).timeIntervalSince1970, 1_000_000_001)
            }
            try write("Theirs", folder, "theirs.txt")
            await session.checkOutside()
            state = await session.current
            XCTAssertEqual(state.folderModified, try date(folder))
            await session.close()
        }
    }

    func testAnErrorSaysWhatToDo() {
        let url = URL(fileURLWithPath: "/x")
        let helpful: [BookError] = [.notABook(""), .newerFormat(9), .unreadable(file: "a", reason: ""), .interruptedSave(""), .unfinishedSync, .unfinishedSyncElsewhere(work), .syncStuck(.saveFailed("")), .syncStuck(.notWritable("a")), .alreadyOpen, .readOnly,
                                    .notWritable("a"), .changedOutside([]), .unresolvedConflict([]), .missing, .stillThere(url), .mayReturn(url), .rulesSilent,
                                    .saveInterrupted(""), .diskFull, .saveFailed(""), .stillSaving, .busy]
        for error in helpful {
            // As an alert of AppKit asks for it.
            let said = (error as NSError).localizedRecoverySuggestion
            XCTAssertEqual(said, error.recoverySuggestion)
            XCTAssertGreaterThan(said?.count ?? 0, 20, "\(error)")
        }
        XCTAssertEqual(Set(helpful.map(\.recoverySuggestion)).count, helpful.count - 1, "only a failed and an interrupted save have the same")
        for error in [BookError.staleRevision, .invalidChange(""), .nothingToAnswer, .closed] { XCTAssertNil(error.recoverySuggestion) }
    }
}
