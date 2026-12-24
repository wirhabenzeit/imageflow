import XCTest
@testable import ImageFlowBook

/// The history of saves that the app writes itself, in Electron's format.
final class SaveLedgerTests: BookTestCase {
    private struct Line: Decodable {
        struct Change: Decodable { let before: String, after: String }
        let checkpoint: String
        var label: String?, origin: String?, manifests: [String: Change]?
    }
    private func lines() throws -> [Line] {
        let text = text(try stateFolder(), SaveLedger.name) ?? ""
        return try text.split(separator: "\n").map { try JSONDecoder().decode(Line.self, from: Data($0.utf8)) }
    }

    func testEachEditOfTheBookHasItsLineOnceItIsSaved() async throws {
        let folder = try makeBook(), session = try await open(folder)
        let first = try await edit(session, ["project.json": Self.project("One")], label: "First \"edit\"")
        try await edit(session, ["texts/intro.md": "Only a text\n"], label: "Text")
        let second = try await edit(session, ["project.json": Self.project("Two")], label: String(repeating: "é", count: 200))
        XCTAssertEqual(try lines().count, 0)
        XCTAssertNotNil(first.checkpoint)
        let early = await session.fate(of: try XCTUnwrap(second.checkpoint))
        XCTAssertEqual(early, .waiting)
        try await session.save()
        let saved = try lines()
        XCTAssertEqual(saved.map { $0.checkpoint }, [first.checkpoint, second.checkpoint].compactMap { $0 })
        XCTAssertEqual(saved.map { $0.label }, ["First \"edit\"", String(repeating: "é", count: 160)])
        XCTAssertEqual(saved.map { $0.origin }, ["app", "app"])
        let project = try Data(contentsOf: folder.appendingPathComponent("project.json"))
        XCTAssertEqual(saved[0].manifests?["project.json"]?.after, saved[1].manifests?["project.json"]?.before)
        XCTAssertEqual(saved[1].manifests?["project.json"]?.after, BookFiles.digest(project))
        // Taken back and repeated without a save between: there is nothing to save, but it was done.
        _ = try await session.undo()
        _ = try await session.redo()
        await session.close()
        XCTAssertEqual(try lines().suffix(2).map { $0.label?.prefix(6) }, ["Undo é", "Redo é"])
    }

    func testAHistoryThatCannotBeWrittenKeepsNoBookFromBeingSaved() async throws {
        let folder = try makeBook(), session = try await open(folder), ledger = try stateFolder().appendingPathComponent(SaveLedger.name)
        try FileManager.default.createDirectory(at: ledger, withIntermediateDirectories: true)
        let first = try await edit(session, ["project.json": Self.project("One")])
        try await session.save()
        let fate = await session.fate(of: try XCTUnwrap(first.checkpoint))
        XCTAssertEqual(fate, .waiting)
        try FileManager.default.removeItem(at: ledger)
        let second = try await edit(session, ["project.json": Self.project("Two")])
        try await session.save()
        XCTAssertEqual(try lines().map { $0.checkpoint }, [first.checkpoint, second.checkpoint].compactMap { $0 })
    }

    /// With one entry for each edit of a book whose history can never be written, memory and the time for each save would grow for as long as it is open.
    func testOnlySoManyLinesWait() async throws {
        let folder = try makeBook(), session = try await open(folder), ledger = try stateFolder().appendingPathComponent(SaveLedger.name)
        try FileManager.default.createDirectory(at: ledger, withIntermediateDirectories: true)
        let count = BookSession.maximumUnrecorded + 20
        var made: [String?] = []
        for number in 1...count { made.append(try await edit(session, ["project.json": Self.project("Title \(number)")]).checkpoint) }
        try await session.save()
        try FileManager.default.removeItem(at: ledger)
        await session.close()
        let kept = try lines().map { $0.checkpoint }, newest = made.suffix(BookSession.maximumUnrecorded).compactMap { $0 }
        XCTAssertEqual(kept, newest)
    }

    /// Edits that were taken back wait for their lines, but the book has nothing to lose.
    func testAHistoryThatIsNotWrittenKeepsNoBookOpen() async throws {
        let session = try await open(try makeBook())
        try await edit(session, ["project.json": Self.project("One")])
        _ = try await session.undo()
        let started = RulesCall<Void>(), goOn = DispatchSemaphore(value: 0)
        let hold = Task { try? await session.replaceResources { _ in started.end(.success(())); goOn.wait() } }
        try await started.answer()
        let result = await session.close(within: 0.3)
        guard case .closed = result else { return XCTFail("\(result)") }
        goOn.signal()
        await hold.value
        // It writes them on its way out.
        await session.close()
        XCTAssertEqual(try lines().map { $0.label }, ["Edit", "Undo Edit"])
    }

    /// What the user gives up with the book was never in it.
    func testAbandonedEditsHaveNoLine() async throws {
        let session = try await open(try makeBook())
        let saved = try await edit(session, ["project.json": Self.project("One")])
        try await session.save()
        try await edit(session, ["project.json": Self.project("Two")])
        await session.abandon()
        XCTAssertEqual(try lines().map { $0.checkpoint }, [saved.checkpoint].compactMap { $0 })
    }

    /// `resolve` drops the edits that are not on disk; one that is, whose line could not be written, keeps it.
    func testEditsThatWereDiscardedHaveNoLine() async throws {
        let folder = try makeBook(), session = try await open(folder), ledger = try stateFolder().appendingPathComponent(SaveLedger.name)
        try FileManager.default.createDirectory(at: ledger, withIntermediateDirectories: true)
        let saved = try await edit(session, ["project.json": Self.project("Saved")])
        try await session.save()
        try FileManager.default.removeItem(at: ledger)
        let dropped = try await edit(session, ["project.json": Self.project("Dropped")])
        try write(Self.project("Theirs"), folder, "project.json")
        await session.checkOutside()
        let change = await session.current.outsideChange
        _ = try await session.resolve(try XCTUnwrap(change).id, keeping: .outside)
        let fate = await session.fate(of: try XCTUnwrap(dropped.checkpoint))
        XCTAssertEqual(fate, .discarded)
        try await session.save()
        XCTAssertEqual(try lines().map { $0.checkpoint }, [saved.checkpoint].compactMap { $0 })
    }

    /// Undo of the version on disk brings the edits back, Redo drops them again, unless they were saved in between.
    func testUndoOfADiscardBringsTheLinesBack() async throws {
        for savesBetween in [false, true] {
            let folder = try makeBook("Book \(savesBetween)"), session = try await open(folder)
            let dropped = try await edit(session, ["project.json": Self.project("Dropped")]), id = try XCTUnwrap(dropped.checkpoint)
            try write(Self.project("Theirs"), folder, "project.json")
            await session.checkOutside()
            let change = await session.current.outsideChange
            _ = try await session.resolve(try XCTUnwrap(change).id, keeping: .outside)
            var fates = [await session.fate(of: id)]
            _ = try await session.undo()
            fates.append(await session.fate(of: id))
            if savesBetween { try await session.save() }
            _ = try await session.redo()
            fates.append(await session.fate(of: id))
            XCTAssertEqual(fates, [.discarded, .waiting, savesBetween ? .recorded : .discarded])
            _ = try await session.undo()
            try await session.save()
            let last = await session.fate(of: id)
            XCTAssertEqual(last, .recorded)
            await session.close()
        }
    }

    func testNoLineIsWrittenTwice() async throws {
        let session = try await open(try makeBook()), history = try stateFolder().path + "/history"
        let first = try await edit(session, ["project.json": Self.project("One")])
        try await BookFiles.$fault.withValue({ call, path in call == .flush && path == history ? EIO : nil }) { _ = try await session.save() }
        let second = try await edit(session, ["project.json": Self.project("Two")])
        try await session.save()
        XCTAssertEqual(try lines().map { $0.checkpoint }, [first.checkpoint, second.checkpoint].compactMap { $0 })
    }

    /// However it came about: an attempt that wrote its lines, or all but a part of the last, and was not known to.
    func testLinesThatAreThereAlreadyAreNotAddedAgain() throws {
        _ = try makeBook()
        let state = try XCTUnwrap(try StateFolder(existing: stateFolder())), ledger = SaveLedger(state: state, legacyFolder: work.path + "/none")
        let all = ["one", "two", "three", "four"].map { "{\"checkpoint\":\"\($0)\"}" }
        let whole = all.map { $0 + "\n" }.joined()
        try ledger.append([all[0]])
        for there in [all[0] + "\n", all[0] + "\n" + all[1] + "\n", all[0] + "\n" + all[1] + "\n" + all[2].prefix(9), whole] {
            try write(there, try stateFolder(), SaveLedger.name)
            try ledger.append(all)
            XCTAssertEqual(text(try stateFolder(), SaveLedger.name), whole, there)
        }
    }

    func testALongHistoryKeepsItsNewestLines() throws {
        let state = try XCTUnwrap(try { _ = try makeBook(); return try StateFolder(existing: stateFolder()) }())
        let ledger = SaveLedger(state: state, legacyFolder: work.path + "/none")
        func line(_ number: Int) -> String { "{\"checkpoint\":\"\(number)\",\"x\":\"" + String(repeating: "x", count: 1000) + "\"}" }
        let count = SaveLedger.maximumSize / (line(1000).utf8.count + 1)
        try ledger.append((1...count).map(line))
        XCTAssertEqual(try lines().count, count)
        try ledger.append([line(count + 1), line(count + 2)])
        let left = try lines()
        XCTAssertEqual(left.last?.checkpoint, String(count + 2))
        XCTAssertEqual(left.count, SaveLedger.keptSize / (line(1000).utf8.count + 1))
        XCTAssertEqual(left.first?.checkpoint, String(count + 3 - left.count))
    }

    func testALineThatWasCutOffIsClosedOrFinished() throws {
        _ = try makeBook()
        let state = try XCTUnwrap(try StateFolder(existing: stateFolder())), ledger = SaveLedger(state: state, legacyFolder: work.path + "/none")
        let one = "{\"checkpoint\":\"one\"}", two = "{\"checkpoint\":\"two\"}"
        try ledger.append([one])
        try ledger.append([one])
        XCTAssertEqual(text(try stateFolder(), SaveLedger.name), one + "\n")
        try write(one + "\n" + two.prefix(9), try stateFolder(), SaveLedger.name)
        try ledger.append([two])
        XCTAssertEqual(text(try stateFolder(), SaveLedger.name), one + "\n" + two + "\n")
        try write(one + "\nother", try stateFolder(), SaveLedger.name)
        try ledger.append([two])
        XCTAssertEqual(text(try stateFolder(), SaveLedger.name), one + "\nother\n" + two + "\n")
    }
}
