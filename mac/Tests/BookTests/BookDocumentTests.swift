import ImageFlowConcurrency
import XCTest
@testable import ImageFlowBook

/// What an `NSDocument` on top of the store needs of it.
final class BookDocumentTests: BookTestCase {
    /// Does what `NSDocument` does when another program is about to read or write the book: it saves first.
    private final class Document: NSObject, NSFilePresenter, @unchecked Sendable {
        let presentedItemURL: URL?
        let presentedItemOperationQueue = OperationQueue()
        let session: BookSession
        let asked = Box(0)
        let told = Box(0)
        init(_ url: URL, _ session: BookSession) { (presentedItemURL, self.session) = (url, session) }

        func savePresentedItemChanges(completionHandler: @escaping @Sendable (Error?) -> Void) {
            asked.value += 1
            Task { do { try await session.save(); completionHandler(nil) } catch { completionHandler(error) } }
        }
        func presentedItemDidChange() { told.value += 1 }
        func presentedSubitemDidChange(at url: URL) { told.value += 1 }
    }

    func testTheDocumentDoesNotStandInTheWayOfASave() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        let document = Document(folder, session)
        NSFileCoordinator.addFilePresenter(document)
        defer { NSFileCoordinator.removeFilePresenter(document) }
        await session.setPresenter(BookPresenter(document))
        try await edit(session, ["project.json": Self.project("Saved"), "photos.json": "{}"])
        // Were the document asked, it would wait for this save, and this save for it. The store gives up after 30 s, which fails this too.
        try await session.save()
        XCTAssertEqual(document.asked.value, 0)

        // Another program that coordinates finds the unsaved edits saved.
        try await edit(session, ["project.json": Self.project("For the reader")])
        let read = try await offMain {
            var problem: NSError?
            var text = ""
            NSFileCoordinator().coordinate(readingItemAt: folder, options: [], error: &problem) {
                text = (try? String(contentsOf: $0.appendingPathComponent("project.json"), encoding: .utf8)) ?? ""
            }
            if let problem { throw problem }
            return text
        }
        XCTAssertEqual(read, Self.project("For the reader"))
        XCTAssertEqual(document.asked.value, 1)
        await session.close()
    }

    /// Rename in the title bar moves the folder; the document tells the session, which need not wait for the system.
    func testARenameWhileOpenKeepsLockStateAndEdits() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        try await edit(session, ["project.json": Self.project("Unsaved")])
        let revision = await session.current.snapshot.revision
        let renamed = work.appendingPathComponent("Renamed.imageflow", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: renamed)
        try await session.moved(to: renamed)
        var state = await session.current
        XCTAssertEqual(state.snapshot.folder.path, renamed.path)
        XCTAssertEqual(state.snapshot.revision, revision)
        XCTAssertTrue(state.hasUnsavedEdits)
        XCTAssertEqual(try home()?.path, renamed.path)
        await assertThrows(.alreadyOpen) { try await self.open(renamed) }
        await assertThrows(.stillThere(renamed)) { try await session.moved(to: self.work) }
        _ = try await session.undo()
        state = await session.current
        XCTAssertFalse(state.hasUnsavedEdits)
        _ = try await session.redo()
        try await session.save()
        XCTAssertEqual(text(renamed, "project.json"), Self.project("Unsaved"))
        await session.close()
    }

    /// To another disk the folder is copied and deleted, so it is another one.
    func testAMoveToAnotherDiskWhileOpenKeepsLockStateAndEdits() async throws {
        let folder = try makeBook()
        let id = Self.id
        let session = try await open(folder)
        try await edit(session, ["texts/intro.md": "Unsaved"])
        let moved = work.appendingPathComponent("Other disk.imageflow", isDirectory: true)
        try FileManager.default.copyItem(at: folder, to: moved)
        await assertThrows(.stillThere(folder)) { try await session.moved(to: moved) }
        try FileManager.default.removeItem(at: folder)
        await session.checkOutside()
        await assertThrows(.missing) { try await session.save() }

        try write(Self.project("Another"), moved, "project.json")
        await assertThrows(.changedOutside(["project.json"])) { try await session.moved(to: moved, confirmed: true) }
        // Not yet copied whole.
        try write(Self.project("Before"), moved, "project.json")
        try write("not really", moved, "photos/one.jpg")
        await assertThrows(.changedOutside(["photos/one.jpg"])) { try await session.moved(to: moved, confirmed: true) }
        try write("not really a photo", moved, "photos/one.jpg")
        try write(Self.project("Before"), moved, "project.json")
        if try !findsFolders() { await assertThrows(.mayReturn(folder)) { try await session.moved(to: moved) } }
        try await session.moved(to: moved, confirmed: try !findsFolders())
        let place = try await event(session) { if case .moved(let url) = $0 { return url } else { return nil } }
        XCTAssertEqual(place.path, moved.path)
        await assertThrows(.alreadyOpen) { try await self.open(moved) }
        let state = await session.current
        XCTAssertTrue(state.hasUnsavedEdits)
        XCTAssertEqual(state.history.undo, "Edit")
        try await session.save()
        XCTAssertEqual(text(moved, "texts/intro.md"), "Unsaved")
        // The new place is watched.
        try write("Theirs", moved, "texts/old.md")
        _ = try await event(session) { if case .reloaded(_, ["texts/old.md"]) = $0 { return true } else { return nil } }
        await session.close()

        let again = try await open(moved)
        XCTAssertEqual(again.openNotices, [])
        let place2 = await again.stateFolder
        XCTAssertEqual(place2, BookClaim.url(id, locations))
        await again.close()
    }

    func testACopyHoldsUnsavedEditsAndIsAnotherBook() async throws {
        let folder = try makeBook()
        let id = Self.id
        for name in ["template/node_modules/x", ".git"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let before = try contents(folder)
        let session = try await open(folder)
        let state = try stateFolder()
        try write("{\"photo:one\":{\"path\":\"/x\"}}", state, "approvals.json")
        try FileManager.default.createDirectory(at: state.appendingPathComponent("sync"), withIntermediateDirectories: true)
        try write("{\"version\":1}", state, "sync/sync.json")
        try await edit(session, ["project.json": Self.project("Unsaved"), "texts/old.md": nil, "texts/new.md": "New"])

        let copy = work.appendingPathComponent("Copy.imageflow", isDirectory: true)
        try await session.copy(to: copy)
        XCTAssertEqual(try contents(folder), before)
        let error = await self.error { try await session.copy(to: copy) }
        XCTAssertNil(error, "a file error, not one of the book")
        await assertThrows(.invalidChange("A book cannot be copied into itself.")) { try await session.copy(to: folder.appendingPathComponent("Copy.imageflow")) }

        // Another book that is opened first does not remove the state that waits for the copy.
        let other = try makeBook("Other.imageflow")
        try await open(other).close()
        let opened = try await open(copy)
        XCTAssertEqual(opened.openNotices, [])
        let documents = await opened.current.snapshot.documents
        let given = try XCTUnwrap(BookFormat.id(of: documents["project.json"]))
        XCTAssertNotEqual(given, id)
        XCTAssertEqual(documents, ["project.json": Data(Self.project("Unsaved", id: given).utf8), "photos.json": Data(Self.photos.utf8),
                                   "texts/intro.md": Data("Hello\n".utf8), "texts/new.md": Data("New".utf8)])
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: copy.path).filter { $0.contains("node_modules") || $0.hasPrefix(".") }, [])
        XCTAssertEqual(text(try stateFolder(given), "approvals.json"), "{\"photo:one\":{\"path\":\"/x\"}}")
        XCTAssertNil(text(try stateFolder(given), "sync/sync.json"))
        await opened.close()
        await session.close()
    }

    func testRevert() async throws {
        let folder = try makeBook()
        let replays = Box<[BookStep.Direction]>([])
        let session = try await open(folder, rules: TestRules(replayed: { replays.value.append($0) }))
        let nothing = try await session.revert(to: .saved)
        XCTAssertNil(nothing)
        try await edit(session, ["project.json": Self.project("Saved")])
        try await session.save()
        try await edit(session, ["project.json": Self.project("Unsaved"), "texts/new.md": "New"])
        let saved = try await session.revert(to: .saved)
        XCTAssertEqual(saved?.snapshot.project, Data(Self.project("Saved").utf8))
        XCTAssertNil(saved?.snapshot.documents["texts/new.md"])
        var state = await session.current
        XCTAssertFalse(state.hasUnsavedEdits)
        XCTAssertEqual(state.history.undo, "Revert to Saved")
        XCTAssertEqual(replays.value, [])

        let opened = try await session.revert(to: .opened)
        XCTAssertEqual(opened?.snapshot.project, Data(Self.project("Before").utf8))
        XCTAssertEqual(replays.value, [.undo], "the rules say what stays")
        _ = try await session.undo()
        _ = try await session.undo()
        state = await session.current
        XCTAssertEqual(state.snapshot.project, Data(Self.project("Unsaved").utf8))
        XCTAssertEqual(state.snapshot.documents["texts/new.md"], Data("New".utf8))
        await session.close()
    }
}
