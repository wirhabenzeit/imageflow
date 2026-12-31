import XCTest
@testable import ImageFlowBook

/// Which revision is shown, which is safe, and when the session saves by itself. No test waits for time to pass.
final class BookDurabilityTests: BookTestCase {
    private func documents(_ folder: URL) throws -> [String: Data] { try BookDisk.read(folder).documents }

    // MARK: - Edits do not wait

    func testAnEditIsShownWhileASaveIsHeldUp() async throws {
        let folder = try makeBook(), clock = ManualClock()
        let session = try await open(folder, saving: clock.saving, outsideChanges: .reportedByHost)
        let states = Listener(session.durability), gate = Gate { $0 == .recorded }
        await session.setProbe(gate.probe)
        let opened = await session.current.snapshot
        var now = await session.current.durability
        XCTAssertEqual(now, BookDurability(current: opened.revision, durable: opened.revision, writing: nil, pending: [], hasUnsavedEdits: false, problem: nil))

        let first = try await edit(session, ["project.json": Self.project("First"), "photos.json": "{}"])
        now = await session.current.durability
        XCTAssertEqual(now, BookDurability(current: first.snapshot.revision, durable: opened.revision, writing: nil, pending: ["photos.json", "project.json"],
                                           hasUnsavedEdits: true, problem: nil))
        XCTAssertEqual(try documents(folder), opened.documents, "written at once")
        try await clock.sleeper(for: 0.3)
        clock.advance(0.3)
        let stop = try await gate.next()
        XCTAssertEqual(stop, .at(.recorded))

        // The disk does not answer. Edits, Undo and Redo do.
        let second = try await edit(session, ["texts/intro.md": "Second"])
        _ = try await session.undo()
        let third = try await session.redo()
        now = await session.current.durability
        XCTAssertEqual(now, BookDurability(current: third!.snapshot.revision, durable: opened.revision, writing: first.snapshot.revision,
                                           pending: ["photos.json", "project.json", "texts/intro.md"], hasUnsavedEdits: true, problem: nil))
        XCTAssertEqual(third?.snapshot.documents, second.snapshot.documents)

        gate.open()
        let after = try await states.first { $0.durable == first.snapshot.revision }
        XCTAssertEqual(after, BookDurability(current: third!.snapshot.revision, durable: first.snapshot.revision, writing: nil, pending: ["texts/intro.md"],
                                             hasUnsavedEdits: true, problem: nil), "the end of an earlier save spoke for a later edit")
        XCTAssertNil(text(folder, "texts/intro.md").flatMap { $0 == "Second" ? $0 : nil })
        try await clock.sleeper(for: 0.3)
        clock.advance(0.3)
        _ = try await states.first { $0.durable == third!.snapshot.revision && !$0.hasUnsavedEdits }
        XCTAssertEqual(try documents(folder), third?.snapshot.documents)
        let closed = await session.close()
        XCTAssertEqual(closed, .closed)
    }

    /// Edits, Undo and Redo in any order between any two steps of saves, which end late, fail,
    /// or can neither end nor be taken back. After each move what the session says is compared with the disk.
    func testNoOrderOfEditsAndEndsOfSavesMakesAFalseClaim() async throws {
        struct Dice: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }
        var (saved, failed, interrupted, passed) = (0, 0, 0, 0)
        for seed in 1...8 as ClosedRange<UInt64> {
            var dice = Dice(state: seed)
            let folder = try makeBook("\(seed).imageflow")
            let session = try await open(folder, saving: ManualClock().timed(.onRequest), outsideChanges: .reportedByHost)
            let gate = Gate(), states = Listener(session.durability)
            // Half of the books are on a volume that cannot exchange two files.
            if seed % 2 == 0 { await session.setWay(.aside) }
            await session.setProbe(gate.probe)
            var held = [await session.current.snapshot.revision: await session.current.snapshot.documents]
            var order = [await session.current.snapshot.revision]
            var isSaving = false, broken = false

            for move in 1...250 {
                let there = "seed \(seed), move \(move)"
                func note(_ commit: BookCommit?) {
                    guard let snapshot = commit?.snapshot, held[snapshot.revision] == nil else { return }
                    held[snapshot.revision] = snapshot.documents
                    order.append(snapshot.revision)
                }
                func arrive() async throws {
                    if try await gate.next() == .ended { isSaving = false; await session.setProbe(gate.probe) }
                }
                switch Int.random(in: 0..<12, using: &dice) {
                case 0...2:
                    // Few versions, so that they come back.
                    let n = Int.random(in: 1...3, using: &dice)
                    note(try await edit(session, [["project.json": Self.project("\(n)")], ["photos.json": "{ \"p\(n)\": {} }"], ["texts/intro.md": "\(n)"],
                                                  ["texts/new.md": n == 1 ? nil : "\(n)"], ["project.json": Self.project("\(n)"), "texts/old.md": n == 1 ? nil : "\(n)"]]
                        .randomElement(using: &dice)!))
                case 3: note(try await session.undo())
                case 4: note(try await session.redo())
                case 5, 6:
                    guard !isSaving else { continue }
                    (isSaving, broken) = (true, false)
                    Task { do { try await session.save() } catch {}; gate.end() }
                    try await arrive()
                case 7 where isSaving && Int.random(in: 0..<3, using: &dice) == 0:
                    // From here on nothing works for this save, or only this once.
                    broken = Bool.random(using: &dice)
                    gate.release(failing: noSpace)
                    try await arrive()
                default:
                    guard isSaving else { continue }
                    gate.release(failing: broken ? noSpace : nil)
                    try await arrive()
                }

                let state = await session.current
                let (now, raw) = (state.durability, try documents(folder))
                XCTAssertEqual(now.current, state.snapshot.revision, there)
                XCTAssertEqual(state.snapshot.documents, held[now.current], there)
                for (path, bytes) in state.snapshot.documents where !now.pending.contains(path) { XCTAssertEqual(raw[path], bytes, "\(there): \(path) is said to be saved") }
                let safe = try now.durable.map { try XCTUnwrap(held[$0], there) }
                if let writing = try now.writing.map({ try XCTUnwrap(held[$0], there) }) {
                    XCTAssertTrue(now.hasUnsavedEdits, there)
                    // For an instant a file can be aside.
                    func isAside(_ path: String) -> Bool { FileManager.default.fileExists(atPath: folder.path + "/" + BookPath.aside(path)) }
                    if let safe { for path in Set(raw.keys).union(safe.keys).union(writing.keys) where raw[path] != nil || !isAside(path) { XCTAssertTrue(raw[path] == safe[path] || raw[path] == writing[path], "\(there): \(path)") } }
                } else if let safe {
                    XCTAssertEqual(raw, safe, "\(there): the durable revision is not on disk")
                    XCTAssertEqual(now.hasUnsavedEdits, raw != state.snapshot.documents, there)
                }
                if now.durable == now.current { XCTAssertEqual(raw, state.snapshot.documents, there); passed += 1 }
                if !isSaving { if now.writing != nil { interrupted += 1 } else if now.problem != nil { failed += 1 } else if !now.hasUnsavedEdits { saved += 1 } }
            }
            await session.setProbe { _ in }
            while isSaving { gate.release(); if try await gate.next() == .ended { isSaving = false } }
            let end = try await session.save()
            XCTAssertEqual(try documents(folder), held[end.revision])
            XCTAssertNil(try pending())
            await session.close()
            let indices = await states.rest().compactMap(\.durable).map { order.firstIndex(of: $0) ?? -1 }
            XCTAssertEqual(indices, indices.sorted(), "seed \(seed): an earlier save's end took the place of a later one's")
        }
        // The moves reached what they are for.
        for (what, count) in [("saved", saved), ("failed", failed), ("interrupted", interrupted), ("safe", passed)] { XCTAssertGreaterThan(count, 20, what) }
    }

    // MARK: - When

    // MARK: - Failures

    func testAFailedSaveKeepsTheEditsSaysSoOnceAndTriesAgain() async throws {
        for (code, expected) in [(ENOSPC, BookError.diskFull), (EDQUOT, .diskFull), (EACCES, .notWritable("Book.imageflow")), (EROFS, .notWritable("Book.imageflow")),
                                 (EIO, .saveFailed("Writing x: Input/output error"))] {
            try? FileManager.default.removeItem(at: work.appendingPathComponent("Book.imageflow"))
            let folder = try makeBook(), clock = ManualClock(), before = try contents(folder)
            let session = try await open(folder, saving: clock.saving, outsideChanges: .reportedByHost)
            let states = Listener(session.durability), events = Listener(session.events), attempts = Box(0)
            await session.setProbe { step in
                if step == .checked { attempts.value += 1 }
                if step == .staged("texts/intro.md") { throw BookFiles.failure("Writing", "x", code) }
            }
            let opened = await session.current.snapshot.revision
            try await edit(session, ["project.json": Self.project("First"), "texts/intro.md": "First"])
            try await clock.sleeper(for: 0.3)
            clock.advance(0.3)
            for (attempt, wait) in [2, 5, 15, 60, 60].enumerated() {
                try await clock.sleeper(for: TimeInterval(wait))
                XCTAssertEqual(attempts.value, attempt + 1)
                let now = await session.current.durability
                XCTAssertEqual(now.problem, expected)
                XCTAssertEqual(now.durable, opened)
                XCTAssertTrue(now.hasUnsavedEdits)
                XCTAssertEqual(try contents(folder), before)
                // The book can be edited, which does not make it try sooner.
                try await edit(session, ["texts/old.md": "Edit \(attempt)"])
                try await clock.only(TimeInterval(wait))
                clock.advance(TimeInterval(wait))
            }
            try await clock.sleeper(for: 60)
            // On request at once.
            await assertThrows(expected) { try await session.save() }
            XCTAssertEqual(attempts.value, 7)
            await session.setProbe { _ in }
            try await clock.sleeper(for: 60)
            clock.advance(60)
            let end = try await states.first { !$0.hasUnsavedEdits && $0.durable != opened }
            XCTAssertNil(end.problem)
            XCTAssertEqual(text(folder, "texts/old.md"), "Edit 4")
            XCTAssertEqual(text(folder, "texts/intro.md"), "First")
            // After a success the same trouble is news again.
            await session.setProbe { if $0 == .checked { throw BookFiles.failure("Writing", "x", code) } }
            try await edit(session, ["texts/old.md": "Again"])
            try await clock.sleeper(for: 0.3)
            clock.advance(0.3)
            try await clock.sleeper(for: 2)
            await session.setProbe { _ in }
            await session.close()
            let said = await events.rest()
            XCTAssertEqual(said, [.saveFailed(expected), .saveFailed(expected)])
        }
    }

    /// A save that can neither end nor be taken back is not safe, and the next one makes it so.
    func testAnInterruptedSaveIsFinishedByTheNextOfItsOwn() async throws {
        let folder = try makeBook(), clock = ManualClock()
        let session = try await open(folder, saving: clock.saving, outsideChanges: .reportedByHost)
        let states = Listener(session.durability), events = Listener(session.events)
        let opened = await session.current.snapshot.revision
        await session.setProbe { step in
            switch step {
            case .replaced("texts/intro.md"), .returned: throw Injected()
            default: break
            }
        }
        let edited = try await edit(session, ["photos.json": "{}", "texts/intro.md": "Edited"])
        try await clock.sleeper(for: 0.3)
        clock.advance(0.3)
        try await clock.sleeper(for: 2)
        var now = await session.current.durability
        XCTAssertEqual(now.writing, edited.snapshot.revision)
        XCTAssertEqual(now.durable, opened)
        guard case .saveInterrupted? = now.problem else { return XCTFail("\(now)") }
        // Taking the edit back does not make the disk what it was.
        _ = try await session.undo()
        now = await session.current.durability
        XCTAssertTrue(now.hasUnsavedEdits)
        await session.setProbe { _ in }
        clock.advance(2)
        let undone = now.current
        _ = try await states.first { !$0.hasUnsavedEdits && $0.durable == undone }
        XCTAssertEqual(text(folder, "texts/intro.md"), "Hello\n")
        XCTAssertEqual(text(folder, "photos.json"), Self.photos)
        await session.close()
        let said = await events.rest()
        guard said.count == 1, case .saveFailed(.saveInterrupted) = said[0] else { return XCTFail("\(said)") }
    }

    func testADiskThatIsFull() async throws {
        let disk = try TestDisk("HFS+")
        let source = try makeBook(), folder = URL(fileURLWithPath: try BookFiles.realPath(disk.mount) + "/Book.imageflow", isDirectory: true)
        try FileManager.default.copyItem(at: source, to: folder)
        let clock = ManualClock(), before = try contents(folder)
        let session = try await open(folder, saving: clock.saving, outsideChanges: .reportedByHost)
        let states = Listener(session.durability), events = Listener(session.events)
        // Everything but a little.
        let filler = disk.mount + "/filler"
        FileManager.default.createFile(atPath: filler, contents: nil)
        let file = try XCTUnwrap(FileHandle(forWritingAtPath: filler))
        for size in [1 << 20, 1 << 16] { while (try? file.write(contentsOf: Data(count: size))) != nil {} }
        try file.close()
        let large = String(repeating: "x", count: 1 << 20)
        let edited = try await edit(session, ["project.json": Self.project("Full"), "texts/intro.md": large])
        try await clock.sleeper(for: 0.3)
        clock.advance(0.3)
        _ = try await events.first { $0 == .saveFailed(.diskFull) }
        XCTAssertEqual(try contents(folder), before)
        try FileManager.default.removeItem(atPath: filler)
        try await clock.sleeper(for: 2)
        clock.advance(2)
        _ = try await states.first { $0.durable == edited.snapshot.revision }
        XCTAssertEqual(text(folder, "texts/intro.md"), large)
        await session.close()
    }

    /// The disk is pulled out in the middle of a save, and comes back.
    func testADiskThatGoesAwayDuringASave() async throws {
        for step in [SaveStep.staged("photos.json"), .replaced("photos.json")] {
            let disk = try TestDisk("HFS+")
            let source = try makeBook("\(UUID().uuidString).imageflow"), folder = URL(fileURLWithPath: try BookFiles.realPath(disk.mount) + "/Book.imageflow", isDirectory: true)
            try FileManager.default.copyItem(at: source, to: folder)
            let clock = ManualClock()
            let session = try await open(folder, saving: clock.saving, outsideChanges: .reportedByHost)
            let states = Listener(session.durability), events = Listener(session.events), gate = Gate { $0 == step }
            await session.setProbe(gate.probe)
            let edited = try await edit(session, ["project.json": Self.project("Pulled"), "photos.json": "{}"])
            try await clock.sleeper(for: 0.3)
            clock.advance(0.3)
            _ = try await gate.next()
            try disk.disconnect()
            gate.open()
            _ = try await events.first { $0 == .missing }
            let now = try await states.first { $0.problem == .missing }
            XCTAssertTrue(now.hasUnsavedEdits, "\(step)")
            XCTAssertNotEqual(now.durable, edited.snapshot.revision, "\(step)")
            let later = try await edit(session, ["texts/intro.md": "While it was away"])
            try disk.connect()
            try await clock.sleeper(for: 2)
            clock.advance(2)
            _ = try await events.first { if case .found = $0 { return true } else { return false } }
            try await clock.sleeper(for: 0.3)
            clock.advance(0.3)
            _ = try await states.first { $0.durable == later.snapshot.revision }
            XCTAssertEqual(try documents(folder), later.snapshot.documents, "\(step)")
            await session.close()
        }
    }

    // MARK: - Closing

    func testClosingSavesWhatIsPending() async throws {
        let folder = try makeBook()
        let session = try await open(folder, saving: ManualClock().saving, outsideChanges: .reportedByHost)
        let edited = try await edit(session, ["project.json": Self.project("Last"), "texts/intro.md": "Last"])
        let result = await session.close()
        XCTAssertEqual(result, .closed)
        XCTAssertEqual(try documents(folder), edited.snapshot.documents)
        await assertThrows(.closed) { try await session.save() }
        let again = await session.close()
        XCTAssertEqual(again, .closed)
        try await open(folder).close()
    }

    func testABookThatCannotBeSavedStaysOpen() async throws {
        let folder = try makeBook(), clock = ManualClock()
        let session = try await open(folder, saving: clock.saving, outsideChanges: .reportedByHost)
        await session.setProbe { if $0 == .checked { throw noSpace } }
        try await edit(session, ["texts/intro.md": "Last"])
        var result = await session.close()
        XCTAssertEqual(result, .notSaved(.diskFull))
        await assertThrows(.alreadyOpen) { try await self.open(folder) }
        // It takes edits, and goes on trying.
        try await edit(session, ["texts/old.md": "Later"])
        try await clock.sleeper(for: 2)

        // Another program's change is a reason, too, and is decided as ever.
        await session.setProbe { _ in }
        try write("Theirs", folder, "texts/intro.md")
        result = await session.close()
        XCTAssertEqual(result, .notSaved(.unresolvedConflict(["texts/intro.md"])))
        XCTAssertEqual(text(folder, "texts/intro.md"), "Theirs")
        let change = await session.current.outsideChange
        _ = try await session.resolve(try XCTUnwrap(change).id, keeping: .mine)
        result = await session.close()
        XCTAssertEqual(result, .closed)
        XCTAssertEqual(text(folder, "texts/intro.md"), "Last")
        XCTAssertEqual(text(folder, "texts/old.md"), "Later")
    }

    func testClosingDoesNotWaitForeverForTheDisk() async throws {
        let folder = try makeBook(), clock = ManualClock()
        let session = try await open(folder, saving: clock.saving, outsideChanges: .reportedByHost)
        let gate = Gate { $0 == .replaced("photos.json") }, states = Listener(session.durability)
        await session.setProbe(gate.probe)
        let edited = try await edit(session, ["project.json": Self.project("Slow"), "photos.json": "{}"])
        async let closing = session.close(within: 7)
        _ = try await gate.next()
        try await clock.sleeper(for: 7)
        await assertThrows(.closed) { try await self.edit(session, ["texts/intro.md": "Too late"]) }
        clock.advance(7)
        let late = await closing
        XCTAssertEqual(late, .notSaved(.stillSaving))
        let now = await session.current.durability
        XCTAssertNotEqual(now.durable, edited.snapshot.revision, "said to be safe before it is")
        // The same for one that only waits for the save.
        async let saving = Self.error { try await session.save(within: 3) }
        try await clock.sleeper(for: 3)
        clock.advance(3)
        let slow = await saving
        XCTAssertEqual(slow, .stillSaving)
        gate.open()
        _ = try await states.first { $0.durable == edited.snapshot.revision }
        let result = await session.close()
        XCTAssertEqual(result, .closed)
        XCTAssertEqual(try documents(folder), edited.snapshot.documents)
    }

    /// The user says to drop the edits, or the app has to go. A save that has begun still ends as a whole, and until then nobody else gets the book.
    func testAbandoningABookWhoseDiskDoesNotAnswer() async throws {
        let folder = try makeBook(), clock = ManualClock()
        let session = try await open(folder, saving: clock.saving, outsideChanges: .reportedByHost)
        let gate = Gate { $0 == .replaced("photos.json") }, states = Listener(session.durability)
        await session.setProbe(gate.probe)
        let edited = try await edit(session, ["project.json": Self.project("Begun"), "photos.json": "{}"])
        try await clock.sleeper(for: 0.3)
        clock.advance(0.3)
        _ = try await gate.next()
        try await edit(session, ["texts/intro.md": "Dropped"])
        async let abandoned: Void = session.abandon(within: 4)
        try await clock.sleeper(for: 4)
        clock.advance(4)
        await abandoned
        let state = try XCTUnwrap(try StateFolder(existing: try stateFolder()))
        await assertThrows(.alreadyOpen) { try FileLock.writer(state) }
        gate.open()
        await session.abandon()
        XCTAssertEqual(try documents(folder), edited.snapshot.documents)
        let said = await states.rest()
        XCTAssertFalse(said.dropFirst().contains { !$0.hasUnsavedEdits }, "dropped edits were called saved")
        let next = try await open(folder)
        XCTAssertEqual(next.openNotices, [])
        await next.close()
    }
}
