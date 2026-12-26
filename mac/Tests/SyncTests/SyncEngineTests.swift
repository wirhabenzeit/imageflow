import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync

/// What the engine does when nothing goes wrong with the store or the app: `SyncEngineCrashTests` is about the rest.
final class SyncEngineTests: EngineTestCase {
    // MARK: - One after the other

    func testAnEditGoesFromOneMacToTheOther() async throws {
        let one = try await first()
        let off = try await one.engine.sync()
        guard case .off(.neverStarted) = off.result else { return XCTFail("\(off.result)") }
        let started = try await inSync(one.engine.start())
        XCTAssertEqual(started.pushed.count, 1)
        let other = try await second("Laptop", of: one)
        try await assertSame(one, other)
        let (first, untouched) = (try await commits(), try other.text("project.json"))
        XCTAssertEqual(first.count, 1, "the same book on another Mac is no new version")

        clock.wait(60)
        try await one.title("Along the coast, again")
        try await one.write("texts/arrival.md", "One, on the ferry.\n\nTwo.\n\nThree.\n")
        try await one.session.replaceResources { try Data("p { color: blue; }\n".utf8).write(to: $0.appendingPathComponent("template/Style.css")) }
        let sent = try await inSync(one.engine.sync())
        XCTAssertEqual(sent.pushed.count, 1)
        XCTAssertEqual(try other.text("project.json"), untouched)

        let got = try await inSync(other.engine.sync())
        XCTAssertEqual(got.pulled, sent.pushed)
        XCTAssertEqual(got.pushed, [])
        XCTAssertEqual(got.changed, ["project.json", "texts/arrival.md", "template/Style.css"])
        XCTAssertEqual(try other.title(), "Along the coast, again")
        XCTAssertEqual(try other.text("texts/arrival.md"), "One, on the ferry.\n\nTwo.\n\nThree.\n")
        XCTAssertEqual(try other.text("template/Style.css"), "p { color: blue; }\n")
        try await assertSame(one, other)
        let history = await other.session.current.history
        XCTAssertNil(history.undo, "another Mac's edit is not one to undo here")

        // Nothing is left to do, or written.
        for mac in [one, other] {
            _ = mac.store.requests()
            let still = try await inSync(mac.engine.sync())
            XCTAssertEqual(still.pulled + still.pushed, [])
            XCTAssertEqual(mac.store.requests().filter { $0.hasPrefix("put") || $0.hasPrefix("batch") }, [])
        }
        let headers = try await commits()
        XCTAssertEqual(headers.map(\.parents), [[], [first[0].commitID]])
    }

    /// Over a folder, as iCloud Drive or a network share would be.
    func testOverAFolder() async throws {
        store = FolderStore(root: work.appendingPathComponent("Shared", isDirectory: true))
        let (one, other) = try await pair()
        try await one.title("Over a folder")
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        try await assertSame(one, other)
        XCTAssertEqual(try other.title(), "Over a folder")
        let headers = try await commits()
        XCTAssertEqual(headers.map(\.title.text), ["Along the coast", "Over a folder"])
    }

    func testStoppedAndAnotherRemote() async throws {
        let (one, other) = try await pair()
        try await one.engine.stop()
        try await one.title("While it was off")
        let off = try await one.engine.sync()
        guard case .off(.stopped) = off.result else { return XCTFail("\(off.result)") }
        try await other.write("texts/return.md", "Other.\n")
        try await inSync(other.engine.sync())
        // It goes on from where it was.
        let again = try await inSync(one.engine.start())
        XCTAssertEqual([again.pulled.count, again.pushed.count], [1, 1])
        try await inSync(other.engine.sync())
        try await assertSame(one, other)

        // The same book with another remote is another history, and is not mixed with this one.
        let elsewhere = SyncEngine(one.session, SyncRemote(MemoryStore()))
        for outcome in [try await elsewhere.sync(), try await elsewhere.start()] {
            guard case .off(.otherRemote) = outcome.result else { return XCTFail("\(outcome.result)") }
        }
        let record = try await one.record, identity = try await one.remote.identity()
        XCTAssertEqual(record.remoteID, identity)
    }

    /// A snapshot is sorted by its keys. The files of a Mac are not, and "Import Order" is the order of the photos in them (#617).
    func testAVersionLeavesTheOrderOfTheFiles() async throws {
        func order(_ mac: Mac) throws -> [String] { try XCTUnwrap(JSONParser.parse(Data(contentsOf: mac.folder.appendingPathComponent("photos.json"))).object).keys }
        let (one, other) = try await pair(), before = try order(other)
        XCTAssertNotEqual(before, before.sorted(), "or this shows nothing")
        try await one.edit(#"{"photos": {"a-new-one": {"path": "photos/new.jpg"}, "shore.caption": "Theirs"}, "project": {"params.zebra": 1}}"#)
        try await inSync(one.engine.sync())
        // Taken in.
        let lines = Set(try other.text("project.json").components(separatedBy: "\n"))
        try await inSync(other.engine.sync())
        XCTAssertEqual(try order(other), before + ["a-new-one"])
        XCTAssertLessThan(try other.text("project.json").components(separatedBy: "\n").filter { !lines.contains($0) }.count, 4)
        try await assertSame(one, other)
        // Merged.
        clock.wait(60)
        try await one.title("Mine")
        try await inSync(one.engine.sync())
        try await other.caption("segla", "Theirs")
        clock.wait(60)
        try await inSync(other.engine.sync())
        try await inSync(one.engine.sync())
        for mac in [one, other] { XCTAssertEqual(try order(mac), before + ["a-new-one"], mac.name) }
        try await assertSame(one, other)
    }

    // MARK: - Joining

    func testDifferentEditsOfThreeMacsAreJoined() async throws {
        let (one, other) = try await pair()
        let third = try await second("Living room", of: one)
        try await one.title("From the studio")
        try await other.caption("segla", "From the laptop")
        try await other.write("texts/arrival.md", "One.\n\nTwo.\n\nThree, from the laptop.\n")
        try await third.write("texts/arrival.md", "One, from the living room.\n\nTwo.\n\nThree.\n")
        try await third.session.replaceResources { try Data("new\n".utf8).write(to: $0.appendingPathComponent("template/new.txt")) }

        try await inSync(one.engine.sync())
        clock.wait(5)
        let joined = try await inSync(other.engine.sync())
        XCTAssertEqual([joined.pulled.count, joined.pushed.count], [1, 1])
        XCTAssertEqual(joined.conflictCopies, [])
        clock.wait(5)
        try await inSync(third.engine.sync())
        for mac in [one, other] { try await inSync(mac.engine.sync()) }
        try await assertSame(one, other, third)
        XCTAssertEqual(try one.title(), "From the studio")
        XCTAssertEqual(try one.caption("segla"), "From the laptop")
        XCTAssertEqual(try one.text("texts/arrival.md"), "One, from the living room.\n\nTwo.\n\nThree, from the laptop.\n")
        XCTAssertEqual(try one.text("template/new.txt"), "new\n")
        let headers = try await commits()
        XCTAssertEqual(headers.map(\.parents.count), [0, 1, 1, 1], "each was merged into the book that then followed the latest version")
    }

    func testTheSameEditIsReportedAndLeftAlone() async throws {
        let (one, other) = try await pair()
        try await one.title("Mine")
        try await one.write("texts/arrival.md", "Mine.\n")
        try await other.title("Theirs")
        try await other.write("texts/arrival.md", "Theirs.\n")
        try await other.caption("segla", "Only theirs")
        try await inSync(other.engine.sync())
        try await one.session.save()
        let before = (try one.text("project.json"), try one.text("photos.json"), try one.text("texts/arrival.md"), try await commits().count, try await one.record)

        for _ in 0..<2 {
            let divergence = try diverged(await one.engine.sync())
            let conflicts = divergence.conflicts
            XCTAssertEqual(Set(conflicts.map(\.kind)), [.bookField, .textContent])
            let title = try XCTUnwrap(conflicts.first { $0.kind == .bookField })
            XCTAssertTrue(title.localSummary.contains("Mine"), title.localSummary)
            XCTAssertTrue(title.remoteSummary.contains("Theirs"), title.remoteSummary)
            XCTAssertEqual(divergence.versions.map(\.title), ["Theirs"])
            XCTAssertEqual(divergence.versions.first?.savedAt, clock.now)
            XCTAssertEqual(divergence.title, "Mine")
            XCTAssertEqual(divergence.mac, "Studio")
            XCTAssertNotNil(divergence.savedAt)
            XCTAssertEqual(divergence.commonVersionAt, clock.now.addingTimeInterval(-60))
            XCTAssertTrue(divergence.suggestsCopy)
        }
        XCTAssertEqual(try one.text("project.json"), before.0)
        XCTAssertEqual(try one.text("photos.json"), before.1)
        XCTAssertEqual(try one.text("texts/arrival.md"), before.2)
        let count = try await commits().count, record = try await one.record
        XCTAssertEqual(count, before.3)
        XCTAssertEqual(record, before.4)
        XCTAssertEqual(try copies(one), [])
    }

    func testKeepBoth() async throws {
        let (one, other) = try await pair()
        try await one.title("Mine")
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        let divergence = try diverged(await one.engine.sync())
        let outcome = try await inSync(one.engine.keepBoth(divergence.id))
        XCTAssertEqual(try one.title(), "Theirs")
        try await assertSame(one, other)
        let copy = try XCTUnwrap(outcome.conflictCopies.first)
        XCTAssertEqual(try copies(one).map(\.lastPathComponent), [copy.lastPathComponent])
        XCTAssertTrue(copy.lastPathComponent.hasPrefix("Coast (Conflict "), copy.lastPathComponent)
        XCTAssertEqual(try one.title(in: copy), "Mine")
        XCTAssertNotEqual(try one.json("project.json", in: copy)["bookId"] as? String, Self.bookID, "a book of its own")
        XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("texts/arrival.md"), encoding: .utf8), "One.\n\nTwo.\n\nThree.\n")
    }

    func testChoices() async throws {
        let (one, other) = try await pair()
        try await one.title("Mine")
        try await one.caption("segla", "Mine")
        try await other.title("Theirs")
        try await other.caption("segla", "Theirs")
        try await other.caption("shore", "Only theirs")
        try await inSync(other.engine.sync())
        let divergence = try diverged(await one.engine.sync())
        let title = try XCTUnwrap(divergence.conflicts.first { $0.kind == .bookField }), photo = try XCTUnwrap(divergence.conflicts.first { $0.kind == .photo })

        // One is left open: it is asked again, and nothing was done.
        var choices = MergeChoices(byID: [ExactString(title.id): .local])
        let open = try diverged(await one.engine.resolve(divergence.id, choices: choices))
        XCTAssertEqual(open.id, divergence.id)
        XCTAssertEqual(try one.caption("shore"), "The breakwater in a rising wind, Senja")

        choices.byID[ExactString(photo.id)] = .remote
        let outcome = try await inSync(one.engine.resolve(divergence.id, choices: choices, keepingCopy: true))
        XCTAssertEqual([outcome.pulled.count, outcome.pushed.count, outcome.conflictCopies.count], [1, 1, 1])
        XCTAssertEqual(try one.title(in: outcome.conflictCopies[0]), "Mine")
        try await inSync(other.engine.sync())
        try await assertSame(one, other)
        XCTAssertEqual(try other.title(), "Mine")
        XCTAssertEqual(try other.caption("segla"), "Theirs")
        XCTAssertEqual(try other.caption("shore"), "Only theirs")
    }

    /// The user chose between versions that are not the latest any more.
    func testChoicesForWhatChangedSinceAreNotUsed() async throws {
        let (one, other) = try await pair()
        try await one.title("Mine")
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        let divergence = try diverged(await one.engine.sync())
        try await one.title("Mine, later")
        var now = try diverged(await one.engine.resolve(divergence.id, choices: MergeChoices(defaultSide: .remote)))
        XCTAssertNotEqual(now.id, divergence.id)
        XCTAssertEqual(try one.title(), "Mine, later")
        try await other.title("Theirs, later")
        clock.wait(60)
        try await inSync(other.engine.sync())
        now = try diverged(await one.engine.keepBoth(now.id))
        XCTAssertEqual(now.versions.map(\.title), ["Theirs, later"])
        XCTAssertEqual(try one.title(), "Mine, later")
        XCTAssertEqual(try copies(one), [])
        try await inSync(one.engine.resolve(now.id, choices: MergeChoices(defaultSide: .local)))
        try await inSync(other.engine.sync())
        try await assertSame(one, other)
        XCTAssertEqual(try other.title(), "Mine, later")
    }

    // MARK: - Sent at the same time

    func testVersionsSentAtTheSameTimeAreJoined() async throws {
        let (one, other) = try await pair()
        let third = try await second("Living room", of: one)
        try await one.title("From the studio")
        try await other.caption("segla", "From the laptop")
        try await fork(one, other)
        let two = try await tips()
        XCTAssertEqual(two.count, 2)

        let joined = try await inSync(third.engine.sync())
        XCTAssertEqual([joined.pulled.count, joined.pushed.count], [2, 1])
        for mac in [one, other] { try await inSync(mac.engine.sync()) }
        try await assertSame(one, other, third)
        XCTAssertEqual(try third.title(), "From the studio")
        XCTAssertEqual(try third.caption("segla"), "From the laptop")
        let tip = try await tips()
        XCTAssertEqual(Set(tip[0].parents), Set(two.map(\.commitID)))
    }

    func testConflictsOfVersionsSentAtTheSameTime() async throws {
        let (one, other) = try await pair()
        let (third, fourth) = (try await second("Living room", of: one), try await second("Attic", of: one))
        try await one.title("From the studio")
        try await other.title("From the laptop")
        try await fork(one, other)
        clock.wait(60)
        let two = try await tips()

        // A Mac with an edit of its own has both to decide, and is asked per version.
        try await third.title("From the living room")
        let divergence = try diverged(await third.engine.sync())
        XCTAssertEqual(divergence.versions.map(\.id), two.map(\.commitID))
        XCTAssertEqual(divergence.conflicts.count, 2)
        XCTAssertEqual(Set(divergence.conflicts.map(\.id)).count, 2)
        await assertThrows(.versionNeeded) { try await third.engine.keepBoth(divergence.id) }
        XCTAssertEqual(try copies(third), [])
        let studio = try XCTUnwrap(divergence.versions.first { $0.title == "From the studio" })
        let kept = try await third.engine.keepBoth(divergence.id, goingOnWith: studio.id)
        XCTAssertEqual(try third.title(), "From the studio")
        XCTAssertEqual(try third.title(in: XCTUnwrap(kept.conflictCopies.first)), "From the living room")
        // The laptop's is still to be decided, and nobody has said that it is in the book.
        let rest = try diverged(kept)
        XCTAssertEqual(rest.conflicts.count, 1)
        let open = try await tips()
        XCTAssertEqual(open.map(\.commitID), two.map(\.commitID))
        try await inSync(third.engine.resolve(rest.id, choices: MergeChoices(defaultSide: .local)))
        XCTAssertEqual(try third.title(), "From the studio")
        let tip = try await tips()
        XCTAssertEqual(tip.count, 1)
        XCTAssertEqual(Set(tip[0].parents), Set(two.map(\.commitID)))

        for mac in [one, other, fourth] { try await inSync(mac.engine.sync()) }
        try await assertSame(one, other, third, fourth)
    }
    private func assertThrows<Value>(_ expected: SyncEngineError, line: UInt = #line, _ call: () async throws -> Value) async {
        do { _ = try await call(); XCTFail("no error", line: line) } catch { XCTAssertEqual(error as? SyncEngineError, expected, line: line) }
    }

    // MARK: - Edits meanwhile

    func testAnEditWhileAVersionIsStaged() async throws {
        let (one, other) = try await pair()
        try await other.title("Theirs")
        try await other.write("texts/return.md", "Theirs.\n")
        try await inSync(other.engine.sync())
        let isDone = Locked(false)
        one.store.step = { moment, request in
            guard moment == .before, request.hasPrefix("download"), !isDone.value else { return }
            isDone.change { $0 = true }
            try await one.caption("segla", "Mine, just now")
        }
        let outcome = try await inSync(one.engine.sync())
        XCTAssertTrue(isDone.value)
        XCTAssertEqual([outcome.pulled.count, outcome.pushed.count], [1, 1])
        try await inSync(other.engine.sync())
        try await assertSame(one, other)
        XCTAssertEqual(try other.title(), "Theirs")
        XCTAssertEqual(try other.caption("segla"), "Mine, just now")
    }

    /// The sync ends, and neither side has lost anything.
    func testEditsWithoutEnd() async throws {
        let (one, other) = try await pair()
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        let count = Locked(0)
        one.store.step = { moment, request in
            // Each time the engine looks which versions there are.
            guard moment == .after, request.contains("/snapshots/") || request == "changes" || request == "all" || request.hasPrefix("list") else { return }
            try await one.caption("segla", "Edit \(count.change { $0 += 1; return $0 })")
        }
        await assertFails(one) { $0 as? SyncEngineError == .neverAtRest }
        XCTAssertNotEqual(try one.title(), "Theirs")
        one.store.step = { _, _ in }
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        try await assertSame(one, other)
        XCTAssertEqual(try other.title(), "Theirs")
        XCTAssertEqual(try other.caption("segla"), "Edit \(count.value)")
    }

    // MARK: - Files that cannot be read

    func testAFileThatCannotBeReadIsNoDeletion() async throws {
        let (one, other) = try await pair()
        let text = one.folder.appendingPathComponent("texts/arrival.md").path
        try await one.title("Mine")
        try await one.session.save()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: text)
        _ = one.store.requests()
        await assertFails(one)
        XCTAssertEqual(one.store.requests().filter { $0.hasPrefix("put") || $0.hasPrefix("batch") }, [])
        let count = try await commits().count
        XCTAssertEqual(count, 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: text)
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        try await assertSame(one, other)
        XCTAssertEqual(try other.text("texts/arrival.md"), "One.\n\nTwo.\n\nThree.\n")
    }

    /// The book still refers to it, so nobody has removed it. The remote has it.
    func testAFileThatIsGoneComesBack() async throws {
        for theirsToo in [false, true] {
            store = MemoryStore()
            let (one, other) = try await pair(named: theirsToo ? "both" : "one")
            try await one.title("Mine")
            try await one.session.save()
            try FileManager.default.removeItem(at: one.folder.appendingPathComponent("files/table.csv"))
            if theirsToo {
                try await other.caption("segla", "Theirs")
                try await inSync(other.engine.sync())
            }
            try await inSync(one.engine.sync())
            XCTAssertEqual(try one.text("files/table.csv"), "One.\n\nTwo.\n\nThree.\n")
            try await inSync(other.engine.sync())
            try await assertSame(one, other)
            XCTAssertEqual(try other.title(), "Mine")
        }
    }
    private func pair(named name: String) async throws -> (Mac, Mac) {
        let one = try await first("Studio " + name)
        try await inSync(one.engine.start())
        let other = try await second("Laptop " + name, of: one)
        clock.wait(60)
        return (one, other)
    }

    /// A folder that is gone is no edit of the template; a file of it that is gone is one.
    func testTheTemplateIsGone() async throws {
        for theirsToo in [false, true] {
            store = MemoryStore()
            let (one, other) = try await pair(named: theirsToo ? "both" : "one"), place = one.folder.appendingPathComponent("template"), aside = work.appendingPathComponent(UUID().uuidString)
            if theirsToo {
                try await other.caption("segla", "Theirs")
                try await inSync(other.engine.sync())
            }
            let count = try await commits().count
            try FileManager.default.moveItem(at: place, to: aside)
            for isEmpty in [false, true] {
                if isEmpty { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
                _ = one.store.requests()
                await assertFails(one) { $0 as? SyncEngineError == .templateMissing }
                XCTAssertEqual(one.store.requests().filter { $0.hasPrefix("put") || $0.hasPrefix("batch") }, [])
                let status = await one.engine.status, now = try await commits().count
                XCTAssertEqual(status.error as? SyncEngineError, .templateMissing)
                XCTAssertEqual(now, count)
            }
            try FileManager.default.removeItem(at: place)
            try FileManager.default.moveItem(at: aside, to: place)
            try FileManager.default.removeItem(at: place.appendingPathComponent("Style.css"))
            try await inSync(one.engine.sync())
            try await inSync(other.engine.sync())
            try await assertSame(one, other)
            XCTAssertEqual(try files(in: other.folder.appendingPathComponent("template")), ["index.tsx"])
        }
    }

    /// A book of before books had ids. The file has the id before anything is sent, as the snapshot says what it says.
    func testABookWithoutAnID() async throws {
        let one = try await first()
        let folder = work.appendingPathComponent("Old/Coast.imageflow", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: one.folder, to: folder)
        let project = NSMutableDictionary(dictionary: try one.json("project.json"))
        project["bookId"] = nil
        try JSONSerialization.data(withJSONObject: project).write(to: folder.appendingPathComponent("project.json"))
        let old = try await mac("Old", folder)
        let id = try await XCTUnwrapped(old.session.bookID)
        XCTAssertNil(try old.json("project.json")["bookId"], "opening writes nothing")
        try await old.session.save()
        XCTAssertNil(try old.json("project.json")["bookId"], "nor does a save of nothing")
        try await inSync(old.engine.start())
        XCTAssertEqual(try old.json("project.json")["bookId"] as? String, id)
        let tip = try await XCTUnwrapped(tips(id).first), bytes = try await XCTUnwrapped(store.get("books/\(id)/content/" + tip.stateDigest))
        XCTAssertEqual(try StateBlob.read(Array(bytes), digest: tip.stateDigest).project.string("bookId"), id)

        let other = try await second("Laptop", of: old)
        try await old.title("Edited")
        try await inSync(old.engine.sync())
        try await inSync(other.engine.sync())
        XCTAssertEqual(try other.title(), "Edited")
    }

    // MARK: - What the remote says

    func testABookOfANewerVersion() async throws {
        let (one, other) = try await pair()
        try await one.title("Mine")
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        let tip = try await tips()[0]
        var header = try object(tip.stored()) as? [String: Any] ?? [:]
        (header["version"], header["commitId"], header["parents"]) = (3, UUID().uuidString.lowercased(), [tip.commitID])
        let id = try XCTUnwrap(header["commitId"] as? String)
        _ = try await store.putIfAbsent("books/\(Self.bookID)/snapshots/\(id).json", .bytes(JSONSerialization.data(withJSONObject: header)), sha256: nil, progress: nil)
        for mac in [one, other] {
            _ = mac.store.requests()
            await assertFails(mac) { $0 as? SyncRemoteError == .newerFormat }
            let status = await mac.engine.status
            XCTAssertTrue(status.needsUpdate)
            XCTAssertEqual(mac.store.requests().filter { $0.hasPrefix("put") || $0.hasPrefix("batch") }, [])
        }
        XCTAssertEqual(try one.title(), "Mine")
    }

    func testASnapshotOfANewerVersion() async throws {
        let (one, _) = try await pair()
        let tip = try await tips()[0], state = Data(#"{"version":2}"#.utf8)
        let header = try CommitHeader(commitID: UUID().uuidString.lowercased(), bookID: Self.bookID, parents: [tip.commitID], bookStateRevision: tip.bookStateRevision, createdAt: SyncTime.text(clock.now), title: "Newer", stateDigest: SyncDigest.of(state))
        try await SyncRemote(store).put(header, state: state)
        try await one.title("Mine")
        await assertFails(one) { $0 as? SyncFormatError == .newer }
        let status = await one.engine.status, count = try await commits().count
        XCTAssertTrue(status.needsUpdate)
        XCTAssertEqual(count, 2)
    }

    func testABookDeletedOnAnotherMac() async throws {
        let (one, _) = try await pair()
        try await one.title("Mine")
        try await SyncRemote(store).deleteBook(Self.bookID)
        for _ in 0..<2 {
            let outcome = try await one.engine.sync()
            guard case .deleted = outcome.result else { return XCTFail("\(outcome.result)") }
        }
        XCTAssertEqual(try one.title(), "Mine")
        let left = try await store.list("books/\(Self.bookID)/").map(\.key)
        XCTAssertEqual(left.filter { !$0.hasSuffix("deleted.json") }, [])
    }

    /// The remote lost versions, or they are still arriving. What this Mac has is not sent as the beginning of a new history.
    func testARemoteThatIsBehind() async throws {
        let (one, _) = try await pair()
        try await one.title("Mine")
        try await inSync(one.engine.sync())
        let tip = try await tips()[0]
        try await store.delete(["books/\(Self.bookID)/snapshots/\(tip.commitID).json"])
        try await one.open()
        try await one.title("Mine, later")
        let outcome = try await one.engine.sync()
        guard case .remoteBehind = outcome.result else { return XCTFail("\(outcome.result)") }
        let count = try await commits().count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(try one.title(), "Mine, later")
    }

    /// A commit came before a file of it.
    func testAVersionThatIsStillArriving() async throws {
        let (one, other) = try await pair()
        try await other.write("texts/return.md", "Theirs.\n")
        try await inSync(other.engine.sync())
        let key = "books/\(Self.bookID)/content/" + SyncDigest.of(Data("Theirs.\n".utf8))
        try await store.delete([key])
        await assertFails(one) { $0 as? SyncFormatError == .incomplete }
        XCTAssertEqual(try one.text("texts/return.md"), "One.\n\nTwo.\n\nThree.\n")
        _ = try await store.putIfAbsent(key, .bytes(Data("Theirs.\n".utf8)), sha256: nil, progress: nil)
        try await inSync(one.engine.sync())
        try await assertSame(one, other)
    }

    // MARK: - A pull that was given up

    private func giveUp(_ mac: Mac, on tip: CommitHeader, revision: String?) async throws {
        try await mac.session.save()
        var abandoned: [String: Any] = ["targetCommit": tip.commitID, "error": "A staged file is gone.", "at": "2026-12-01T10:00:00.000Z", "atOpen": true]
        abandoned["bookStateRevision"] = revision
        try await mac.set(record: ["version": 1, "remoteId": mac.remote.identity(), "enabled": true, "abandoned": abandoned])
    }

    /// The book is partly one version and partly another. Its author may have written on, so it is this Mac's own version.
    func testAPullThatWasGivenUp() async throws {
        let (one, other) = try await pair()
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        try await one.title("Half theirs, and mine")
        try await giveUp(one, on: tips()[0], revision: String(repeating: "0", count: 64))

        let notice = try await one.engine.openNotice()
        XCTAssertEqual(notice?.error, "A staged file is gone.")
        try await one.engine.openNoticeWasShown()
        let shown = try await one.engine.openNotice(), record = try await one.record
        XCTAssertNil(shown)
        XCTAssertNotNil(record.abandoned)

        let divergence = try diverged(await one.engine.sync())
        guard case .noCommonVersion = divergence.reason else { return XCTFail("\(divergence.reason)") }
        XCTAssertEqual(try one.title(), "Half theirs, and mine")
        // Choices decide nothing where nothing is compared.
        _ = try diverged(await one.engine.resolve(divergence.id, choices: MergeChoices(defaultSide: .remote)))
        let outcome = try await inSync(one.engine.keepBoth(divergence.id))
        XCTAssertEqual(try one.title(in: XCTUnwrap(outcome.conflictCopies.first)), "Half theirs, and mine")
        try await assertSame(one, other)
        let after = try await one.record
        XCTAssertNil(after.abandoned)
        XCTAssertEqual(after.isEnabled, true)
    }

    /// Nothing was written since: whatever the book had was on the remote or is in the first copy.
    func testAPullThatWasGivenUpAndNotTouchedSince() async throws {
        let (one, other) = try await pair()
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        try await one.title("Half theirs")
        try await one.session.save()
        let half = try await LocalBook(one.session.savedBook(ownedFiles: LocalBook.ownedFiles), id: Self.bookID, pictures: SyncPicturesHere()).revision
        try await giveUp(one, on: tips()[0], revision: half)
        let outcome = try await inSync(one.engine.sync())
        XCTAssertEqual(outcome.conflictCopies, [])
        XCTAssertEqual(try copies(one), [])
        try await assertSame(one, other)
    }

    /// It is never the first version of a book on the remote.
    func testAPullThatWasGivenUpWithNothingOnTheRemote() async throws {
        let (one, _) = try await pair()
        try await giveUp(one, on: tips()[0], revision: nil)
        try await store.delete(store.list("books/").map(\.key))
        try await one.open()
        let outcome = try await one.engine.sync()
        guard case .remoteBehind = outcome.result else { return XCTFail("\(outcome.result)") }
        let headers = try await commits()
        XCTAssertEqual(headers.count, 0)
    }

    // MARK: - Pictures

    func testPicturesGoWithTheBook() async throws {
        let (one, other) = try await pair()
        let digest = try await add("segla", "an original", to: one)
        // Only a fact changed, which no revision counts.
        let sent = try await inSync(one.engine.sync())
        XCTAssertEqual(sent.pushed.count, 1)
        let originals = try await SyncRemote(store).objects(Self.bookID, in: .originals)
        XCTAssertEqual(originals.map { URL(fileURLWithPath: $0.key).lastPathComponent }, [digest + ".jpg"])

        try await inSync(other.engine.sync())
        let preview = await other.pictures.preview(of: digest)
        XCTAssertEqual(preview?.bytes, Data("preview of an original".utf8))
        let facts = try other.json("assets-meta.json")["assets"] as? [String: [String: Any]]
        XCTAssertEqual(facts?["segla"]?["digest"] as? String, digest)
        try await assertSame(one, other)
        for mac in [one, other] {
            let still = try await inSync(mac.engine.sync())
            XCTAssertEqual(still.pulled + still.pushed, [])
        }

        // Another version of the same photo on the other Mac, while this one changed the book.
        let later = try await add("segla", "a better original", to: other)
        try await inSync(other.engine.sync())
        try await one.title("Mine")
        try await inSync(one.engine.sync())
        let now = try one.json("assets-meta.json")["assets"] as? [String: [String: Any]]
        XCTAssertEqual(now?["segla"]?["digest"] as? String, later)
        let tip = try await tips()[0], bytes = try await XCTUnwrapped(store.get("books/\(Self.bookID)/content/" + tip.stateDigest))
        let blob = try StateBlob.read(Array(bytes), digest: tip.stateDigest)
        XCTAssertEqual(blob.originals["segla"]?.digest, later)
        XCTAssertEqual(blob.named?["segla"]?.by?.text, "Laptop")

        // The Mac that sent it can be told by it.
        try await inSync(other.engine.sync())
        _ = try await add("shore", "a new one", to: other)
        try await other.title("Theirs")
        try await one.title("Mine again")
        try await inSync(other.engine.sync())
        let divergence = try diverged(await one.engine.sync())
        XCTAssertEqual(divergence.versions.first?.mac, "Laptop")
        XCTAssertEqual(divergence.mac, "Studio")
    }

    /// The book is in sync all the same, and the next sync sends the rest.
    func testOriginalsThatDoNotFit() async throws {
        let (one, _) = try await pair()
        _ = try await add("segla", "an original", to: one)
        one.store.step = { moment, request in if moment == .before, request.hasPrefix("put"), request.contains("/originals/") { throw SyncStoreError(.full) } }
        let outcome = try await inSync(one.engine.sync())
        XCTAssertEqual([outcome.pushed.count, outcome.originalsLeft], [1, 1])
        XCTAssertNotNil(outcome.leftBecause)
        one.store.step = { _, _ in }
        let next = try await inSync(one.engine.sync())
        XCTAssertEqual([next.pushed.count, next.originalsLeft], [0, 0])
        let originals = try await SyncRemote(store).objects(Self.bookID, in: .originals)
        XCTAssertEqual(originals.count, 1)
    }

    func testTheStatusIsTold() async throws {
        let one = try await first()
        try await inSync(one.engine.start())
        var statuses = await one.engine.statuses().makeAsyncIterator()
        let now = await statuses.next()
        XCTAssertEqual(now?.isRunning, false)
        guard case .inSync = now?.outcome?.result else { return XCTFail("\(String(describing: now))") }
        one.store.step = { _, _ in throw SyncStoreError(.offline) }
        await assertFails(one)
        let failed = await statuses.next()
        XCTAssertEqual((failed?.error as? SyncStoreError)?.kind, .offline)
        XCTAssertNotNil(failed?.outcome)
    }
}
