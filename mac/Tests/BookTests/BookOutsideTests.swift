import ImageFlowConcurrency
import XCTest
@testable import ImageFlowBook

/// Changes made to an open book by other programs. Most tests ask the session to look; two wait for the system to tell it.
final class BookOutsideTests: BookTestCase {
    /// A file, in one step. `write` has one with another name beside it for an instant, which a look can find.
    private func add(_ text: String, _ folder: URL, _ path: String) throws {
        try write(text, work, "new")
        XCTAssertEqual(rename(work.path + "/new", folder.path + "/" + path), 0)
    }

    func testAChangeWithoutUnsavedEditsReloads() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        let before = await session.current.snapshot.revision
        try write(Self.project("Theirs"), folder, "project.json")
        let paths = try await event(session) { if case .reloaded(_, let paths) = $0 { return paths } else { return nil } }
        XCTAssertEqual(paths, ["project.json"])
        let state = await session.current
        XCTAssertEqual(state.snapshot.project, Data(Self.project("Theirs").utf8))
        XCTAssertNotEqual(state.snapshot.revision, before)
        XCTAssertFalse(state.hasUnsavedEdits)
        await assertThrows(.staleRevision) { try await session.apply(self.command([:]), basedOn: before) }

        // Files that stay on disk are noticed too, and what is no part of the book is not.
        try add("export default 1;\n", folder, "template/index.tsx")
        try write("x", folder, "assets-meta.json")
        try write("x", folder, "texts/._intro.md")
        let template = try await event(session) { if case .reloaded(_, let paths) = $0 { return paths } else { return nil } }
        XCTAssertEqual(template, ["template/index.tsx"])
        await session.close()
    }

    /// A host that watches by file coordination, as an iPad app would: the session itself watches nothing, and hears only what it is told.
    private final class Host: NSObject, NSFilePresenter, @unchecked Sendable {
        let presentedItemURL: URL?
        let presentedItemOperationQueue = OperationQueue()
        private let session: BookSession
        init(_ folder: URL, _ session: BookSession) { (presentedItemURL, self.session) = (folder, session) }
        func presentedItemDidChange() { report() }
        func presentedSubitemDidChange(at url: URL) { report() }
        private func report() { Task { [session] in await session.checkOutside() } }
    }

    func testAHostReportsChangesWhereTheSessionWatchesNothing() async throws {
        let folder = try makeBook(), session = try await open(folder, outsideChanges: .reportedByHost), before = await session.current.snapshot
        // Longer than the system takes to tell a session that watches.
        try write(Self.project("Untold"), folder, "project.json")
        try await Task.sleep(for: .seconds(1))
        var state = await session.current
        XCTAssertEqual(state.snapshot.revision, before.revision, "the session watches the folder by itself")

        // What changed before the host listened is found by the look that begins it.
        let host = Host(folder, session)
        NSFileCoordinator.addFilePresenter(host)
        defer { NSFileCoordinator.removeFilePresenter(host) }
        await session.setPresenter(BookPresenter(host))
        await session.checkOutside()
        let first = try await event(session) { if case .reloaded(_, let paths) = $0 { return paths } else { return nil } }
        XCTAssertEqual(first, ["project.json"])

        // From here on nobody asks the session to look but the host.
        let theirs = Data(Self.project("Theirs").utf8)
        try await offMain {
            var problem: NSError?, failure: Error?
            NSFileCoordinator().coordinate(writingItemAt: folder.appendingPathComponent("project.json"), options: .forReplacing, error: &problem) { url in
                do { try theirs.write(to: url, options: .atomic) } catch { failure = error }
            }
            if let problem = problem ?? failure { throw problem }
        }
        let second = try await event(session) { if case .reloaded(_, let paths) = $0 { return paths } else { return nil } }
        XCTAssertEqual(second, ["project.json"])
        state = await session.current
        XCTAssertEqual(state.snapshot.project, theirs)
        await session.close()
    }

    func testOwnSavesAreNoOutsideChange() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        for number in 1...5 {
            try await edit(session, ["project.json": Self.project("\(number)"), "photos.json": "{ \"\(number)\": {} }", "texts/\(number).md": "x"])
            try await session.save()
        }
        let revision = await session.current.snapshot.revision
        await session.checkOutside()
        var state = await session.current
        XCTAssertEqual(state.snapshot.revision, revision)
        XCTAssertEqual(state.history.undo, "Edit")
        // The system reports in order: when it has told of this change, it has told of the saves before.
        try add("x", folder, "template/last.txt")
        let first = try await event(session) { $0 }
        state = await session.current
        XCTAssertEqual(first, .reloaded(state.snapshot.revision, paths: ["template/last.txt"]))
        XCTAssertEqual(state.history.undo, "Edit")
        await session.close()
        for await event in events(session) { XCTFail("\(event)") }
    }

    func testAChangeOfAFileWithUnsavedEditsIsAConflict() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        for side in [BookSession.Side.mine, .outside] {
            let (mine, theirs) = (Self.project("Mine \(side)"), Self.project("Theirs \(side)"))
            try await edit(session, ["project.json": mine])
            try write(theirs, folder, "project.json")
            let change = try await event(session) { if case .conflict(let change) = $0 { return change } else { return nil } }
            XCTAssertEqual(change.paths, ["photos.json", "project.json"])
            XCTAssertNil(change.problem)
            await session.checkOutside()
            var state = await session.current
            XCTAssertEqual(state.outsideChange, change, "looking again made another conflict")
            XCTAssertEqual(state.snapshot.project, Data(mine.utf8))
            await assertThrows(.unresolvedConflict(change.paths)) { try await session.save() }
            XCTAssertEqual(text(folder, "project.json"), theirs)

            _ = try await session.resolve(change.id, keeping: side)
            await assertThrows(.staleRevision) { try await session.resolve(change.id, keeping: side) }
            try await session.save()
            XCTAssertEqual(text(folder, "project.json"), side == .mine ? mine : theirs)
            guard side == .outside else { continue }
            // Nothing the user did is lost: Undo brings the unsaved edit back, and the steps before it.
            _ = try await session.undo()
            state = await session.current
            XCTAssertEqual(state.snapshot.project, Data(mine.utf8))
            _ = try await session.undo()
            try await session.save()
            XCTAssertEqual(text(folder, "project.json"), Self.project("Mine mine"))
        }
        await session.close()
    }

    /// The other program writes once more while the user is asked: their answer is about a version that is gone, so they are asked again, and only what was done is said.
    func testAnAnswerToAnOutdatedQuestionIsAskedForAgain() async throws {
        for side in [BookSession.Side.mine, .outside] {
            let folder = try makeBook("\(side).imageflow"), session = try await open(folder), asked = Box<[OutsideChange]>([])
            try await edit(session, ["project.json": Self.project("Mine"), "texts/intro.md": "Mine"])
            try write(Self.project("Theirs"), folder, "project.json")
            await session.checkOutside()
            let kept = try await session.settleOutsideChange { change in
                asked.value.append(change)
                if asked.value.count == 1 {
                    try? Data("Theirs".utf8).write(to: folder.appendingPathComponent("texts/intro.md"), options: .atomic)
                    await session.checkOutside()
                }
                return side
            }
            XCTAssertEqual(kept, side)
            XCTAssertEqual(asked.value.map(\.paths), [["photos.json", "project.json"], ["photos.json", "project.json", "texts/intro.md"]])
            let left = await session.current.outsideChange
            XCTAssertNil(left)
            try await session.save()
            XCTAssertEqual(text(folder, "texts/intro.md"), side == .mine ? "Mine" : "Theirs")

            // No answer leaves both, and nothing to decide is no question.
            try await edit(session, ["project.json": Self.project("Mine again")])
            try write(Self.project("Theirs again"), folder, "project.json")
            await session.checkOutside()
            var none = try await session.settleOutsideChange { _ in nil }
            XCTAssertNil(none)
            let still = await session.current.outsideChange
            _ = try await session.resolve(try XCTUnwrap(still).id, keeping: .mine)
            none = try await session.settleOutsideChange { _ in XCTFail("asked"); return .mine }
            XCTAssertNil(none)
            await session.close()
        }
    }

    func testAChangeOfOtherFilesIsTakenInBesideUnsavedEdits() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        try await edit(session, ["project.json": Self.project("Mine")])
        try write("Theirs", folder, "texts/intro.md")
        try write("export default 1;\n", folder, "template/index.tsx")
        await session.checkOutside()
        var state = await session.current
        XCTAssertNil(state.outsideChange)
        XCTAssertTrue(state.hasUnsavedEdits)
        XCTAssertEqual(state.history.undo, "Edit")
        XCTAssertEqual(state.snapshot.documents["texts/intro.md"], Data("Theirs".utf8))
        try await session.save()
        XCTAssertEqual(text(folder, "project.json"), Self.project("Mine"))
        XCTAssertEqual(text(folder, "texts/intro.md"), "Theirs")
        _ = try await session.undo()
        state = await session.current
        XCTAssertEqual(state.snapshot.project, Data(Self.project("Before").utf8))
        XCTAssertEqual(state.snapshot.documents["texts/intro.md"], Data("Theirs".utf8), "Undo took back another program's change")
        await session.close()
    }

    func testUndoForgetsOnlyStepsAnOutsideChangeReached() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        try await edit(session, ["texts/intro.md": "Mine"], label: "Text")
        try await edit(session, ["project.json": Self.project("Mine")], label: "Layout")
        try await session.save()
        try write("Theirs", folder, "texts/intro.md")
        await session.checkOutside()
        var history = await session.current.history
        XCTAssertEqual(history, BookHistoryState(undo: "Layout", redo: nil, shortened: true))
        _ = try await session.undo()
        history = await session.current.history
        XCTAssertEqual(history, BookHistoryState(undo: nil, redo: "Layout", shortened: true))
        try await session.save()
        try write(Self.project("Theirs"), folder, "project.json")
        await session.checkOutside()
        history = await session.current.history
        XCTAssertEqual(history, BookHistoryState(undo: nil, redo: nil, shortened: true))
        await session.close()
    }

    func testABookThatDoesNotLoadKeepsTheLastGoodOne() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        let good = await session.current.snapshot
        try write("{ \"schemaVersion\": 1, \"ti", folder, "project.json")
        await session.checkOutside()
        var state = await session.current
        let broken = try XCTUnwrap(state.outsideChange)
        let invalid = BookError.unreadable(file: "project.json", reason: "It contains invalid JSON.")
        XCTAssertEqual(broken.problem, invalid)
        XCTAssertEqual(state.snapshot.revision, good.revision)
        await assertThrows(invalid) { try await session.resolve(broken.id, keeping: .outside) }

        // It is whole again.
        try write(Self.project("Theirs"), folder, "project.json")
        await session.checkOutside()
        state = await session.current
        XCTAssertNil(state.outsideChange)
        XCTAssertEqual(state.snapshot.project, Data(Self.project("Theirs").utf8))

        // Or the last good version is written back, also when the file is gone or the rules refuse it.
        for damage in [Self.project("rules-refuse"), nil] {
            let project = folder.appendingPathComponent("project.json")
            if let damage { try write(damage, folder, "project.json") } else { try FileManager.default.removeItem(at: project) }
            await session.checkOutside()
            state = await session.current
            _ = try await session.resolve(try XCTUnwrap(state.outsideChange).id, keeping: .mine)
            try await session.save()
            XCTAssertEqual(text(folder, "project.json"), Self.project("Theirs"))
        }
        await session.close()
    }

    func testARenamedBookIsFollowedAndADeletedOneReported() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        let moved = work.appendingPathComponent("Renamed.imageflow", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: moved)
        let place = try await event(session) { if case .moved(let url) = $0 { return url } else { return nil } }
        XCTAssertEqual(place.path, moved.path)
        try await edit(session, ["project.json": Self.project("After")])
        try await session.save()
        XCTAssertEqual(text(moved, "project.json"), Self.project("After"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        // The new place is watched.
        try write("Theirs", moved, "texts/intro.md")
        _ = try await event(session) { if case .reloaded = $0 { return true } else { return nil } }

        // Another book at the old place is not taken for this one.
        let unsaved = Self.project("Unsaved")
        try await edit(session, ["project.json": unsaved])
        _ = try makeBook()
        try FileManager.default.removeItem(at: moved)
        _ = try await event(session) { $0 == .missing ? true : nil }
        await assertThrows(.missing) { try await session.save() }
        XCTAssertEqual(text(folder, "project.json"), Self.project("Before"))
        let project = await session.current.snapshot.project
        XCTAssertEqual(project, Data(unsaved.utf8))
        await session.close()
    }
}
