import XCTest
@testable import ImageFlowBook

/// Saves that are stopped, met by another program, or were left unfinished by Electron.
final class BookSaveTests: BookTestCase {
    /// One file; the two manifests, which Electron's journal covers; and every kind of change at once.
    static let edits: [(name: String, files: [String: String?])] = [
        ("project", ["project.json": project("After")]),
        ("manifests", ["project.json": project("After"), "photos.json": "{ \"two\": {} }\n"]),
        ("everything", ["project.json": project("After"), "photos.json": "{ \"two\": {} }\n", "texts/intro.md": "Changed\n",
                        "texts/new.md": "New\n", "texts/old.md": nil]),
        ("texts", ["texts/intro.md": "Changed\n", "texts/old.md": nil]),
    ]

    private func expected(_ files: [String: String?], from documents: [String: Data]) -> [String: Data] {
        var result = documents
        for (path, text) in files { result[path] = text.map { Data($0.utf8) } }
        return result
    }

    /// What a crash leaves is what is on disk at that instant. The probe copies it at every step, and the copy is opened
    /// as the next launch would.
    func testACrashAtAnyStepLeavesTheOldBookOrTheNewOne() async throws {
        for (name, files) in Self.edits {
            let folder = try makeBook(name + ".imageflow")
            let session = try await open(folder)
            let old = await session.current.snapshot.documents
            let new = expected(files, from: old)
            let crashes = Box<[(SaveStep, URL)]>([])
            let (work, stateRoot, state) = (self.work!, self.stateRoot, try stateFolder(folder))
            await session.setProbe { step in
                let copy = work.appendingPathComponent("crash-\(name)-\(crashes.value.count).imageflow")
                try FileManager.default.copyItem(at: folder, to: copy)
                try FileManager.default.copyItem(at: state, to: stateRoot.appendingPathComponent(try StateFolder.key(of: copy)))
                crashes.value.append((step, copy))
            }
            try await edit(session, files)
            try await session.save()
            await session.close()
            XCTAssertGreaterThanOrEqual(crashes.value.count, 5)

            var sawMixture = false
            for (step, copy) in crashes.value {
                let there = "\(name), \(step)"
                // Also a program that knows nothing of the record finds whole files of a readable book.
                let raw = try BookDisk.read(copy).documents
                XCTAssertNoThrow(try BookFormat.check(raw), there)
                for (path, bytes) in raw { XCTAssertTrue(bytes == old[path] || bytes == new[path], "\(there): \(path)") }
                sawMixture = sawMixture || (raw != old && raw != new)

                let reopened = try await open(copy)
                let documents = await reopened.current.snapshot.documents
                await reopened.close()
                switch step {
                case .checked, .staged: XCTAssertEqual(documents, old, there)
                case .recorded, .replaced, .synced, .forgotten: XCTAssertEqual(documents, new, there)
                }
                XCTAssertEqual(try contents(copy).keys.filter { $0.contains(".tmp") }, [], there)
                XCTAssertNil(try PendingSave.find(folder: copy.path, state: StateFolder(root: stateRoot, book: copy, creating: false)), there)
            }
            XCTAssertEqual(sawMixture, files.count > 1, "the crash between two files was not met")
        }
    }

    func testAnErrorAtAnyStepTakesTheSaveBack() async throws {
        for (name, files) in Self.edits {
            let folder = try makeBook(name + ".imageflow")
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
                do { try await session.save(); break } catch { XCTAssertTrue(error is Injected, "\(error)") }
                XCTAssertEqual(try contents(folder), before, "\(name), \(steps.value.last!)")
                XCTAssertNil(try PendingSave.find(folder: folder.path, state: StateFolder(root: stateRoot, book: folder, creating: false)))
                let unsaved = await session.current.hasUnsavedEdits
                XCTAssertTrue(unsaved)
            }
            XCTAssertGreaterThanOrEqual(steps.value.count, 4)
            XCTAssertEqual(try BookDisk.read(folder).documents, expected(files, from: old))
            await session.close()
        }
    }

    func testASaveThatCannotBeTakenBackIsFinishedByTheNext() async throws {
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
        let folder = try makeBook()
        let state = try XCTUnwrap(try StateFolder(root: stateRoot, book: folder, creating: true))
        let old = try BookDisk.read(folder).documents
        let new = expected(Self.edits[2].files, from: old)
        let changes = Self.edits[2].files.keys.map { FileChange(path: $0, before: old[$0], after: new[$0]) }
        let before = try contents(folder)
        for step in [SaveStep.recorded, .replaced("texts/new.md"), .replaced("photos.json"), .replaced("texts/old.md"), .synced] {
            XCTAssertThrowsError(try BookSaver(folder: folder.path, state: state, swaps: false, probe: { if $0 == step { throw Injected() } }).save(changes))
            XCTAssertEqual(try contents(folder), before, "\(step)")
        }
        try write("Theirs", folder, "texts/new.md")
        XCTAssertThrowsError(try BookSaver(folder: folder.path, state: state, swaps: false).save(changes)) {
            XCTAssertEqual($0 as? BookError, .changedOutside(["texts/new.md"]))
        }
        try FileManager.default.removeItem(at: folder.appendingPathComponent("texts/new.md"))
        try BookSaver(folder: folder.path, state: state, swaps: false).save(changes)
        XCTAssertEqual(try BookDisk.read(folder).documents, new)
        XCTAssertEqual(try contents(folder).keys.filter { $0.contains(".tmp") }, [])
    }

    /// A record of this store whose files were changed since (by Electron, which does not read it) never overwrites them.
    func testARecordThatNoLongerAppliesIsSetAside() async throws {
        let folder = try makeBook()
        let state = try XCTUnwrap(try StateFolder(root: stateRoot, book: folder, creating: true))
        _ = try PendingSave.publish([FileChange(path: "project.json", before: Data(Self.project("Before").utf8), after: Data(Self.project("After").utf8)),
                                     FileChange(path: "texts/new.md", before: nil, after: Data("New".utf8))], state: state)
        try write(Self.project("Since"), folder, "project.json")
        let session = try await open(folder)
        let documents = await session.current.snapshot.documents
        XCTAssertEqual(documents["project.json"], Data(Self.project("Since").utf8))
        XCTAssertNil(documents["texts/new.md"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: state.url.path).filter { $0.hasPrefix("native-save-set-aside-") }.count, 1)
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
        let line = "{\"version\":1,\"checkpoint\":\"\(transaction)\",\"label\":\"Edit\"}"
        for (version, half) in [(1, false), (1, true), (2, false), (3, false), (3, true)] {
            let folder = try makeBook("electron-\(version)-\(half).imageflow")
            let state = try stateFolder(folder)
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
            if version == 3 { XCTAssertEqual(try String(contentsOf: ledger, encoding: .utf8), earlier + line + "\n") }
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
        let path = try stateFolder(folder).appendingPathComponent("pending-save.json")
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
        let sync = try stateFolder(folder).appendingPathComponent("sync")
        try FileManager.default.createDirectory(at: sync, withIntermediateDirectories: true)
        try Data("{\"version\":1,\"pull\":{}}".utf8).write(to: sync.appendingPathComponent("sync.json"))
        await assertThrows(.unfinishedSync) { try await self.open(folder) }
        try Data("{\"version\":1,\"enabled\":true}".utf8).write(to: sync.appendingPathComponent("sync.json"))
        let session = try await open(folder)
        await session.close()
    }

    private func assertThrowsInterrupted<T>(line: UInt = #line, _ body: () async throws -> T) async {
        let thrown = await error(body)
        guard case .interruptedSave = thrown else { return XCTFail("\(String(describing: thrown))", line: line) }
    }
}
