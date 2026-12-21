import XCTest
@testable import ImageFlowBook

/// Opening, editing, Undo and saving, without interruptions.
final class BookSessionTests: BookTestCase {
    /// The books 1.0 is held to (tests/compat): opened, edited, saved, undone and saved again, they are what they were.
    func testCompatibilityBooksComeBackByteForByte() async throws {
        for name in ["starter", "calendar", "typography"] {
            let folder = work.appendingPathComponent(name + ".imageflow")
            try FileManager.default.copyItem(at: repository.appendingPathComponent("tests/compat/books/" + name), to: folder)
            let before = try contents(folder)
            let session = try await open(folder)
            let snapshot = await session.current.snapshot
            for (path, bytes) in snapshot.documents { XCTAssertEqual(BookFiles.digest(bytes), before[path], path) }
            XCTAssertEqual(Set(snapshot.documents.keys).union(snapshot.resources.keys),
                           Set(before.keys.filter { !BookPath.ignores(($0 as NSString).lastPathComponent) && $0 != "assets-meta.json" }))
            try await session.save()
            XCTAssertEqual(try contents(folder), before)

            let project = String(decoding: snapshot.project, as: UTF8.self)
            let edited = project.replacingOccurrences(of: "\"title\": \"", with: "\"title\": \"New ", options: [], range: project.range(of: "\"title\": \""))
            try await edit(session, ["project.json": edited])
            try await session.save()
            var expected = before
            expected["project.json"] = BookFiles.digest(Data(edited.utf8))
            XCTAssertEqual(try contents(folder), expected)

            _ = try await session.undo()
            try await session.save()
            XCTAssertEqual(try contents(folder), before)
            await session.close()
        }
    }

    func testEditSaveReopen() async throws {
        let folder = try makeBook()
        chmod(folder.appendingPathComponent("project.json").path, 0o640)
        let session = try await open(folder)
        let first = await session.current
        let commit = try await session.apply(command(["project.json": Self.project("After"), "texts/new/deep.md": "New\n", "texts/old.md": nil]),
                                             basedOn: first.snapshot.revision, context: RulesContext(facts: Data("facts".utf8)))
        XCTAssertEqual(commit.paths, ["project.json", "texts/new/deep.md", "texts/old.md"])
        XCTAssertEqual(commit.reply, Data("facts".utf8))
        XCTAssertNotEqual(commit.snapshot.revision, first.snapshot.revision)
        XCTAssertNotNil(commit.snapshot.revision.id.range(of: "^[a-f0-9-]{36}$", options: .regularExpression), "what the render URLs accept")
        XCTAssertEqual(first.snapshot.project, Data(Self.project("Before").utf8), "an older snapshot changed")
        XCTAssertEqual(text(folder, "project.json"), Self.project("Before"), "written before save")
        var state = await session.current
        XCTAssertTrue(state.hasUnsavedEdits)

        try await session.save()
        state = await session.current
        XCTAssertFalse(state.hasUnsavedEdits)
        XCTAssertEqual(state.snapshot.revision, commit.snapshot.revision, "a save is no new revision")
        XCTAssertEqual(try BookFiles.info(folder.appendingPathComponent("project.json").path).st_mode & 0o777, 0o640)
        await session.close()

        let again = try await open(folder)
        let documents = await again.current.snapshot.documents
        XCTAssertEqual(documents, commit.snapshot.documents)
        XCTAssertEqual(try contents(folder).keys.sorted(), ["photos.json", "photos/one.jpg", "project.json", "template/index.tsx",
                                                            "texts/intro.md", "texts/new/deep.md"])
        await again.close()
    }

    func testUndoAndRedoAcrossSaves() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        try await edit(session, ["project.json": Self.project("One")], label: "First")
        try await session.save()
        try await edit(session, ["project.json": Self.project("Two"), "texts/extra.md": "Extra"], label: "Second")
        try await session.save()
        var history = await session.current.history
        XCTAssertEqual(history, BookHistoryState(undo: "Second", redo: nil, shortened: false))

        _ = try await session.undo()
        try await session.save()
        XCTAssertEqual(text(folder, "project.json"), Self.project("One"))
        XCTAssertNil(text(folder, "texts/extra.md"))
        _ = try await session.undo()
        history = await session.current.history
        XCTAssertEqual(history, BookHistoryState(undo: nil, redo: "First", shortened: false))
        let nothing = try await session.undo()
        XCTAssertNil(nothing)
        _ = try await session.redo()
        _ = try await session.redo()
        try await session.save()
        XCTAssertEqual(text(folder, "project.json"), Self.project("Two"))
        XCTAssertEqual(text(folder, "texts/extra.md"), "Extra")

        _ = try await session.undo()
        try await edit(session, ["project.json": Self.project("Three")], label: "Third")
        history = await session.current.history
        XCTAssertEqual(history, BookHistoryState(undo: "Third", redo: nil, shortened: false))
        // An edit that changes nothing is no step and no revision.
        let revision = await session.current.snapshot.revision
        let same = try await edit(session, ["project.json": Self.project("Three")], label: "Nothing")
        XCTAssertEqual(same.paths, [])
        XCTAssertEqual(same.snapshot.revision, revision)
        await session.close()
    }

    func testUndoKeepsAChangeThatIsNotUndoable() async throws {
        let replays = Box<[BookStep.Direction]>([])
        let session = try await open(try makeBook(), rules: TestRules(replayed: { replays.value.append($0) }))
        try await edit(session, ["project.json": Self.project("Placed"), "photos.json": "{ \"one\": {}, \"two\": {} }"], label: "Place")
        try await edit(session, ["photos.json": "{ \"one\": {}, \"two\": { \"located\": true } }"], label: "Locate", undoable: false)
        let label = await session.current.history.undo
        XCTAssertEqual(label, "Place")
        let undone = try await session.undo()
        XCTAssertEqual(replays.value, [.undo])
        XCTAssertEqual(undone?.snapshot.project, Data(Self.project("Before").utf8))
        XCTAssertTrue(String(decoding: undone!.snapshot.photos, as: UTF8.self).contains("located"))
        let redone = try await session.redo()
        XCTAssertEqual(replays.value, [.undo, .redo])
        XCTAssertEqual(redone?.snapshot.project, Data(Self.project("Placed").utf8))
        await session.close()
    }

    func testHistoryIsBounded() async throws {
        let session = try await open(try makeBook())
        for number in 1...105 { try await edit(session, ["project.json": Self.project("\(number)")]) }
        var steps = 0
        while try await session.undo() != nil { steps += 1 }
        XCTAssertEqual(steps, 100)
        let project = await session.current.snapshot.project
        XCTAssertEqual(project, Data(Self.project("5").utf8))
        await session.close()
    }

    func testAStaleEditIsRejectedAndEditsTakeTurns() async throws {
        let session = try await open(try makeBook())
        let start = await session.current.snapshot.revision
        try await edit(session, ["project.json": Self.project("Newer")])
        await assertThrows(.staleRevision) { try await session.apply(self.command(["project.json": Self.project("Stale")]), basedOn: start) }
        var project = await session.current.snapshot.project
        XCTAssertEqual(project, Data(Self.project("Newer").utf8))

        // Chosen against the same revision and sent at once: one is carried out, whichever comes first.
        let revision = await session.current.snapshot.revision
        let commands = try (0..<8).map { _ in try command([:], append: ["project.json": "\n"], delay: 1_000_000) }
        let done = await withTaskGroup(of: Bool.self) { group in
            for command in commands { group.addTask { (try? await session.apply(command, basedOn: revision)) != nil } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        XCTAssertEqual(done, 1)
        project = await session.current.snapshot.project
        XCTAssertEqual(project, Data((Self.project("Newer") + "\n").utf8))
        await session.close()
    }

    func testAChangeTheStoreMustNotWriteLeavesTheBook() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        let before = await session.current.snapshot.revision
        for files: [String: String?] in [["../outside.md": "x"], ["texts/../project.json": "x"], ["/tmp/x": "x"], ["template/index.tsx": "x"],
                                         ["texts/.imageflow-write-x.tmp": "x"], ["project.json": nil], ["project.json": "{"],
                                         ["project.json": Self.project("Future", version: 8)], ["photos.json": "[]"],
                                         ["texts/INTRO.md": "x"], ["texts/large.md": String(repeating: "x", count: 5 << 20 + 1)]] {
            let refused = await error { try await self.edit(session, files) }
            guard case .invalidChange = refused else { XCTFail("\(files.keys) gave \(String(describing: refused))"); continue }
        }
        let state = await session.current
        XCTAssertEqual(state.snapshot.revision, before)
        XCTAssertFalse(state.hasUnsavedEdits)
        await session.close()
    }

    func testWhatIsNoBookIsRefusedAndLeftAlone() async throws {
        let folder = try makeBook()
        await assertThrows(.notABook("There is nothing at \(work.path)/None.")) { try await self.open(self.work.appendingPathComponent("None")) }
        await assertThrows(.notABook("project.json is not a folder.")) { try await self.open(folder.appendingPathComponent("project.json")) }
        await assertThrows(.notABook("Missing book file: project.json.")) { try await self.open(self.work) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateRoot.path), "state for a folder that is no book")

        for (project, expected) in [(Self.project("Future", version: 8), BookError.newerFormat(8)),
                                    ("{ \"schemaVersion\": 1", .unreadable(file: "project.json", reason: "It contains invalid JSON.")),
                                    ("{ \"schemaVersion\": 1 }", .unreadable(file: "project.json", reason: "It does not hold a book."))] {
            try write(project, folder, "project.json")
            await assertThrows(expected) { try await self.open(folder) }
            XCTAssertEqual(text(folder, "project.json"), project)
        }
        XCTAssertEqual(BookError.newerFormat(8).localizedDescription, "This book was saved by a newer version of ImageFlow (book format 8; "
            + "this version reads formats up to 7). Update ImageFlow to open it. The book was not changed.")

        try write(Self.project("rules-refuse"), folder, "project.json")
        do { _ = try await open(folder); XCTFail("opened") } catch { XCTAssertTrue(error is TestRules.Refused) }

        // A link out of the book is not followed; one inside it is, as in Electron.
        try write(Self.project("Elsewhere"), work, "elsewhere.json")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("project.json"))
        symlink("../elsewhere.json", folder.appendingPathComponent("project.json").path)
        await assertThrows(.unreadable(file: "project.json", reason: "It points outside the book folder.")) { try await self.open(folder) }
        unlink(folder.appendingPathComponent("project.json").path)
        try write(Self.project("Linked"), folder, "real.json")
        symlink("real.json", folder.appendingPathComponent("project.json").path)
        let session = try await open(folder)
        try await edit(session, ["project.json": Self.project("Saved")])
        try await session.save()
        XCTAssertEqual(text(folder, "project.json"), Self.project("Saved"))
        XCTAssertEqual(text(folder, "real.json"), Self.project("Linked"))
        await session.close()
    }

    func testOneWriterAtATimeAndReadersThatWriteNothing() async throws {
        let folder = try makeBook()
        let before = try contents(folder)
        let reader = try await open(folder, access: .readOnly)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateRoot.path))
        await assertThrows(.readOnly) { try await self.edit(reader, ["texts/intro.md": "x"]) }
        await assertThrows(.readOnly) { try await reader.save() }

        let writer = try await open(folder)
        await assertThrows(.alreadyOpen) { try await self.open(folder) }
        // A copy is another book.
        let copy = work.appendingPathComponent("Copy.imageflow")
        try FileManager.default.copyItem(at: folder, to: copy)
        let other = try await open(copy)
        await writer.close()
        await assertThrows(.closed) { try await self.edit(writer, ["texts/intro.md": "x"]) }
        let next = try await open(folder)
        for session in [reader, other, next] { await session.close() }
        XCTAssertEqual(try contents(folder), before)
    }

    /// The key Electron files a book's state under (desktop/source-identity.ts), by the commands it asks.
    func testTheStateFolderIsElectrons() throws {
        func run(_ tool: String, _ arguments: [String]) throws -> String {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: output, as: UTF8.self)
        }
        for folder in [try makeBook(), repository] {
            let device = try XCTUnwrap(run("/bin/df", ["-P", folder.path]).split(separator: "\n").last?.split(separator: " ").first)
            let info = try run("/usr/sbin/diskutil", ["info", "-plist", String(device)])
            let plist = try PropertyListSerialization.propertyList(from: Data(info.utf8), format: nil) as? [String: Any]
            let volume = try XCTUnwrap(plist?["VolumeUUID"] as? String).lowercased()
            let file = try BookFiles.info(folder.path)
            XCTAssertEqual(try StateFolder.key(of: folder), "volume-\(volume)-\(file.st_ino)-\(nanoseconds(file.st_birthtimespec))")
        }
    }
}
