#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBook
import Synchronization
import XCTest

/// What the document promises AppKit, other programs and the user about edits that are not on the disk yet (docs/development/document-save-contract.md). Whether something is safe is asked of
/// the session's `BookDurability` and of the disk, never of AppKit.
@MainActor
final class DocumentSaveContractAppTests: DocumentAppTestCase {
    // MARK: Saving

    func testAFailedSaveIsAnsweredWithItsReasonAndTheRetryIsOnTheDisk() async throws {
        let folder = try starterBook(), inode = try number(of: folder), (document, book) = try await open(folder), opened = await durability(document)
        XCTAssertEqual(opened.durable, opened.current)
        try lock(folder)
        try await append("kept for the retry", document)
        let refused = await answer(document)
        guard case .notWritable? = refused as? BookError else { return XCTFail(String(describing: refused)) }
        try await failing(document)
        let failed = await durability(document)
        XCTAssertEqual(failed.durable, opened.current, "The disk has what was opened")
        XCTAssertNotEqual(failed.current, opened.current)
        XCTAssertEqual([failed.hasUnsavedEdits, failed.problem == document.problem], [true, true])
        XCTAssertTrue(book.statusText.contains("not saved"), book.statusText)
        // None of these says anything about the disk.
        XCTAssertEqual([document.isDocumentEdited, document.hasUnautosavedChanges], [false, false])
        let autosaved: (any Error)? = await withCheckedContinuation { done in document.autosave(withImplicitCancellability: false) { done.resume(returning: $0) } }
        XCTAssertNil(autosaved)
        let still = await durability(document)
        XCTAssertEqual(still, failed)
        XCTAssertEqual(try title(folder), "Along the coast")

        try lock(folder, false)
        let retried = await answer(document)
        XCTAssertNil(retried)
        // The answer comes when the disk has the edit, not when the window has heard of it.
        XCTAssertEqual(try title(folder), "Along the coast kept for the retry")
        let recovered = await durability(document)
        XCTAssertEqual([recovered.durable, recovered.current], [failed.current, failed.current])
        XCTAssertEqual([recovered.hasUnsavedEdits, recovered.problem == nil, recovered.pending.isEmpty], [false, true, true])
        try await saved(document)
        XCTAssertFalse(book.statusText.contains("not saved"), book.statusText)

        try await close(document)
        let next = try await open(folder)
        XCTAssertEqual([next.document.title, next.book.bookWindow.isDocumentEdited.description], ["Along the coast kept for the retry", "false"])
        XCTAssertEqual(try number(of: folder), inode, "The folder is the one it was")
    }

    func testATextThatCannotBeSavedIsNotAnsweredAsSaved() async throws {
        let folder = try starterBook { project in project["texts"] = (project["texts"] as? [String: Any] ?? [:]).merging(["day": "texts/Day.md"]) { $1 } }
        let file = folder.appendingPathComponent("texts/Day.md")
        try Data("We left early.\n".utf8).write(to: file)
        let (document, book) = try await open(folder)
        book.textEditors.edit("day")
        try await wait(for: "the window of the text") { book.textEditors.windows["day"] != nil }
        let editor = try XCTUnwrap(book.textEditors.windows["day"])
        // Typed and changed outside in the same moment: only the user can say which one is meant.
        editor.textView.insertText("Then it rained.", replacementRange: NSRange(location: (editor.textView.string as NSString).length, length: 0))
        try Data("Written outside.\n".utf8).write(to: file)
        try await wait(for: "the conflict in its window") { editor.model.status == .conflict }
        try await append("beside the text", document)
        let problem = await answer(document)
        XCTAssertTrue(problem?.localizedDescription.contains("Day.md") == true, String(describing: problem))
        XCTAssertEqual(try title(folder), "Along the coast beside the text", "The rest is saved all the same")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Written outside.\n")

        await editor.model.resolve(keepingTyped: true, seen: "Written outside.\n")
        let settled = await answer(document)
        XCTAssertNil(settled)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "We left early.\nThen it rained.")
    }

    // MARK: Moving

    func testAnEditThatCannotBeSavedGoesWithTheFolderThatAnotherProgramMoves() async throws {
        let place = try starterBook("Alpha"), inode = try number(of: place), (document, _) = try await open(place), session = document.session
        let moved = folder.appendingPathComponent("Moved.imageflow")
        try lock(place)
        try await append("pending while it moved", document)
        try await failing(document)
        let before = await durability(document)
        try rename(place, moved)
        try await wait(for: "the document follows") { await session.current.snapshot.folder.path == moved.path && document.fileURL?.path == moved.path }
        let after = await durability(document)
        XCTAssertEqual([after.current, after.durable], [before.current, before.durable], "The move neither saves nor drops anything")
        XCTAssertTrue(after.hasUnsavedEdits)
        XCTAssertEqual(document.book?.bookWindow.isDocumentEdited, true)
        XCTAssertEqual(try title(moved), "Along the coast")

        try lock(moved, false)
        let problem = await answer(document)
        XCTAssertNil(problem)
        try await saved(document)
        XCTAssertEqual(try title(moved), "Along the coast pending while it moved")
        XCTAssertFalse(FileManager.default.fileExists(atPath: place.path), "Nothing is written at the old place")
        XCTAssertEqual(try number(of: moved), inode)
        try await close(document)
        let next = try await open(moved)
        XCTAssertEqual(next.document.title, "Along the coast pending while it moved")
    }

    func testAMoveBetweenAnEditAndItsSaveLosesNothing() async throws {
        let place = try starterBook("Alpha"), inode = try number(of: place), (document, _) = try await open(place)
        var at = place
        for number in 1...4 {
            let next = folder.appendingPathComponent("Place \(number).imageflow")
            try await append("\(number)", document)
            try rename(at, next)
            at = next
        }
        try await wait(for: "the document follows") { document.fileURL?.path == at.path }
        let problem = await answer(document)
        XCTAssertNil(problem)
        try await saved(document)
        XCTAssertEqual(try title(at), "Along the coast 1 2 3 4")
        XCTAssertEqual(try number(of: at), inode)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".imageflow") }, [at.lastPathComponent])
    }

    // MARK: While a save waits for the page

    /// A save asks the page first, which may take its time. What AppKit does with the folder meanwhile may not stop the app (#900).
    func testARenameWhileASaveWaitsForThePage() async throws {
        let place = try starterBook("Alpha"), inode = try number(of: place), (document, book) = try await open(place), next = folder.appendingPathComponent("Beta.imageflow")
        try await wait(for: "the page", within: 60) { book.editorBridge.page?.isConnected == true && book.pending == nil && book.active == book.requested && book.browser?.alphaValue == 1 }
        try await append("renamed", document)
        try await holdPage(book)
        let watch = MainThreadWatch(), steps = Steps()
        defer { watch.stop() }
        document.save(to: place, ofType: document.fileType!, for: .saveOperation) { steps.saved = .some($0) }
        // The save has begun and asks the page.
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(steps.saved, "The page has answered already, so this shows nothing")
        document.move(to: next) { steps.moved = .some($0) }
        try await wait(for: "both are done") { steps.saved != nil && steps.moved != nil }
        XCTAssertNil(steps.saved ?? nil)
        XCTAssertNil(steps.moved ?? nil)
        XCTAssertLessThan(watch.longest, 1, "The app stood still")
        try await wait(for: "the document follows") { document.fileURL?.path == next.path }
        try await append("and edited", document)
        let problem = await answer(document)
        XCTAssertNil(problem)
        XCTAssertEqual(try title(next), "Along the coast renamed and edited")
        XCTAssertEqual(try number(of: next), inode)
        XCTAssertFalse(FileManager.default.fileExists(atPath: place.path))
    }

    func testAnotherProgramMovesTheBookWhileASaveWaitsForThePage() async throws {
        let place = try starterBook("Alpha"), (document, book) = try await open(place), next = folder.appendingPathComponent("Beta.imageflow")
        try await wait(for: "the page", within: 60) { book.editorBridge.page?.isConnected == true && book.pending == nil && book.active == book.requested && book.browser?.alphaValue == 1 }
        try await append("moved", document)
        try await holdPage(book)
        let watch = MainThreadWatch(), steps = Steps()
        defer { watch.stop() }
        document.save(to: place, ofType: document.fileType!, for: .saveOperation) { steps.saved = .some($0) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(steps.saved, "The page has answered already, so this shows nothing")
        let problem = await Task.detached { () -> NSError? in
            var problem: NSError?, failed: NSError?
            let coordinator = NSFileCoordinator()
            coordinator.coordinate(writingItemAt: place, options: .forMoving, writingItemAt: next, options: .forReplacing, error: &problem) {
                do {
                    try FileManager.default.moveItem(at: $0, to: $1)
                    coordinator.item(at: $0, didMoveTo: $1)
                } catch { failed = error as NSError }
            }
            return problem ?? failed
        }.value
        XCTAssertNil(problem)
        try await wait(for: "the save is answered and the document follows") { steps.saved != nil && document.fileURL?.path == next.path }
        XCTAssertLessThan(watch.longest, 1, "The app stood still")
        let after = await answer(document)
        XCTAssertNil(after)
        XCTAssertEqual(try title(next), "Along the coast moved")
    }

    func testAWindowIsClosedWhileASaveWaitsForThePage() async throws {
        let place = try starterBook("Alpha"), (document, book) = try await open(place)
        try await wait(for: "the page", within: 60) { book.editorBridge.page?.isConnected == true && book.pending == nil && book.active == book.requested && book.browser?.alphaValue == 1 }
        try await append("closed", document)
        try await holdPage(book)
        let watch = MainThreadWatch(), steps = Steps()
        defer { watch.stop() }
        document.save(to: place, ofType: document.fileType!, for: .saveOperation) { steps.saved = .some($0) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(steps.saved, "The page has answered already, so this shows nothing")
        try await close(document)
        try await wait(for: "the save is answered") { steps.saved != nil }
        XCTAssertLessThan(watch.longest, 1, "The app stood still")
        XCTAssertEqual(try title(place), "Along the coast closed")
    }

    // MARK: Other programs

    func testAConflictIsNeverWrittenOverAndCanBeSettled() async throws {
        let folder = try starterBook(), inode = try number(of: folder), (document, book) = try await open(folder), window = book.bookWindow
        try await append("mine", document)
        try writeTitle("Theirs", folder)
        try await press("Decide Later", window)
        try await wait(for: "it is put off") { document.versionQuestion == nil }
        let conflict = await durability(document)
        XCTAssertEqual(conflict.problem, .unresolvedConflict(["photos.json", "project.json"]))
        XCTAssertEqual([conflict.hasUnsavedEdits, conflict.durable == nil], [true, true], "No revision of the session is on the disk")
        let refused = await answer(document)
        XCTAssertEqual(refused as? BookError, conflict.problem)
        XCTAssertEqual(try title(folder), "Theirs")

        // Closing asks, and a Cancel leaves both versions and the choice between them.
        window.performClose(nil)
        try await press("Cancel", window)
        try await wait(for: "the book goes on") { document.closing == nil && document.takesInput }
        let after = await durability(document)
        XCTAssertEqual(after, conflict)
        XCTAssertEqual([try title(folder), document.title], ["Theirs", "Along the coast mine"])
        document.askForVersion()
        try await press("Keep My Version", window)
        try await saved(document)
        let settled = await durability(document)
        XCTAssertEqual([settled.durable, settled.problem == nil ? settled.current : nil], [settled.current, settled.current])
        try await close(document)
        let next = try await open(folder)
        XCTAssertEqual(next.document.title, "Along the coast mine")
        XCTAssertEqual(try number(of: folder), inode)
    }

    func testAReaderThatCoordinatesHasEveryEditBeforeItOrIsRefused() async throws {
        let folder = try starterBook(), (document, _) = try await open(folder)
        // One read after the other, while the session saves by itself.
        for number in 1...5 {
            try await append("\(number)", document)
            let read = await read(folder)
            XCTAssertNil(read.problem)
            XCTAssertTrue(read.title?.hasSuffix("\(number)") == true, String(describing: read.title))
        }
        try await saved(document)
        try lock(folder)
        try await append("not on the disk", document)
        try await failing(document)
        let refused = await read(folder)
        XCTAssertNil(refused.title, "An old version is not passed off as what is shown")
        XCTAssertNotNil(refused.problem)
        try lock(folder, false)
        let again = await read(folder)
        XCTAssertEqual([again.title, again.problem?.localizedDescription], ["Along the coast 1 2 3 4 5 not on the disk", nil])
        try await saved(document)
    }

    func testABookThatNeedsNoSaveDoesNotStandInTheWayOfAReader() async throws {
        let folder = try starterBook()
        try lock(folder)
        // It never takes an edit, which `open` waits for.
        let opened = await request(folder), document = try XCTUnwrap(opened.document)
        XCTAssertTrue(document.session.isReadOnly)
        XCTAssertFalse(try menus(document.book?.bookWindow).offers("Book", "Template", "Rebuild Template Dependencies"))
        let read = await read(folder)
        XCTAssertEqual([read.title, read.problem?.localizedDescription], ["Along the coast", nil], "Open for reading only")
        try await close(document)
        try lock(folder, false)

        // Until the app has quit, a document whose session is closed is still asked by the system.
        let ended = try await open(folder).document
        try await append("saved by closing", ended)
        try await close(ended)
        let problem: (any Error)? = await withCheckedContinuation { done in ended.savePresentedItemChanges { done.resume(returning: $0) } }
        XCTAssertNil(problem)
        XCTAssertEqual(try title(folder), "Along the coast saved by closing")
    }

    // MARK: Closing and quitting

    func testCancellingACloseKeepsTheSessionItsEditsAndItsUndo() async throws {
        let folder = try starterBook(), inode = try number(of: folder), (document, book) = try await open(folder), window = book.bookWindow, session = document.session
        try lock(folder)
        try await append("first", document)
        try await append("second", document)
        try await failing(document)
        let before = await durability(document)
        window.performClose(nil)
        try await wait(for: "the question") { window.attachedSheet != nil }
        XCTAssertEqual(buttons(window).map(\.title).sorted(), ["Cancel", "Don’t Save", "Save a Copy…", "Try Again"])
        try await press("Cancel", window)
        try await wait(for: "the book goes on") { document.closing == nil && document.takesInput }
        XCTAssertTrue(controller.books.contains { $0 === document })
        XCTAssertTrue(document.session === session)
        let after = await durability(document)
        XCTAssertEqual([after.current, after.durable], [before.current, before.durable])
        XCTAssertEqual([after.hasUnsavedEdits, window.isVisible, window.isDocumentEdited, book.statusText.contains("not saved")], [true, true, true, true])
        document.undo()
        try await wait(for: "Undo goes on") { document.title == "Along the coast first" }
        document.redo()
        try await wait(for: "Redo, too") { document.title == "Along the coast first second" }
        try lock(folder, false)
        try await close(document)
        let next = try await open(folder)
        XCTAssertEqual(next.document.title, "Along the coast first second")
        XCTAssertEqual(try number(of: folder), inode)
    }

    /// AppKit can close a document without asking. Its session then goes on without a window until its edits are safe.
    func testEditsOutliveADocumentThatIsClosedUnasked() async throws {
        let folder = try starterBook(), (document, _) = try await open(folder), session = document.session
        try lock(folder)
        try await append("without a window", document)
        try await failing(document)
        document.close()
        XCTAssertFalse(controller.books.contains { $0 === document })
        // The session has refused to close.
        try await wait(for: "the session takes edits") { await session.takesEdits() }
        let next = try await open(folder)
        XCTAssertFalse(next.document === document)
        XCTAssertTrue(next.document.session === session)
        XCTAssertEqual(next.document.title, "Along the coast without a window")
        XCTAssertTrue(next.book.bookWindow.isDocumentEdited, "The new window has the dot")
        XCTAssertTrue(next.book.statusText.contains("not saved"), next.book.statusText)
        try lock(folder, false)
        try await save(next.document)
        try await saved(next.document)
        XCTAssertEqual(try title(folder), "Along the coast without a window")
    }

    func testCancellingAQuitClosesOnlyTheBooksThatHadEnded() async throws {
        let alpha = try starterBook("Alpha"), beta = try starterBook("Beta"), first = try await open(alpha), second = try await open(beta), window = second.book.bookWindow
        try lock(beta)
        try await append("keeps the app open", second.document)
        try await failing(second.document)
        let before = await durability(second.document), quits = Task { await controller.quit() }
        try await wait(for: "the question") { window.attachedSheet != nil }
        // As when the last step of quitting finds one book unsafe and the others are closed by then.
        let end = await first.document.session.close()
        XCTAssertEqual(end, .closed)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(controller.books.contains { $0 === first.document }, "macOS has yet to keep what its window shows")
        XCTAssertTrue(first.book.bookWindow.isVisible)
        let read = await read(alpha)
        XCTAssertNil(read.problem, "It is still asked by the system, and has nothing to save")
        try await press("Cancel", window)
        let isQuit = await quits.value
        XCTAssertFalse(isQuit)
        try await gone(first.document)
        XCTAssertEqual(controller.books.count, 1)
        let after = await durability(second.document)
        XCTAssertEqual([after.current, after.durable], [before.current, before.durable])
        XCTAssertEqual([after.hasUnsavedEdits, second.document.takesInput, window.isDocumentEdited], [true, true, true])
        try lock(beta, false)
        try await save(second.document)
        XCTAssertEqual(try title(beta), "Along the coast keeps the app open")
    }

    // MARK: -

    private func durability(_ document: BookDocument) async -> BookDurability { await document.session.current.durability }
    /// What ⌘S is answered.
    private func answer(_ document: BookDocument) async -> (any Error)? {
        await withCheckedContinuation { done in document.save(to: document.fileURL!, ofType: document.fileType!, for: .saveOperation) { done.resume(returning: $0) } }
    }
    /// Which folder it is, whatever it is called.
    private func number(of folder: URL) throws -> Int { try XCTUnwrap(FileManager.default.attributesOfItem(atPath: folder.path)[.systemFileNumber] as? Int) }
    private func writeTitle(_ title: String, _ folder: URL) throws {
        var other = try project(of: folder)
        other["title"] = title
        try write(other, folder)
    }
    /// Without coordination, as `mv` does.
    private func rename(_ place: URL, _ other: URL) throws { guard Darwin.rename(place.path, other.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) } }
    /// As a program that coordinates does.
    private func read(_ folder: URL) async -> (title: String?, problem: (any Error)?) {
        await Task.detached {
            var problem: NSError?, title: String?
            NSFileCoordinator().coordinate(readingItemAt: folder, options: [], error: &problem) {
                let project = (try? Data(contentsOf: $0.appendingPathComponent("project.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                title = project?["title"] as? String
            }
            return (title, problem)
        }.value
    }
}

/// What has been answered so far.
@MainActor
private final class Steps {
    var saved: (any Error)??
    var moved: (any Error)??
}

/// Measures how long the main thread answers nothing. One that waits for itself never does again, and the test could not fail: after 20 seconds this ends the app instead, which names the test.
private final class MainThreadWatch: Sendable {
    private let state = Mutex((longest: 0.0, isOver: false))
    var longest: Double { state.withLock { $0.longest } }

    init() {
        Thread.detachNewThread { [self] in
            while !state.withLock({ $0.isOver }) {
                let start = ProcessInfo.processInfo.systemUptime, answer = DispatchSemaphore(value: 0)
                CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { answer.signal() }
                CFRunLoopWakeUp(CFRunLoopGetMain())
                if answer.wait(timeout: .now() + 20) == .timedOut { fatalError("The main thread has waited for 20 seconds") }
                let took = ProcessInfo.processInfo.systemUptime - start
                state.withLock { $0.longest = max($0.longest, took) }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }
    func stop() { state.withLock { $0.isOver = true } }
}
#endif
