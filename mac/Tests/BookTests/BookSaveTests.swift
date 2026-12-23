import XCTest
@testable import ImageFlowBook

/// Saves that are stopped, met by another program, or were left unfinished by Electron.
final class BookSaveTests: BookTestCase {
    /// One file; the two manifests; every kind of change at once; and the same name in another case. Of the book made last.
    static var edits: [(name: String, files: [String: String?])] { [
        ("project", ["project.json": project("After")]),
        ("manifests", ["project.json": project("After"), "photos.json": "{ \"two\": {} }\n"]),
        ("everything", ["project.json": project("After"), "photos.json": "{ \"two\": {} }\n", "texts/intro.md": "Changed\n",
                        "texts/new.md": "New\n", "texts/old.md": nil]),
        ("texts", ["texts/intro.md": "Changed\n", "texts/old.md": nil]),
        ("case", ["texts/Old.md": "Changed\n", "texts/old.md": nil]),
    ] }

    private func expected(_ files: [String: String?], from documents: [String: Data]) -> [String: Data] {
        var result = documents
        for (path, text) in files { result[path] = text.map { Data($0.utf8) } }
        return result
    }

    /// What a crash leaves is what is on disk at that instant. The probe copies it at every step, and the copy is opened
    /// as the next launch would. Without the full run, the ways of other volumes are tried with every kind of change at once only.
    func testACrashAtAnyStepLeavesTheOldBookOrTheNewOne() async throws {
        var number = 0
        for (index, way) in Self.edits.indices.flatMap({ index in BookSaver.Way.allCases.map { (index, $0) } }) where try way != .exchange || exchanges(work) {
            guard isFullRun || way == .exchange || index == 2 else { continue }
            let name = Self.edits[index].name
            let folder = try makeBook("\(name) \(way).imageflow")
            let (files, id) = (Self.edits[index].files, Self.id)
            let session = try await open(folder)
            await session.setWay(way)
            let old = await session.current.snapshot.documents
            let new = expected(files, from: old)
            let crashes = Box<[(SaveStep, URL, BookLocations)]>([])
            let first = number
            await session.setProbe { [self] step in
                let (copy, places) = try afterACrash(of: folder, id: id, number: first + crashes.value.count)
                crashes.value.append((step, copy, places))
            }
            try await edit(session, files)
            try await session.save()
            await session.close()
            XCTAssertGreaterThanOrEqual(crashes.value.count, 8)
            number += crashes.value.count

            var sawMixture = false
            for (step, copy, places) in crashes.value {
                let there = "\(name), \(way), \(step)"
                // Also a program that knows nothing of the record finds whole files of a readable book.
                let raw = try BookDisk.read(copy).documents
                var isGap = false
                if way == .aside, case .looked(let path) = step { isGap = raw[path] == nil && new[path] != nil }
                if !isGap { XCTAssertNoThrow(try BookFormat.check(raw), there) }
                for (path, bytes) in raw { XCTAssertTrue(bytes == old[path] || bytes == new[path], "\(there): \(path)") }
                sawMixture = sawMixture || (!isGap && raw != old && raw != new)

                let reopened = try await BookSession.open(copy, locations: places, rules: TestRules())
                let documents = await reopened.current.snapshot.documents
                XCTAssertEqual(reopened.openNotices, [], there)
                await reopened.close()
                switch step {
                case .checked, .staged, .recording: XCTAssertEqual(documents, old, there)
                // One file has no record, and is not replaced yet.
                case .looked where files.count == 1 && way != .aside: XCTAssertEqual(documents, old, there)
                default: XCTAssertEqual(documents, new, there)
                }
                XCTAssertEqual(try contents(copy).keys.filter { $0.contains(".tmp") }, [], there)
                XCTAssertNil(try PendingSave.find(state: XCTUnwrap(try StateFolder(existing: BookClaim.url(id, places)))), there)
            }
            XCTAssertEqual(sawMixture, files.count > 1, "the crash between two files was not met")
        }
    }

    func testAnErrorAtAnyStepTakesTheSaveBack() async throws {
        for index in Self.edits.indices {
            let name = Self.edits[index].name
            let folder = try makeBook(name + ".imageflow")
            let files = Self.edits[index].files
            let before = try contents(folder)
            let session = try await open(folder)
            let old = await session.current.snapshot.documents
            try await edit(session, files)
            let steps = Box<[SaveStep]>([])
            for stop in 0... {
                let count = Box(0)
                await session.setProbe { step in
                    defer { count.value += 1 }
                    if count.value == stop && step != .forgotten { steps.value.append(step); throw Injected() }
                }
                do { try await session.save(); break } catch { XCTAssertEqual(error as? BookError, .saveFailed("Injected.")) }
                XCTAssertEqual(try contents(folder), before, "\(name), \(steps.value.last!)")
                XCTAssertNil(try pending())
                let unsaved = await session.current.hasUnsavedEdits
                XCTAssertTrue(unsaved)
            }
            XCTAssertGreaterThanOrEqual(steps.value.count, 5)
            XCTAssertEqual(try BookDisk.read(folder).documents, expected(files, from: old))
            await session.close()
        }
    }

    /// The disk stops answering at a step and stays that way until the save has given up; then all is well again. No
    /// version of a file is lost, and the next save tells the truth, also when another program wrote meanwhile.
    /// Without the full run, the ways of other volumes are tried with every kind of change at once only.
    func testASaveThatCannotTellWhatIsOnDiskSaysSo() async throws {
        let theirs = Box("")
        for way in BookSaver.Way.allCases where try way != .exchange || exchanges(work) {
            let swaps = way == .exchange
            for writes in [nil, "project.json", "texts/intro.md"] as [String?] {
                for (index, stop) in [(0, SaveStep.exchanged("project.json")), (1, .exchanged("photos.json")), (1, .exchanged("project.json")),
                                      (2, .exchanged("texts/new.md")), (2, .exchanged("texts/old.md"))] where isFullRun || swaps || index == 2 {
                    let there = "\(index), \(stop), \(writes ?? "nobody") writes, \(way)"
                    let folder = try makeBook("\(UUID().uuidString).imageflow")
                    let (files, state) = (Self.edits[index].files, Self.id)
                    theirs.value = writes == "project.json" ? Self.project("Theirs") : "Theirs"
                    let session = try await open(folder)
                    await session.setWay(way)
                    try await edit(session, files)
                    let broken = Box(false)
                    await session.setProbe { step in
                        // In the last instant before the exchange, or when there is none, before the look at the file.
                        if let writes, swaps ? step == stop : step == .checked, !broken.value {
                            let file = folder.appendingPathComponent(writes)
                            if swaps && stop == .exchanged(writes) { try self.displacedBecomes(theirs.value, in: folder, writes) } else {
                                try Data(theirs.value.utf8).write(to: file, options: .atomic)
                            }
                        }
                        if step == stop { broken.value = true }
                        if broken.value { throw Injected() }
                    }
                    let failed = await error { try await session.save() }
                    let everything = try FileManager.default.contentsOfDirectory(atPath: folder.path).compactMap { self.text(folder, $0) }
                        + ["texts/intro.md", "texts/old.md", "texts/new.md"].compactMap { self.text(folder, $0) }
                    if writes != nil { XCTAssertTrue(everything.contains(theirs.value), "\(there): their version is lost") }
                    let unsaved = await session.current.hasUnsavedEdits
                    XCTAssertTrue(unsaved, there)

                    await session.setProbe { _ in }
                    do { try await session.save() } catch let error as BookError {
                        guard case .unresolvedConflict = error else { XCTFail("\(there): \(error), after \(String(describing: failed))"); continue }
                        XCTAssertNotNil(writes, there)
                        let change = await session.current.outsideChange
                        _ = try await session.resolve(try XCTUnwrap(change).id, keeping: .mine)
                        try await session.save()
                    }
                    let held = await session.current
                    XCTAssertFalse(held.hasUnsavedEdits, there)
                    XCTAssertEqual(try BookDisk.read(folder).documents, held.snapshot.documents, there)
                    for (path, text) in files where path != writes { XCTAssertEqual(self.text(folder, path), text, "\(there): \(path)") }
                    XCTAssertNil(try pending(state), there)
                    await session.close()
                }
            }
        }
    }

    /// As if another program had written the file just before it was exchanged: its version is in the staging file.
    private func displacedBecomes(_ text: String, in folder: URL, _ path: String) throws {
        let old = path == "project.json" ? Self.project("Before") : "Hello\n"
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where BookPath.isStaging(name) {
            if self.text(folder, name) == old { return try write(text, folder, name) }
        }
        XCTFail("nothing was displaced")
    }

    /// A program writes the file between the exchange and its return: that newest version stays.
    func testAVersionWrittenWhileASaveIsTakenBackStays() async throws {
        for index in [0, 2] {
            let folder = try makeBook("\(index).imageflow")
            let newest = Self.project("Newest")
            let session = try await open(folder)
            try await edit(session, Self.edits[index].files)
            await session.setProbe { step in
                guard step == .replaced("project.json") else { return }
                try Data(newest.utf8).write(to: folder.appendingPathComponent("project.json"), options: .atomic)
                throw Injected()
            }
            do { try await session.save(); XCTFail("saved") } catch { XCTAssertEqual(error as? BookError, .saveFailed("Injected.")) }
            XCTAssertEqual(text(folder, "project.json"), newest)
            XCTAssertEqual(text(folder, "photos.json"), Self.photos)
            await session.setProbe { _ in }
            await assertThrows(.unresolvedConflict(["photos.json", "project.json"])) { try await session.save() }
            await session.close()
        }
    }

    /// What another program displaced by a crash wrote is in the staging file only. It is kept, and reported.
    func testACrashBeforeTheLookKeepsWhatWasDisplaced() async throws {
        try XCTSkipUnless(exchanges(work), "without an exchange nothing unknown is displaced")
        let folder = try makeBook()
        let (id, files) = (Self.id, Self.edits[1].files)
        let session = try await open(folder)
        try await edit(session, files)
        let crash = Box<(URL, BookLocations)?>(nil)
        await session.setProbe { [self] step in
            guard step == .exchanged("project.json") else { return }
            crash.value = try afterACrash(of: folder, id: id, number: 0)
            try displacedBecomes("Theirs", in: crash.value!.0, "project.json")
        }
        try await session.save()
        await session.close()
        let (copy, places) = crash.value!
        let reopened = try await BookSession.open(copy, locations: places, rules: TestRules())
        XCTAssertEqual(text(copy, "project.json"), files["project.json"]!)
        guard case .kept("project.json", let url)? = reopened.openNotices.first else { return XCTFail("\(reopened.openNotices)") }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "Theirs")
        await reopened.close()
        try await BookSession.open(copy, locations: places, rules: TestRules()).close()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "swept")
    }

    /// The first save leaves some of each, then another program writes: nothing is reported as saved that is not.
    func testASaveAfterAnInterruptedOneLooksAtTheDisk() async throws {
        try XCTSkipUnless(keepsPermissions(), "the disk cannot be made to refuse")
        for theirs in [nil, "Theirs"] as [String?] {
            let folder = try makeBook("\(theirs ?? "nobody").imageflow")
            let session = try await open(folder)
            let files = ["project.json": Self.project("After"), "photos.json": "{ \"two\": {} }\n", "texts/intro.md": "Changed\n"]
            try await edit(session, files)
            await session.setProbe { step in
                guard step == .replaced("photos.json") else { return }
                chmod(folder.path, 0o555)
                throw Injected()
            }
            guard case .saveInterrupted = await error({ try await session.save() }) else { return XCTFail("not interrupted") }
            chmod(folder.path, 0o755)
            await session.setProbe { _ in }
            if let theirs { try write(theirs, folder, "texts/intro.md") }

            if theirs != nil {
                await assertThrows(.unresolvedConflict(["texts/intro.md"])) { try await session.save() }
                let state = await session.current
                XCTAssertTrue(state.hasUnsavedEdits)
                XCTAssertEqual(state.history.undo, "Edit")
                guard case .saveSetAside(["texts/intro.md"], let record) = try await event(session, { if case .notice(let notice) = $0 { return notice } else { return nil } }) else {
                    return XCTFail("not reported")
                }
                XCTAssertTrue(FileManager.default.fileExists(atPath: record.path))
                _ = try await session.resolve(try XCTUnwrap(state.outsideChange).id, keeping: .mine)
            }
            try await session.save()
            for (path, text) in files { XCTAssertEqual(self.text(folder, path), text) }
            await session.close()
        }
    }

    /// The files are back, but the record's removal is not known to have reached the disk.
    func testAnInterruptedSaveWithoutARecordIsSavedAgain() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        try await edit(session, Self.edits[1].files)
        let state = try stateFolder()
        await session.setProbe { step in
            guard step == .replaced("project.json") else { return }
            // Can be written to, not opened: `unlink` succeeds, and the flush after it does not.
            chmod(state.path, 0o300)
            throw Injected()
        }
        guard case .saveInterrupted = await error({ try await session.save() }) else { return XCTFail("not interrupted") }
        chmod(state.path, 0o700)
        XCTAssertNil(try pending())
        XCTAssertEqual(text(folder, "project.json"), Self.project("Before"))
        await session.setProbe { _ in }
        try await session.save()
        XCTAssertEqual(text(folder, "project.json"), Self.project("After"))
        XCTAssertEqual(text(folder, "photos.json"), "{ \"two\": {} }\n")
        await session.close()
    }

    /// The record does not depend on what was in the file: the last good version replaces a damaged one, crash or not.
    func testSavingOverADamagedManifestSurvivesACrash() async throws {
        let folder = try makeBook()
        let id = Self.id
        let session = try await open(folder)
        try await edit(session, Self.edits[1].files)
        try write("{ \"schemaVersion\": 1, \"ti", folder, "project.json")
        await session.checkOutside()
        let change = await session.current.outsideChange
        _ = try await session.resolve(try XCTUnwrap(change).id, keeping: .mine)
        let crashes = Box<[(URL, BookLocations)]>([])
        await session.setProbe { [self] step in
            switch step {
            case .recorded, .replaced, .synced: crashes.value.append(try afterACrash(of: folder, id: id, number: crashes.value.count))
            default: break
            }
        }
        try await session.save()
        await session.close()
        XCTAssertEqual(crashes.value.count, 4)
        for (copy, places) in crashes.value {
            let reopened = try await BookSession.open(copy, locations: places, rules: TestRules())
            XCTAssertEqual(text(copy, "project.json"), Self.project("After"))
            XCTAssertEqual(text(copy, "photos.json"), "{ \"two\": {} }\n")
            await reopened.close()
        }
    }

    func testASaveThatCannotBeTakenBackIsFinishedByTheNext() async throws {
        try XCTSkipUnless(keepsPermissions(), "the disk cannot be made to refuse")
        let folder = try makeBook()
        let session = try await open(folder)
        try await edit(session, Self.edits[1].files)
        await session.setProbe { step in
            guard step == .replaced("photos.json") else { return }
            chmod(folder.path, 0o555)
            throw Injected()
        }
        guard case .saveInterrupted = await error({ try await session.save() }) else { return XCTFail("not interrupted") }
        chmod(folder.path, 0o755)
        XCTAssertEqual(text(folder, "project.json"), Self.project("Before"))
        XCTAssertEqual(text(folder, "photos.json"), "{ \"two\": {} }\n")
        await session.setProbe { _ in }
        await session.checkOutside()
        try await edit(session, ["project.json": Self.project("Later")])
        try await session.save()
        XCTAssertEqual(text(folder, "project.json"), Self.project("Later"))
        let state = await session.current
        XCTAssertNil(state.outsideChange)
        XCTAssertFalse(state.hasUnsavedEdits)
        await session.close()
    }

    /// Another program replaces a file at each step before the session does.
    func testAFileReplacedDuringASaveIsKept() async throws {
        let theirs = Self.project("Theirs")
        for step in [SaveStep.checked, .staged("project.json"), .recorded, .replaced("photos.json")] {
            let folder = try makeBook("\(UUID().uuidString).imageflow")
            let session = try await open(folder)
            try await edit(session, Self.edits[1].files)
            await session.setProbe { if $0 == step { try Data(theirs.utf8).write(to: folder.appendingPathComponent("project.json"), options: .atomic) } }
            await assertThrows(.unresolvedConflict(["photos.json", "project.json"])) { try await session.save() }
            XCTAssertEqual(text(folder, "project.json"), theirs, "\(step)")
            XCTAssertEqual(text(folder, "photos.json"), Self.photos, "\(step)")
            XCTAssertEqual(try contents(folder).keys.filter { $0.contains(".tmp") }, [])

            await session.setProbe { _ in }
            let current = await session.current
            XCTAssertEqual(current.snapshot.project, Data(Self.project("After").utf8))
            _ = try await session.resolve(try XCTUnwrap(current.outsideChange).id, keeping: .mine)
            try await session.save()
            XCTAssertEqual(text(folder, "project.json"), Self.project("After"))
            await session.close()
        }
    }

    /// The way of volumes that cannot exchange two files.
    func testSavingWithoutExchange() throws {
        for way in [BookSaver.Way.aside, .replace] {
            let folder = try makeBook("\(way).imageflow")
            let state = try XCTUnwrap(try StateFolder(existing: try stateFolder()))
            let old = try BookDisk.read(folder).documents
            let new = expected(Self.edits[2].files, from: old)
            let changes = Self.edits[2].files.keys.map { FileChange(path: $0, before: old[$0], after: new[$0]) }
            let before = try contents(folder)
            for step in [SaveStep.recorded, .replaced("texts/new.md"), .replaced("photos.json"), .replaced("texts/old.md"), .synced] {
                XCTAssertThrowsError(try BookSaver(folder: folder.path, state: state, way: way, probe: { if $0 == step { throw Injected() } }).save(changes))
                XCTAssertEqual(try contents(folder), before, "\(step)")
            }
            try write("Theirs", folder, "texts/new.md")
            XCTAssertThrowsError(try BookSaver(folder: folder.path, state: state, way: way).save(changes)) {
                XCTAssertEqual($0 as? BookError, .changedOutside(["texts/new.md"]))
            }
            try FileManager.default.removeItem(at: folder.appendingPathComponent("texts/new.md"))
            try BookSaver(folder: folder.path, state: state, way: way).save(changes)
            XCTAssertEqual(try BookDisk.read(folder).documents, new)
            XCTAssertEqual(try contents(folder).keys.filter { $0.contains(".tmp") }, [])
        }
    }

    /// A record whose files were changed since never overwrites them. The user is told, and nothing of it is thrown away.
    func testARecordThatNoLongerAppliesIsSetAside() async throws {
        let folder = try makeBook()
        try await open(folder).close()
        let state = try XCTUnwrap(try StateFolder(existing: try stateFolder()))
        _ = try PendingSave.publish([FileChange(path: "project.json", before: Data(Self.project("Before").utf8), after: Data(Self.project("After").utf8)),
                                     FileChange(path: "texts/new.md", before: nil, after: Data("New".utf8))], slots: [:], state: state)
        try write("cut short", state.url, "pending-save-0f8fad5b-d9cb-469f-a165-70867728950e.tmp")
        try write(Self.project("Since"), folder, "project.json")
        await assertThrowsInterrupted { try await self.open(folder, access: .readOnly) }
        let session = try await open(folder)
        let documents = await session.current.snapshot.documents
        XCTAssertEqual(documents["project.json"], Data(Self.project("Since").utf8))
        XCTAssertNil(documents["texts/new.md"])
        guard case .saveSetAside(["project.json"], let record)? = session.openNotices.first else { return XCTFail("\(session.openNotices)") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: state.path).filter { $0.hasSuffix(".tmp") }, [])
        await session.close()
    }

    // MARK: - Electron's journal

    private let transaction = "0f8fad5b-d9cb-469f-a165-70867728950e"

    private func journal(_ version: Int, project: String = BookTestCase.project("After"), checkpoint: String? = nil) throws -> Data {
        func entry(_ before: String, _ after: String) -> [String: String] {
            ["before": Data(before.utf8).base64EncodedString(), "after": Data(after.utf8).base64EncodedString()]
        }
        var value: [String: Any] = ["version": version, "transaction": transaction, "manifests": [
            "project.json": entry(Self.project("Before"), project),
            "photos.json": version == 1 ? entry(Self.photos, "{ \"two\": {} }") : ["sha256": BookFiles.digest(Data(Self.photos.utf8))],
        ]]
        value["checkpoint"] = checkpoint
        return try JSONSerialization.data(withJSONObject: value)
    }

    func testAnElectronSaveLeftUnfinishedIsFinished() async throws {
        let line = "{\"version\":1,\"checkpoint\":\"\(transaction)\",\"label\":\"Cut \\ud83d\"}"
        for (version, half) in [(1, false), (1, true), (2, false), (3, false), (3, true)] {
            let folder = try makeBook("electron-\(version)-\(half).imageflow")
            let state = try electronFolder(folder)
            try journal(version, checkpoint: version == 3 ? line : nil).write(to: state.appendingPathComponent("pending-save.json"))
            // Electron replaces project.json first. It also died while it wrote the line, or before.
            if half { try write(Self.project("After"), folder, "project.json") }
            try write("x", folder, ".imageflow-write-0f8fad5b-d9cb-469f-a165-70867728950e.tmp")
            let ledger = state.appendingPathComponent("history/ledger.jsonl")
            let earlier = "{\"version\":1,\"checkpoint\":\"earlier\"}\n"
            try FileManager.default.createDirectory(at: ledger.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((earlier + (half ? line.prefix(20) : "")).utf8).write(to: ledger)

            await assertThrowsInterrupted { try await self.open(folder, access: .readOnly) }
            for _ in 1...2 {
                let session = try await open(folder)
                let documents = await session.current.snapshot.documents
                XCTAssertEqual(documents["project.json"], Data(Self.project("After").utf8))
                XCTAssertEqual(documents["photos.json"], Data((version == 1 ? "{ \"two\": {} }" : Self.photos).utf8))
                await session.close()
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: state.appendingPathComponent("pending-save.json").path))
            XCTAssertEqual(try contents(folder).keys.filter { $0.contains(".tmp") }, [])
            if version == 3 {
                XCTAssertEqual(try String(contentsOf: ledger, encoding: .utf8), earlier + line + "\n")
                XCTAssertEqual(try Data(contentsOf: try stateFolder().appendingPathComponent("history/ledger.jsonl")), try Data(contentsOf: ledger))
            }
        }
    }

    func testAJournalInsideTheBookIsFinishedToo() async throws {
        let folder = try makeBook()
        let legacy = folder.appendingPathComponent(".imageflow/persistence")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try journal(1).write(to: legacy.appendingPathComponent("pending-save.json"))
        let session = try await open(folder)
        let project = await session.current.snapshot.project
        XCTAssertEqual(project, Data(Self.project("After").utf8))
        await session.close()
    }

    func testAnElectronSaveThatCannotBeFinishedIsRefusedAndKept() async throws {
        let folder = try makeBook()
        let path = try electronFolder(folder).appendingPathComponent("pending-save.json")
        try write(Self.project("Someone else"), folder, "project.json")
        for bytes in [try journal(1), try journal(2), Data("{".utf8), try journal(4), try journal(1, project: "not JSON"),
                      try journal(3, checkpoint: "{\"checkpoint\":\"another\"}"), try journal(3)] {
            try bytes.write(to: path)
            await assertThrowsInterrupted { try await self.open(folder) }
            XCTAssertEqual(try Data(contentsOf: path), bytes)
            XCTAssertEqual(text(folder, "project.json"), Self.project("Someone else"))
            XCTAssertEqual(text(folder, "photos.json"), Self.photos)
        }
    }

    func testAHalfDoneSyncIsRefused() async throws {
        let folder = try makeBook()
        let sync = try electronFolder(folder).appendingPathComponent("sync")
        try FileManager.default.createDirectory(at: sync, withIntermediateDirectories: true)
        try Data("{\"version\":1,\"pull\":{}}".utf8).write(to: sync.appendingPathComponent("sync.json"))
        for access in [BookAccess.edit, .readOnly] { await assertThrows(.unfinishedSync) { try await self.open(folder, access: access) } }
        try Data("{\"version\":1,\"enabled\":true}".utf8).write(to: sync.appendingPathComponent("sync.json"))
        let session = try await open(folder)
        await session.close()
    }

    private func assertThrowsInterrupted<T>(line: UInt = #line, _ body: () async throws -> T) async {
        let thrown = await error(body)
        guard case .interruptedSave = thrown else { return XCTFail("\(String(describing: thrown))", line: line) }
    }
}

/// Interrupted saves and what happened to the book since.
final class BookInterruptedTests: BookTestCase {
    /// Leaves the book as a crash in the middle of a save of photos.json and a text does.
    private func crash(_ folder: URL) throws {
        let state = try XCTUnwrap(try StateFolder(existing: try stateFolder()))
        let project = try Data(contentsOf: folder.appendingPathComponent("project.json"))
        let changes = [FileChange(path: "project.json", before: project, after: project),
                       FileChange(path: "photos.json", before: Data(Self.photos.utf8), after: Data("{}".utf8)),
                       FileChange(path: "texts/intro.md", before: Data("Hello\n".utf8), after: Data("Saved".utf8))]
        _ = try PendingSave.publish(changes, slots: [:], state: state)
        try write("Saved", folder, "texts/intro.md")
    }

    /// The other manifest was not changed by the save, but it is half of what the save was made from.
    func testASaveIsNotFinishedBesideAManifestItNeverSaw() async throws {
        for change in ["nothing", "project", "id"] {
            let folder = try makeBook(change + ".imageflow")
            try await visit(folder)
            try crash(folder)
            if change == "project" { try write(Self.project("Theirs"), folder, "project.json") }
            if change == "id" { try write(Self.project("Theirs", id: BookFiles.newName()), folder, "project.json") }
            let session = try await open(folder)
            XCTAssertEqual(text(folder, "photos.json"), change == "nothing" ? "{}" : Self.photos, change)
            if change == "project" {
                guard case .saveSetAside(["project.json"], _)? = session.openNotices.first else { return XCTFail("\(session.openNotices)") }
            } else { XCTAssertEqual(session.openNotices, []) }
            // Another book's: the save stays with the book it is of.
            XCTAssertEqual(try pending() != nil, change == "id")
            await session.close()
        }
    }

    /// The same through a session: what it writes down includes the manifest that stays.
    func testTheRecordNamesTheManifestThatStays() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        let found = Box<[PendingSave.File]>([])
        await session.setProbe { [self] step in if step == .recorded { found.value = try XCTUnwrap(try pending()).files } }
        try await edit(session, ["photos.json": "{}", "texts/intro.md": "Saved"])
        try await session.save()
        await session.close()
        let kept = try XCTUnwrap(found.value.first { $0.path == "project.json" })
        guard case .keep = kept.content else { return XCTFail("\(kept)") }
        XCTAssertEqual(kept.before, BookFiles.digest(Data(Self.project("Before").utf8)))
    }

    /// The record must be on the disk before the first file is replaced.
    func testTheRecordIsFlushedBeforeAFileIsReplaced() async throws {
        let folder = try makeBook()
        try await visit(folder)
        let state = try XCTUnwrap(try StateFolder(existing: try stateFolder()))
        let order = Box<[String]>([])
        let saver = BookSaver(folder: folder.path, state: state) { step in if step == .recorded { order.value.append("recorded") } }
        try BookFiles.$flushed.withValue({ path in order.value.append(path == state.path ? "state" : "book") }) {
            try saver.save([FileChange(path: "photos.json", before: Data(Self.photos.utf8), after: Data("{}".utf8)),
                            FileChange(path: "texts/intro.md", before: Data("Hello\n".utf8), after: Data("Saved".utf8))])
        }
        XCTAssertEqual(order.value.prefix(2), ["state", "recorded"])
        XCTAssertEqual(order.value.last, "state", "\(order.value)")
    }

    /// A folder that was made for a text is on the disk before the save counts as done, and so is its name in the one above it.
    func testNewFoldersAreFlushed() async throws {
        let folder = try makeBook(), flushed = Box<[String]>([])
        try BookFiles.$flushed.withValue({ flushed.value.append($0) }) {
            try BookSaver(folder: folder.path, state: nil).save([FileChange(path: "texts/a/b/new.md", before: nil, after: Data("New".utf8))])
        }
        XCTAssertEqual(Set(flushed.value), Set(["", "/texts", "/texts/a", "/texts/a/b"].map { folder.path + $0 }))
    }

    /// Stops a save so that it can neither end nor be taken back.
    private func interrupt(_ session: BookSession, _ files: [String: String?] = ["photos.json": "{}", "texts/intro.md": "Edited"]) async throws {
        await session.setProbe { step in
            switch step {
            case .replaced("texts/intro.md"), .returned: throw Injected()
            default: break
            }
        }
        try await edit(session, files)
        let failure = await error { try await session.save() }
        guard case .saveInterrupted? = failure else { throw Injected() }
        await session.setProbe { _ in }
    }

    func testRevertingAfterAnInterruptedSaveIsNotFinishedUntilItIsSaved() async throws {
        let folder = try makeBook()
        let before = try contents(folder)
        let session = try await open(folder)
        try await interrupt(session)
        _ = try await session.revert(to: .saved)
        var state = await session.current
        XCTAssertTrue(state.hasUnsavedEdits, "the discarded edits would come back")
        try await session.save()
        state = await session.current
        XCTAssertFalse(state.hasUnsavedEdits)
        await session.close()
        try await visit(folder)
        XCTAssertEqual(try contents(folder), before)
    }

    func testAnInterruptedSaveComesBeforeAMoveACopyAndAnAnswer() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        try await interrupt(session)
        let target = work.appendingPathComponent("Copy.imageflow", isDirectory: true)
        let copying = await error { try await session.copy(to: target) }
        XCTAssertEqual(copying, .saveInterrupted("Save the book before copying it."))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        let answering = await error { try await session.answer(.same) }
        XCTAssertEqual(answering, .saveInterrupted("Save the book first."))
        let moved = try copy(folder, "Moved.imageflow")
        try FileManager.default.removeItem(at: folder)
        let moving = await error { try await session.moved(to: moved, confirmed: true) }
        XCTAssertEqual(moving, .saveInterrupted("The book cannot be moved to another disk before that."))
        // What it holds can still be rescued.
        _ = try await session.rescue(to: target)
        XCTAssertEqual(text(target, "texts/intro.md"), "Edited")
        await session.close()
    }

    /// A save of one file leaves no record, unless the file has to go aside.
    func testAnInterruptedSaveOfOneFileComesBeforeAnAnswer() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        if try work.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey]).volumeSupportsSwapRenaming != true { await session.setWay(.replace) }
        try await interrupt(session, ["texts/intro.md": "Edited"])
        XCTAssertNil(try pending())
        let answering = await error { try await session.answer(.same) }
        XCTAssertEqual(answering, .saveInterrupted("Save the book first."))
        try await session.save()
        try await session.answer(.same)
        await session.close()
        XCTAssertEqual(text(folder, "texts/intro.md"), "Edited")
    }

    func testRevertingWaitsForAConflict() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        try await edit(session, ["texts/intro.md": "Mine"])
        try write("Theirs", folder, "texts/intro.md")
        await session.checkOutside()
        for version in [BookSession.Version.saved, .opened] {
            await assertThrows(.unresolvedConflict(["texts/intro.md"])) { try await session.revert(to: version) }
        }
        let now = await session.current.snapshot.documents["texts/intro.md"]
        XCTAssertEqual(now, Data("Mine".utf8))
        await session.close()
    }
}
