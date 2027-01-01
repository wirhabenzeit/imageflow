#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowAgentLink
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowAppSupport
import ImageFlowEditing
import ImageFlowLibrary
import ImageFlowOpenBook
import ImageFlowSync
import ImageFlowSyncSchedule
import ImageFlowSyncSetup
import ImageFlowUI
import XCTest

/// Sync through a folder, between this app and another Mac (mac/checks/sync.mjs): what arrives and what waits, conflicts in each of the ways of the sheet, Synced Books, and a storage that is away.
///
/// The app's books sync with an `AppSync` over settings of the test's own, as the app makes it at a launch. The other Mac is one in this process, with a copy of the book, state and a scheduler of its own.
@MainActor
final class SyncAppTests: AppTestCase {
    private var usual: DocumentSetup?, sync: AppSync!, templates: AppTemplates!
    private var laptop: OtherMac?, list: SyncedBooksWindow?, agents: AgentAccess?, link: AgentLink?

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        usual = try XCTUnwrap(controller.setup)
        launch()
    }
    override func tearDown() async throws {
        if let usual {
            await link?.close()
            agents?.stop()
            list?.close()
            UnsavedSheet.place = nil
            for book in controller.books.compactMap(\.book) { await dismissSheets(of: book.bookWindow) }
            for document in controller.books { try await close(document) }
            await sync.stop()
            await laptop?.end()
            controller.start(usual)
        }
        (usual, sync, templates, laptop, list, agents, link) = (nil, nil, nil, nil, nil, nil, nil)
        try await super.tearDown()
    }

    // MARK: Starting

    func testNothingSyncsBeforeAStorageIsChosen() async throws {
        let (document, book) = try await open(starterBook()), window = book.bookWindow
        XCTAssertNil(sync.place)
        XCTAssertNil(document.sync?.words)
        XCTAssertEqual(book.statusBar.syncTitle, "")
        XCTAssertEqual(try offered(window), [false, false, false])
        XCTAssertFalse(FileManager.default.fileExists(atPath: userData.appendingPathComponent("preferences.json").path))

        try await chooseFolder()
        XCTAssertEqual(try kept()["sync"] as? [String: String], ["kind": "folder", "path": shared.path])
        try await wait(for: "Start Syncing") { try offered(window) == [false, true, false] }
        XCTAssertEqual(book.statusBar.syncTitle, "")
        XCTAssertEqual(versions(), 0, "No book syncs by itself")
    }

    func testStartSyncingAsksToTrustTheBookAndSendsItWithItsCover() async throws {
        try await chooseFolder()
        let folder = try starterBook(), (document, book) = try await open(folder), window = book.bookWindow
        try await wait(for: "Start Syncing") { try offered(window)[1] }
        try menus(window).choose("File", "Sync", "Start Syncing")
        try await answer("Cancel", on: window)
        XCTAssertEqual(try offered(window), [false, true, false])
        XCTAssertEqual(versions(), 0)

        try await startSyncing(document)
        XCTAssertGreaterThanOrEqual(versions(), 1)
        XCTAssertEqual(try offered(window), [true, false, true])
        try await wait(for: "status bar shows In sync") { book.statusBar.syncTitle == "In sync" }
        try await listed([folder], "The next launch syncs it, too")

        // The first version may be sent before the cover is drawn.
        try await wait(for: "the cover", within: 60) { await book.syncCover() != nil }
        // Nor does the sync wait for the cover of an edited book: by itself it might send this version before.
        try sync.set(automatically: false)
        // It is told to the scheduler a moment later.
        try await Task.sleep(for: .milliseconds(300))
        let before = versions()
        try await edit(document, "title", "With a cover")
        let edited = await book.editing.session.current.number
        try await wait(for: "the cover after the edit", within: 60) {
            guard (book.editing.pageTook?.number ?? 0) >= edited else { return false }
            return await book.syncCover() != nil
        }
        document.sync?.syncNow()
        try await wait(for: "the version with the cover") { versions() > before && label(document) == "In sync" }
        XCTAssertFalse(stored("/covers/", ".jpg").isEmpty)
    }

    func testACopyOfASyncedBookIsAskedAboutAndJoins() async throws {
        let theirs = folder.appendingPathComponent("Laptop/Book.imageflow", isDirectory: true), mine = try starterBook()
        try copy(mine, to: theirs)
        let laptop = try await otherMac(theirs)
        try await laptop.turnOn()
        try await chooseFolder()
        let (document, book) = try await open(mine)
        try await answer("Same Book", on: book.bookWindow)
        try await startSyncing(document)
        XCTAssertEqual(try project(of: mine)["bookId"] as? String, try project(of: theirs)["bookId"] as? String)
        try await laptop.edit("coast", "From the laptop")
        try await laptop.sync()
        try await has(mine, "coast", "From the laptop")
    }

    // MARK: Edits that arrive

    func testAnEditOfTheOtherMacArrivesInTheFolderAndTheWindow() async throws {
        let (document, laptop) = try await pair(), folder = document.fileURL!
        try await laptop.edit("coast", "From the laptop")
        try await laptop.sync()
        try await has(folder, "coast", "From the laptop")
        try await draws(document, "coast", "From the laptop")
        try await shows(document, "In sync")
        XCTAssertNil(document.book?.editing.undoLabel, "What was taken in is no step of Undo")

        // The other way, also without anybody asking.
        try await edit(document, "title", "From the studio")
        let before = versions()
        try await wait(for: "it is sent by itself", within: 40) { versions() > before }
        try await laptop.sync()
        XCTAssertEqual(try headings(laptop.folder)["title"], "From the studio")
    }

    /// The book is one of ImageFlow 1.1 on both Macs, and the other one converts it (docs/decisions/0020-sync-format-3.md, section 6).
    func testABookThatTheOtherMacConvertsIsConvertedHereAndTheWindowSaysSo() async throws {
        let (document, laptop) = try await pair(isLegacy: true), book = try XCTUnwrap(document.book)
        XCTAssertTrue(document.isLegacy)
        try await laptop.convert()
        try await laptop.edit("coast", "From the laptop")
        try await laptop.sync()
        try await has(document.fileURL!, "coast", "From the laptop")
        try await wait(for: "the window says so") { !document.isLegacy && book.statusText.contains("converted on another Mac") }
        XCTAssertNil(book.bookWindow.attachedSheet, "Nothing is asked")
        XCTAssertEqual(try project(of: document.fileURL!)["schemaVersion"] as? Int, 8)
        try await edit(document, "coast", "From here")
        try await shows(document, "In sync")
    }
    func testABookWithAnEditOfItsOwnIsAskedAboutBeforeItIsConverted() async throws {
        let (document, laptop) = try await pair(isLegacy: true), book = try XCTUnwrap(document.book), window = book.bookWindow, folder = try XCTUnwrap(document.fileURL)
        func isAsked() -> Bool { window.attachedSheet?.sheetState(ConversionQuestionState.self)?.isConvertedElsewhere == true }
        try sync.set(automatically: false)
        try await Task.sleep(for: .milliseconds(300))
        try await laptop.convert()
        try await laptop.edit("coast", "From the laptop")
        try await laptop.sync()
        // As ImageFlow 1.1 edits it.
        var mine = try project(of: folder)
        mine["title"] = "From here"
        try JSONSerialization.data(withJSONObject: mine, options: .prettyPrinted).write(to: folder.appendingPathComponent("project.json"), options: .atomic)
        try await wait(for: "the edit") { document.shownTitle == "From here" }
        document.sync?.syncNow()
        try await wait(for: "the question, which comes by itself") { isAsked() }
        book.conversionQuestion.state?.answer(.notNow)
        try await shows(document, "Converted on another Mac")
        XCTAssertTrue(document.isLegacy)
        XCTAssertNotEqual(try headings(folder)["coast"], "From the laptop")

        try await wait(for: "the sheet goes") { window.attachedSheet == nil }
        try await assertNothingHappens(to: document) {
            // Another book goes on syncing by itself meanwhile, and nobody is asked again.
            try sync.set(automatically: true)
            let second = try await open(starterBook("Second")).document
            try await startSyncing(second)
            let before = try versions(second)
            try await edit(second, "title", "Meanwhile")
            try await wait(for: "the other book is sent by itself", within: 40) { try versions(second) > before && label(second) == "In sync" }
            // It is looked at, too, and the bar says so as long as that takes.
            try await shows(document, "Converted on another Mac")
            XCTAssertNil(window.attachedSheet)
            XCTAssertNil(second.book?.bookWindow.attachedSheet)
            try await close(second)
        }

        // A click does nothing for a moment while the answer before is still being dealt with.
        try await wait(for: "the question after a click") {
            if isAsked() { return true }
            book.statusBar.clickSync()
            try await Task.sleep(for: .milliseconds(100))
            return isAsked()
        }
        book.conversionQuestion.state?.answer(.convert)
        try await has(folder, "coast", "From the laptop")
        try await shows(document, "In sync")
        XCTAssertEqual(try project(of: folder)["title"] as? String, "From here")
    }

    /// Neither to its folder nor to what this Mac and the storage have of it.
    private func assertNothingHappens(to document: BookDocument, line: UInt = #line, _ body: () async throws -> Void) async throws {
        func all() async throws -> ([String: Data], SyncRecord, [String]) {
            let folder = try XCTUnwrap(document.fileURL), paths = try FileManager.default.subpathsOfDirectory(atPath: folder.path), id = try bookID(document)
            let files = paths.reduce(into: [String: Data]()) { $0[$1] = try? Data(contentsOf: folder.appendingPathComponent($1)) }
            return (files, try await document.session.syncRecord(), stored(id, "").sorted())
        }
        let before = try await all()
        try await body()
        let after = try await all()
        XCTAssertEqual(after.0, before.0, line: line)
        XCTAssertEqual(after.1, before.1, line: line)
        XCTAssertEqual(after.2, before.2, line: line)
    }

    func testWhatArrivesWhileTheUserIsTypingWaitsAndIsJoined() async throws {
        let (document, laptop) = try await pair(), folder = document.fileURL!, window = try XCTUnwrap(document.book?.bookWindow), sync = try XCTUnwrap(document.sync)
        let old = try XCTUnwrap(headings(folder)["coast"]), field = NSTextField(string: ""), book = try XCTUnwrap(document.book)
        // A changed book is checked after some seconds, which first enters what a field has.
        try await wait(for: "the book is checked", within: 60) { book.jobs.report != nil && !book.jobs.checking && !book.isDrawing }
        window.contentView?.addSubview(field)
        window.makeFirstResponder(field)
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("a word", replacementRange: editor.selectedRange())
        XCTAssertTrue(sync.isHoldingBack)

        try await laptop.edit("coast", "Changed on the laptop")
        try await laptop.sync()
        try await shows(document, "Changes waiting")
        XCTAssertTrue(try menus(window).offers("File", "Sync", "Sync Now"))
        XCTAssertEqual(try headings(folder)["coast"], old)
        // Then the version has to be joined once more, with this.
        try await edit(document, "title", "Changed in the studio", saves: false)
        sync.syncNow()
        // Less than until the next Book check.
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(sync.isHoldingBack)
        XCTAssertEqual(try headings(folder)["coast"], old, "Nothing is put in place under the user’s hands")
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.string, "a word")

        window.makeFirstResponder(nil)
        field.removeFromSuperview()
        try await has(folder, "coast", "Changed on the laptop")
        try await shows(document, "In sync")
        XCTAssertEqual(try headings(folder)["title"], "Changed in the studio")
        try await laptop.sync()
        XCTAssertEqual(try headings(laptop.folder), try headings(folder))
    }

    func testAnEditThatThePageHasUnderWayHoldsAVersionBack() async throws {
        let (document, laptop) = try await pair(), folder = document.fileURL!, old = try XCTUnwrap(headings(folder)["coast"]), book = try XCTUnwrap(document.book)
        try await pagePending(true, book)
        try await wait(for: "the window is at work") { document.sync?.isHoldingBack == true }
        try await laptop.edit("coast", "Changed on the laptop")
        try await laptop.sync()
        try await shows(document, "Changes waiting")
        XCTAssertEqual(try headings(folder)["coast"], old)
        try await pagePending(false, book)
        try await has(folder, "coast", "Changed on the laptop")
        try await draws(document, "coast", "Changed on the laptop")
        try await shows(document, "In sync")
    }

    /// The question about the PDF keeps the export under way for as long as the test needs.
    func testAnExportHoldsAVersionBackUntilItEnds() async throws {
        let (document, laptop) = try await pair(), folder = document.fileURL!, old = try XCTUnwrap(headings(folder)["coast"]), book = try XCTUnwrap(document.book), jobs = book.jobs
        try await wait(for: "the assets") { book.assets?.photos.contains { !$0.sheets.isEmpty } == true }
        let photo = try XCTUnwrap(book.assets?.photos.first { !$0.sheets.isEmpty }?.source)
        let listed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("photos.json"))) as? [String: [String: Any]])
        try FileManager.default.removeItem(at: folder.appendingPathComponent(XCTUnwrap(listed[photo]?["path"] as? String)))
        try await wait(for: "the photo is missed") { book.assets?[AssetKey(.photo, photo)]?.isAvailable == false }
        // An export ends when the book changes under it: a check that knows of the loss has run to its end first.
        jobs.runCheck()
        try await wait(for: "the Book check", within: 120) { jobs.report != nil && !jobs.checking && jobs.findings.contains { $0.code == "source-unavailable" } }
        try await wait(for: "the pictures are drawn", within: 60) { !book.isDrawing && !book.previews.hasChangesToDraw }
        jobs.asksInChecks = true
        jobs.export(to: self.folder.appendingPathComponent("print.pdf"))
        try await wait(for: "the question", within: 180) { jobs.question.state != nil && book.bookWindow.attachedSheet != nil }
        XCTAssertTrue(document.sync?.isHoldingBack == true)
        try await laptop.edit("coast", "Changed on the laptop")
        try await laptop.sync()
        try await shows(document, "Changes waiting")
        XCTAssertEqual(try headings(folder)["coast"], old)
        jobs.question.state?.answer(false)
        try await wait(for: "the export ends") { !jobs.exporting }
        XCTAssertEqual(jobs.lastOutcome, "cancelled")
        XCTAssertTrue(document.sync?.isHoldingBack == false)
        try await has(folder, "coast", "Changed on the laptop")
    }

    // MARK: Books that are closed

    func testClosingSendsTheLastEditAndTheNextOpeningHasWhatCame() async throws {
        let (document, laptop) = try await pair(), folder = document.fileURL!, before = versions()
        try await edit(document, "title", "The last edit")
        try await close(document)
        try await wait(for: "it is sent") { versions() > before }
        try await laptop.sync()
        XCTAssertEqual(try headings(laptop.folder)["title"], "The last edit")
        try await laptop.edit("coast", "While it was closed")
        try await laptop.sync()

        let next = try await open(folder).document
        try await has(folder, "coast", "While it was closed")
        try await shows(next, "In sync")
        XCTAssertEqual(try headings(folder)["title"], "The last edit")
    }

    func testALaunchSyncsTheBooksThatSyncWithoutAWindow() async throws {
        let (document, laptop) = try await pair(), folder = document.fileURL!
        try await close(document)
        await sync.stop()
        try await laptop.edit("coast", "While it was not running")
        try await laptop.sync()
        XCTAssertNotEqual(try headings(folder)["coast"], "While it was not running")

        launch()
        try await has(folder, "coast", "While it was not running")
        XCTAssertEqual(controller.books.count, 0)
        XCTAssertEqual(sync.place, "Shared")
        try await shows(open(folder).document, "In sync")
    }

    /// The state of the book says which folder it is, wherever that is now: there is no list of paths.
    func testABookThatWasMovedWhileTheAppWasNotRunningIsSyncedWithoutAWindow() async throws {
        let (document, laptop) = try await pair(), moved = folder.appendingPathComponent("Moved/Renamed.imageflow", isDirectory: true)
        try await close(document)
        await sync.stop()
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: document.fileURL ?? folder.appendingPathComponent("Book.imageflow"), to: moved)
        try await laptop.edit("coast", "While it was moved")
        try await laptop.sync()

        launch()
        try await has(moved, "coast", "While it was moved")
        XCTAssertEqual(controller.books.count, 0)
        try await listed([moved])
    }

    /// One that is gone can be taken off the list, and is on it again once it is back and opened.
    func testABookThatIsNotFoundIsTakenOffTheListUntilItIsBack() async throws {
        let (document, _) = try await pair(), place = document.fileURL!, id = try XCTUnwrap(project(of: place)["bookId"] as? String).lowercased()
        try await close(document)
        let trash = folder.appendingPathComponent(".Trash", isDirectory: true), away = trash.appendingPathComponent("Book.imageflow", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: place, to: away)
        let books = showList()
        _ = try await listed(books, "it as not found") { $0.id == id && $0.actions == [.forget] }
        XCTAssertTrue(books.perform(.forget, id))
        try await wait(for: "it is off the list") { await !sync.syncing().contains { $0.bookID == id } }

        try FileManager.default.moveItem(at: away, to: place)
        try await shows(open(place).document, "In sync")
        try await listed([place])
    }

    // MARK: Conflicts

    func testAConflictStaysWhenItIsCancelledAndIsDecidedOneByOne() async throws {
        let (document, laptop, first) = try await conflict(["coast", "title"]), window = try XCTUnwrap(document.book?.bookWindow)
        XCTAssertTrue(first.press(title: "Cancel"))
        try await wait(for: "the sheet is closed") { window.attachedSheet == nil }
        XCTAssertEqual(try headings(document.fileURL!)["coast"], "coast of the studio")
        XCTAssertEqual(label(document), "Changed on two Macs")
        try await asksAboutConflicts(document)
        let sheet = try XCTUnwrap(window.attachedSheet?.sheetState(ConflictSheetState.self))
        XCTAssertEqual(sheet.texts.first, "Resolve 2 sync conflicts")
        XCTAssertTrue(sheet.texts.contains { $0.contains("Non-conflicting edits from both Macs merge automatically.") }, "\(sheet.texts)")
        // The sheets are named as the sidebar does, not by their ids.
        XCTAssertEqual(sheet.texts.filter { $0.wholeMatch(of: #/Pages? \d.* → .+/#) != nil }.count, 2, "\(sheet.texts)")
        XCTAssertFalse(sheet.texts.contains { $0.contains(#/“(coast|title)”|→ heading/#) }, "\(sheet.texts)")
        func side(_ whose: String, _ value: String) throws -> String { try XCTUnwrap(sheet.buttonTitles.first { $0.hasPrefix(whose + ": ") && $0.contains(value) }, "\(sheet.buttonTitles)") }
        let mine = try side("This Mac", "coast of the studio"), theirs = try side("Other Mac", "title of the laptop")
        XCTAssertTrue(sheet.press(title: mine))
        XCTAssertTrue(sheet.press(title: theirs))
        XCTAssertTrue(Set(sheet.chosenTitles).isSuperset(of: [mine, theirs]))
        XCTAssertFalse(sheet.chosenTitles.contains { $0.contains("Everywhere") })
        XCTAssertTrue(sheet.press(title: "Merge & Sync"))
        try await resolved(document, laptop, ["coast": "coast of the studio", "title": "title of the laptop"])
        try await draws(document, "title", "title of the laptop")
    }

    func testOneMacIsTakenEverywhereAndThenTheOther() async throws {
        let (document, laptop) = try await pair()
        for (choice, winner) in [("Keep This Mac Everywhere", "studio"), ("Use Other Mac Everywhere", "laptop")] {
            let sheet = try await conflict(document, laptop, ["coast", "title"], winner)
            XCTAssertTrue(sheet.press(title: choice))
            XCTAssertTrue(sheet.chosenTitles.contains(choice))
            XCTAssertTrue(sheet.press(title: "Merge & Sync"))
            try await resolved(document, laptop, ["coast": "coast of the \(winner)\(winner)", "title": "title of the \(winner)\(winner)"])
        }
        try await draws(document, "coast", "coast of the laptoplaptop")
    }

    func testBothVersionsAreKeptThisMacsAsABookOfItsOwn() async throws {
        let (document, laptop, sheet) = try await conflict(["coast"]), folder = document.fileURL!
        XCTAssertEqual(sheet.texts.first, "Resolve sync conflict")
        XCTAssertTrue(sheet.press(title: "Keep Both"))
        try await resolved(document, laptop, ["coast": "coast of the laptop"])
        let beside = folder.deletingLastPathComponent(), copies = try FileManager.default.contentsOfDirectory(atPath: beside.path).filter { $0.contains("(Conflict") }
        XCTAssertEqual(copies.count, 1)
        let copy = beside.appendingPathComponent(try XCTUnwrap(copies.first), isDirectory: true)
        XCTAssertEqual(try headings(copy)["coast"], "coast of the studio")
        XCTAssertNotEqual(try project(of: copy)["bookId"] as? String, try project(of: folder)["bookId"] as? String)
        XCTAssertEqual(document.sync?.words?.detail.contains(copy.lastPathComponent), true)
    }

    func testAnAgentDecidesConflictsButNotWhileTheUserIsAsked() async throws {
        let (document, laptop, sheet) = try await conflict(["coast", "title"]), window = try XCTUnwrap(document.book?.bookWindow)
        try connectAgent()
        let listed = try await agentsBook(), shown = try XCTUnwrap(listed["sync"] as? [String: Any]), handle = try XCTUnwrap(listed["project"] as? String)
        XCTAssertEqual(shown["state"] as? String, "diverged")
        XCTAssertEqual((shown["detail"] as? String)?.hasPrefix("Conflicting edits: "), true)
        XCTAssertEqual((shown["conflicts"] as? [Any])?.count, 2)
        let summary = try await agent("inspect_book", ["project": handle, "view": "summary"])
        XCTAssertEqual(summary["sync"] as? NSDictionary, shown as NSDictionary)

        // The sheet is open.
        let refused = try await agent("resolve_sync_conflicts", ["project": handle, "dryRun": false])
        XCTAssertEqual((refused["error"] as? [String: Any])?["code"] as? String, "EDIT_IN_PROGRESS")
        let plan = try await agent("resolve_sync_conflicts", ["project": handle, "dryRun": true]), conflicts = try XCTUnwrap(plan["conflicts"] as? [[String: Any]])
        XCTAssertEqual([plan["action"] as? String, "\(plan["dryRun"] ?? "")", "\(plan["canMerge"] ?? "")"], ["preview", "1", "1"])
        XCTAssertEqual(conflicts.count, 2)

        XCTAssertTrue(sheet.press(title: "Cancel"))
        try await wait(for: "the sheet is closed") { window.attachedSheet == nil }
        let mine = try XCTUnwrap(conflicts.first { ($0["localSummary"] as? String)?.contains("coast of the studio") == true }?["id"] as? String)
        let merged = try await agent("resolve_sync_conflicts", ["project": handle, "dryRun": false, "defaultSide": "remote", "choices": [mine: "local"]])
        XCTAssertEqual([merged["action"] as? String, (merged["sync"] as? [String: Any])?["state"] as? String], ["merged", "in-sync"], "\(merged)")
        XCTAssertEqual((merged["pushed"] as? [Any])?.count, 1)
        XCTAssertEqual((merged["conflicts"] as? [[String: Any]])?.compactMap { $0["winner"] as? String }.sorted(), ["local", "remote"])
        XCTAssertEqual(document.book?.statusText.hasPrefix("An agent has resolved the conflicts of this book."), true)
        try await resolved(document, laptop, ["coast": "coast of the studio", "title": "title of the laptop"])
        try await draws(document, "title", "title of the laptop")
    }

    // MARK: Synced Books

    func testSyncedBooksDeletesABookFromTheStorageAfterAWarning() async throws {
        let (document, _) = try await pair(), books = showList(), user = Answers(), id = try bookID(document)
        let row = try await listed(books, "the book") { $0.id == id }
        XCTAssertEqual([row.place, row.status, "\(row.isOn ?? false)"], ["On this Mac", "Up to date", "true"])
        try await wait(for: "the sizes") { books.state.storageFooter.contains("in “Shared”") }

        try await user.whileAsked {
            books.clickCleanUp()
            try await wait(for: "there is nothing to clean up in what was just written") { books.state.storageFooter.hasPrefix("There is nothing to clean up.") }
            XCTAssertEqual(user.alerts, [])

            user.button = .alertSecondButtonReturn
            XCTAssertTrue(books.perform(.delete, id))
            try await wait(for: "the question") { user.alerts.count == 1 }
            XCTAssertEqual(user.alerts.first?.contains(#/Delete “.*” from sync\?/#), true)
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertGreaterThan(versions(), 0, "It was cancelled")

            user.button = .alertFirstButtonReturn
            XCTAssertTrue(books.perform(.delete, id))
            try await wait(for: "it is gone from the storage") { versions() == 0 }
        }
        try await wait(for: "nothing is shown of it") { label(document) == nil }
        XCTAssertTrue(FileManager.default.fileExists(atPath: document.fileURL!.appendingPathComponent("project.json").path))
    }

    func testABookThatAnotherMacDeletedIsKeptAndThenSyncedAnew() async throws {
        let (document, laptop) = try await pair(), window = try XCTUnwrap(document.book?.bookWindow), id = try bookID(document)
        try await laptop.deleteFromStorage()
        try await shows(document, "Removed from sync")
        document.book?.statusBar.clickSync()
        try await answer("Keep Here Only", on: window)
        try await wait(for: "nothing is shown of it") { label(document) == nil }
        XCTAssertEqual(try bookID(document), id)

        // The user trusts its template already, and is not asked again.
        try menus(window).choose("File", "Sync", "Start Syncing")
        try await shows(document, "Removed from sync")
        document.book?.statusBar.clickSync()
        try await answer("Sync Again", on: window)
        try await shows(document, "In sync")
        XCTAssertNotEqual(try bookID(document), id)
        XCTAssertEqual(versions(), 1)
    }

    func testABookThatOnlyTheStorageHasIsDownloadedAndStoppedInTheList() async throws {
        let theirs = try starterBook("Theirs"), laptop = try await otherMac(theirs), user = Answers()
        try await laptop.edit("coast", "Only on the laptop")
        try await laptop.turnOn()
        try await chooseFolder()
        let books = showList(), id = try XCTUnwrap(project(of: theirs)["bookId"] as? String), place = folder.appendingPathComponent("Downloaded.imageflow", isDirectory: true)
        let row = try await listed(books, "the book of the laptop") { $0.id == id }
        XCTAssertEqual(row.place, "Only in “Shared”")
        XCTAssertNil(row.isOn)
        XCTAssertEqual(row.actions, [.download, .delete])

        try await user.whileAsked {
            XCTAssertTrue(books.perform(.download, id))
            try await wait(for: "the panel") { user.savings.count == 1 }
            XCTAssertFalse(FileManager.default.fileExists(atPath: place.path), "It was cancelled")
            user.place = place
            XCTAssertTrue(books.perform(.download, id))
            let here = try await listed(books, "it on this Mac") { $0.id == id && $0.place == "On this Mac" }
            XCTAssertEqual(here.isOn, true)
            XCTAssertEqual(user.savings.map(\.purpose), [.downloadBook, .downloadBook])
            XCTAssertEqual(try project(of: place)["bookId"] as? String, id)
            XCTAssertEqual(try headings(place), try headings(theirs))
            try await listed([place])

            XCTAssertTrue(books.perform(.stop, id))
            _ = try await listed(books, "it as stopped") { $0.id == id && $0.isOn == false }
            XCTAssertEqual(user.alerts.last?.hasPrefix("Stop syncing"), true)
        }
        XCTAssertGreaterThan(versions(), 0, "The other Mac goes on")
        // It can go on from the list, which opens it.
        XCTAssertTrue(books.perform(.start, id))
        try await wait(for: "the book") { controller.books.count == 1 }
        let document = try await ready(controller.books[0]).document
        if document.sync?.words?.label != "In sync" { try await trustIfAsked(document) }
        try await shows(document, "In sync")
    }

    // MARK: The storage

    func testAFolderThatIsAwayIsSaidAndFoundAgain() async throws {
        let (document, laptop) = try await pair(), away = folder.appendingPathComponent("Shared away", isDirectory: true), files = FileManager.default
        try files.moveItem(at: shared, to: away)
        document.sync?.syncNow()
        try await shows(document, "Sync unavailable")
        XCTAssertEqual(document.sync?.words?.detail.contains("The sync folder “Shared” is not available. Connect its drive"), true)
        try await edit(document, "title", "While it was away")
        document.sync?.syncNow()
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertFalse(files.fileExists(atPath: shared.path), "It is not made anew")

        try files.moveItem(at: away, to: shared)
        document.sync?.syncNow()
        try await shows(document, "In sync")
        try await laptop.sync()
        XCTAssertEqual(try headings(laptop.folder)["title"], "While it was away")
    }

    func testABookThatIsStoppedGetsAndSendsNothingNorDoesAnyWithSyncOff() async throws {
        let (document, laptop) = try await pair(), folder = document.fileURL!, window = try XCTUnwrap(document.book?.bookWindow)
        try menus(window).choose("File", "Sync", "Stop Syncing on This Mac…")
        try await answer("Cancel", on: window)
        // It still syncs, and may be about to.
        try await shows(document, "In sync")
        try menus(window).choose("File", "Sync", "Stop Syncing on This Mac…")
        try await answer("Stop Syncing", on: window)
        try await wait(for: "nothing is shown of it") { label(document) == nil }
        XCTAssertEqual(try offered(window), [false, true, false])
        try await listed([], "The next launch leaves it alone")

        try await laptop.edit("coast", "Not taken in")
        try await laptop.sync()
        let before = versions(), old = try headings(folder)["coast"]
        try await edit(document, "title", "Not sent")
        // Longer than an edit waits to be sent.
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(versions(), before)
        XCTAssertEqual(try headings(folder)["coast"], old)

        // It goes on from there, and is not asked about again.
        try menus(window).choose("File", "Sync", "Start Syncing")
        try await has(folder, "coast", "Not taken in")
        try await shows(document, "In sync")
        try await laptop.sync()
        XCTAssertEqual(try headings(laptop.folder)["title"], "Not sent")

        try sync.choose(nil)
        try await wait(for: "nothing is shown of it") { label(document) == nil }
        XCTAssertNil(try kept()["sync"])
        XCTAssertEqual(try offered(window), [false, false, false])
        let sent = versions()
        try await edit(document, "title", "With sync off")
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(versions(), sent)
        try await chooseFolder()
        try await wait(for: "it is sent", within: 40) { versions() > sent && label(document) == "In sync" }
    }

    // MARK: Files that are away

    func testABookThatASyncLeftUnfinishedOpensAsACopyOrOnceItIsWhole() async throws {
        let half = try starterBook("Half"), copy = folder.appendingPathComponent("Rescued.imageflow", isDirectory: true), sign = half.appendingPathComponent(".imageflow-sync-unfinished.json")
        // What a Mac leaves in a folder while it puts a version in place; this one was cut off, and that Mac is not this one.
        try Data("{}".utf8).write(to: sign)
        UnsavedSheet.place = copy
        let rescued = Task { try await self.open(half).document.fileURL }
        let (texts, titles) = try await alert()
        XCTAssertTrue(texts.contains { $0.contains("“Half” cannot be opened: a sync of it was not finished.") }, "\(texts)")
        XCTAssertEqual(titles.sorted(), ["Cancel", "Open a Copy…", "Try Again"])
        try pressInAlert("Open a Copy…")
        let opened = try await rescued.value
        XCTAssertEqual(opened?.path, copy.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sign.path), "The book itself stays as it is")

        let whole = Task { try await self.open(half).document.fileURL }
        _ = try await alert()
        try FileManager.default.removeItem(at: sign)
        try pressInAlert("Try Again")
        let mended = try await whole.value
        XCTAssertEqual(mended?.path, half.path)
    }

    /// mac/checks/asset-panel.mjs has the rest of Copy into Book.
    func testOriginalsThatCannotBeReachedAreNamedBeforeTheyAreCopied() async throws {
        let outside = folder.appendingPathComponent("outside", isDirectory: true), files = FileManager.default, (_, book) = try await open(starterBook()), window = book.askingWindow
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        let pier = outside.appendingPathComponent("pier.jpg"), note = outside.appendingPathComponent("Note.md")
        try files.copyItem(at: Self.repository.appendingPathComponent("sample/shared/photos/segla.jpg"), to: pier)
        try Data("We left ==early==.\n".utf8).write(to: note)
        book.importFiles(paths: [pier.path, note.path], mode: .link)
        try await wait(for: "both are linked") { book.assetOperations.question(of: nil).keys.count == 2 }
        try files.moveItem(at: pier, to: trash().appendingPathComponent("pier.jpg"))
        try await wait(for: "the photo is missing") { book.assets?.photos.contains { $0.state == .missing } == true }

        book.assetOperations.copyIntoBook(nil)
        try await wait(for: "what cannot be read") { window.attachedSheet?.sheetState(UnreachableCopiesState.self) != nil }
        let sheet = try XCTUnwrap(window.attachedSheet?.sheetState(UnreachableCopiesState.self))
        XCTAssertEqual(sheet.texts.first, "1 of 2 originals cannot be read right now")
        XCTAssertTrue(sheet.texts.contains("pier.jpg"), "\(sheet.texts)")
        XCTAssertTrue(sheet.texts.contains { $0.hasSuffix("/outside") }, "\(sheet.texts)")
        XCTAssertTrue(sheet.press(title: "Copy List"))
        XCTAssertEqual(UnreachableCopiesSheet.copiedList?.hasSuffix("outside\n\tpier.jpg"), true)
        XCTAssertTrue(sheet.press(title: "Cancel"))
        try await wait(for: "the sheet is closed") { window.attachedSheet == nil }
        XCTAssertEqual(book.assetOperations.question(of: nil).keys.count, 2, "Nothing was copied")
    }

    // MARK: Templates

    func testATemplateArrivesWithoutItsTrustAndGoesToTheTrashOnBothMacs() async throws {
        let site = "https://tiles.example", source = folder.appendingPathComponent("Mapped", isDirectory: true), other = OtherLibrary(folder.appendingPathComponent("laptop data", isDirectory: true), try XCTUnwrap(usual), templatesOf: sync)
        do {
            try await chooseFolder()
            try await other.choose(shared)
            try await wait(for: "the storage of the other Mac") { other.sync.place == "Shared" }
            try template(source, "7.0.0", "Mapped", site)
            _ = try await templates.library.add(source) { _ in true }
            try await wait(for: "the template on the other Mac", within: 60) { await other.templates.current().contains { $0.id == "sync-test-mapped" && $0.version == "7.0.0" } }
            let mine = try await current(templates), theirs = try await current(other.templates)
            try templates.allow(true, mine)
            XCTAssertEqual(theirs.network, [site])
            XCTAssertEqual(templates.trusted(mine), [site])
            XCTAssertNil(other.templates.trusted(theirs), "It still asks before it may reach its sites")
            XCTAssertFalse(FileManager.default.fileExists(atPath: other.userData.appendingPathComponent("template-trust.json").path))

            try template(source, "7.1.0", "Mapped anew", site)
            _ = try await other.templates.library.add(source) { _ in true }
            try await wait(for: "the new version", within: 60) { await templates.current().contains { $0.id == "sync-test-mapped" && $0.version == "7.1.0" } }
            let changed = try await current(templates)
            XCTAssertNil(templates.trusted(changed), "What was allowed was allowed the other version")
            XCTAssertEqual(try trash(userData).count, 1, "The version before is in the Trash")
            XCTAssertEqual(try trash(userData).first?.hasPrefix("Mapped 7.0.0"), true)
            XCTAssertTrue(sync.templates.notices.contains { $0.words.contains("was changed on another Mac") })

            // Another storage in its place: they wait until the user says so. A pass that has begun by then would go on in the new one.
            for one in [sync!, other.sync] {
                await one.templates.set(automatic: false)
                try await wait(for: "no pass", within: 60) { !one.templates.status.isSyncing }
            }
            try FileManager.default.moveItem(at: shared, to: folder.appendingPathComponent("Shared before", isDirectory: true))
            try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
            for one in [sync!, other.sync] {
                await one.templates.set(automatic: true)
                one.templates.syncNow()
                try await wait(for: "they are paused", within: 60) { one.templates.notices.contains { $0.words.hasPrefix("Template sync is paused") } }
            }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: shared.path), [], "Nothing was written there")
            func archives() throws -> Int { try FileManager.default.contentsOfDirectory(atPath: shared.appendingPathComponent("templates/archives").path).count }
            func syncHere(_ one: AppSync) throws {
                let notice = try XCTUnwrap(one.templates.notices.first { $0.answers.contains(.syncHere) })
                one.templates.answer(.syncHere, to: notice.question, one.connection?.storage.id)
            }
            // The other Mac has another version by now, and nothing in common with this storage.
            try syncHere(other.sync)
            try await wait(for: "it is sent") { (try? archives()) == 1 && other.sync.templates.line?.text == "Up to date" }
            try template(source, "7.2.0", "Mapped otherwise", site)
            _ = try await templates.library.add(source) { _ in true }
            try syncHere(sync)
            try await wait(for: "the user is asked", within: 60) { sync.templates.notices.contains { $0.words.contains("differs from the one on your other Macs") } }
            XCTAssertEqual(try archives(), 1, "Nothing is sent before the answer")
            let question = try XCTUnwrap(sync.templates.notices.first { $0.answers.contains(.takeOther) })
            sync.templates.answer(.takeOther, to: question.question, sync.connection?.storage.id)
            try await wait(for: "the other one", within: 60) { await templates.current().contains { $0.id == "sync-test-mapped" && $0.label == "Mapped anew" } }
            for one in [sync!, other.sync] {
                try await wait(for: "it goes on", within: 60) { one.templates.line?.text == "Up to date" }
            }

            try await templates.library.remove("sync-test-mapped")
            try await wait(for: "it is gone there, too", within: 60) { await !other.templates.current().contains { $0.id == "sync-test-mapped" } }
            XCTAssertEqual(try trash(other.userData).count, 2, "The version its own import replaced, and the one that was removed")
            for one in [templates!, other.templates] {
                let left = await one.current()
                XCTAssertEqual(left.count, 3, "Those of the app stay")
            }
        } catch {
            await other.sync.stop()
            throw error
        }
        await other.sync.stop()
    }
}

// MARK: - Doing

private extension SyncAppTests {
    var userData: URL { folder.appendingPathComponent("user data", isDirectory: true) }
    var shared: URL { folder.appendingPathComponent("Shared", isDirectory: true) }

    /// The app looks at the folder and sends a saved edit within a second, and not after many.
    static var timing: SyncTiming {
        var timing = SyncTiming()
        (timing.activePoll, timing.poll, timing.idle, timing.heldBack) = (0.5, 0.5, 0.5, 2)
        return timing
    }
    /// What the app has for its books from a launch on, over the test's settings.
    func launch() {
        let usual = usual!, templates = AppTemplates(userData, engine: usual.engine)
        self.templates = templates
        sync = AppSync(userData, engine: usual.engine, locations: usual.locations, pictures: usual.pictures, timing: Self.timing) { templates }
        controller.start(DocumentSetup(engine: usual.engine, options: usual.options, locations: usual.locations, areCopies: usual.areCopies, pictures: usual.pictures, sync: sync, recents: usual.recents, patience: usual.patience))
        sync.start()
    }
    func chooseFolder() async throws {
        try sync.choose(.folder(shared))
        try await wait(for: "the storage") { sync.place == "Shared" && sync.problem == nil }
    }
    func startSyncing(_ document: BookDocument) async throws {
        let window = try XCTUnwrap(document.book?.bookWindow)
        try await wait(for: "Start Syncing") { try offered(window)[1] }
        try menus(window).choose("File", "Sync", "Start Syncing")
        try await answer("Trust and Sync", on: window)
        try await shows(document, "In sync")
    }
    /// A book that is open in the app and on the other Mac, and syncs on both.
    func pair(isLegacy: Bool = false) async throws -> (BookDocument, OtherMac) {
        try await chooseFolder()
        let mine = try starterBook(isLegacy: isLegacy), document = try await open(mine).document
        try await startSyncing(document)
        try await save(document)
        let theirs = folder.appendingPathComponent("Laptop/Book.imageflow", isDirectory: true)
        try copy(mine, to: theirs)
        let laptop = try await otherMac(theirs)
        try await laptop.turnOn()
        return (document, laptop)
    }
    func otherMac(_ book: URL) async throws -> OtherMac {
        let made = try await OtherMac(book, state: folder.appendingPathComponent("laptop state", isDirectory: true), shared: shared, XCTUnwrap(usual).engine)
        laptop = made
        return made
    }
    func copy(_ book: URL, to place: URL) throws {
        try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: book, to: place)
    }
    /// Both Macs change the headings of these spreads, and the sheet asks. Sync does not go on by itself, which would find the first change alone.
    func conflict(_ spreads: [String]) async throws -> (BookDocument, OtherMac, ConflictSheetState) {
        let (document, laptop) = try await pair()
        return (document, laptop, try await conflict(document, laptop, spreads))
    }
    /// `mark` ends the headings, which have to be new for another conflict of the same books.
    func conflict(_ document: BookDocument, _ laptop: OtherMac, _ spreads: [String], _ mark: String = "") async throws -> ConflictSheetState {
        try sync.set(automatically: false)
        // It is told to the scheduler a moment later.
        try await Task.sleep(for: .milliseconds(300))
        for spread in spreads { try await laptop.edit(spread, spread + " of the laptop" + mark) }
        try await laptop.sync()
        for spread in spreads { try await edit(document, spread, spread + " of the studio" + mark) }
        XCTAssertEqual(try headings(document.fileURL!)[spreads[0]], spreads[0] + " of the studio" + mark, "Nothing came by itself")
        document.sync?.syncNow()
        try await shows(document, "Changed on two Macs")
        try await asksAboutConflicts(document)
        return try XCTUnwrap(document.book?.bookWindow.attachedSheet?.sheetState(ConflictSheetState.self))
    }
    /// Clicks on the status until the sheet is there: a click does nothing for a moment while the one before is still being dealt with.
    func asksAboutConflicts(_ document: BookDocument) async throws {
        let book = try XCTUnwrap(document.book)
        try await wait(for: "the sheet for conflicts") {
            if let state = book.bookWindow.attachedSheet?.sheetState(ConflictSheetState.self) { return state.names != nil }
            book.statusBar.clickSync()
            try await Task.sleep(for: .milliseconds(200))
            return false
        }
    }
    func resolved(_ document: BookDocument, _ laptop: OtherMac, _ values: [String: String]) async throws {
        try await shows(document, "In sync")
        try await wait(for: "the sheet is closed") { document.book?.bookWindow.attachedSheet == nil }
        try await laptop.sync()
        for (spread, value) in values {
            try await has(document.fileURL!, spread, value)
            XCTAssertEqual(try headings(laptop.folder)[spread], value)
        }
    }

    /// As a control of the window does. On the disk when it returns, unless `saves` is false: saving enters what is typed, too.
    func edit(_ document: BookDocument, _ spread: String, _ heading: String, saves: Bool = true) async throws {
        let editing = try XCTUnwrap(document.book?.editing), isTaken = await editing.edit([.heading(spread, heading)], label: "Heading", basedOn: nil, ifStale: .apply)
        XCTAssertTrue(isTaken, editing.refusals.words)
        if saves { try await save(document) }
    }
    /// As the page says that it has an edit which is not sent yet.
    func pagePending(_ isPending: Bool, _ book: BookWindowController) async throws {
        try await wait(for: "the page") { try await book.engine.evaluate(XCTUnwrap(book.browser), "String(Boolean(window.__imageflowChannel))")?.contains("true") == true }
        _ = try await book.engine.evaluate(XCTUnwrap(book.browser), "(window.__imageflowChannel.event('pending', { active: \(isPending) }), 'true')")
    }

    /// The books that sync on this Mac, as a launch finds them.
    func listed(_ folders: [URL], _ why: String = "", line: UInt = #line) async throws {
        let paths = folders.map { $0.resolvingSymlinksInPath().path }
        try await wait(for: "the books that sync. " + why, line: line) { await sync.syncing().filter(\.isFound).map { $0.folder.resolvingSymlinksInPath().path } == paths }
    }
    func showList() -> SyncedBooksWindow {
        let window = SyncedBooksWindow(SyncedBooks(sync, controller))
        list = window
        window.showWindow(nil)
        return window
    }
    func listed(_ books: SyncedBooksWindow, _ what: String, _ fits: @escaping (SyncedBookRow) -> Bool) async throws -> SyncedBookRow {
        books.books.look()
        try await wait(for: what + " in the list", within: 60) { books.books.rows.contains(where: fits) }
        return try XCTUnwrap(books.books.rows.first(where: fits))
    }

    // MARK: Agents

    func connectAgent() throws {
        let agents = AgentAccess(userData, controller) { [templates] in templates! }
        self.agents = agents
        try agents.set(true)
        XCTAssertNil(agents.problem)
        link = AgentLink(connectionFile: userData.appendingPathComponent("mcp-connection.json").path, version: "test", tools: ServedTools(AgentContract()))
    }
    func agent(_ tool: String, _ arguments: [String: Any] = [:]) async throws -> [String: Any] {
        let asked = try Value(parsing: JSONSerialization.data(withJSONObject: arguments)), link = try XCTUnwrap(link), answer = try await link.call(tool, asked, as: "Sync agent")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(ToolReply(answer).text.utf8)) as? [String: Any])
    }
    func agentsBook() async throws -> [String: Any] {
        let answer = try await agent("list_books")
        return try XCTUnwrap((answer["projects"] as? [[String: Any]])?.first)
    }

    // MARK: Templates

    func template(_ folder: URL, _ version: String, _ label: String, _ site: String) throws {
        let files = FileManager.default
        if files.fileExists(atPath: folder.path) { try files.removeItem(at: folder) }
        try files.copyItem(at: Self.repository.appendingPathComponent("sample/typography/template"), to: folder)
        let index = folder.appendingPathComponent("index.tsx")
        try String(contentsOf: index, encoding: .utf8).replacing(#/version: '[^']+',/#, with: "version: '\(version)',", maxReplacements: 1)
            .replacingOccurrences(of: "id: 'imageflow-typography',", with: "id: 'sync-test-mapped', network: ['\(site)'],").replacingOccurrences(of: "label: 'Typography',", with: "label: '\(label)',")
            .write(to: index, atomically: true, encoding: .utf8)
    }
    func current(_ templates: AppTemplates) async throws -> LibraryTemplate {
        let all = await templates.current()
        return try XCTUnwrap(all.first { $0.id == "sync-test-mapped" })
    }
    func trash(_ userData: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: userData.appendingPathComponent("Trash").path) }

    // MARK: Asking

    /// Answers a question on the window once it is there.
    func answer(_ title: String, on window: NSWindow) async throws {
        try await wait(for: "a question with " + title) { buttons(window.attachedSheet?.contentView).contains { $0.title == title } }
        let asked = window.attachedSheet
        try XCTUnwrap(buttons(asked?.contentView).first { $0.title == title }).performClick(nil)
        try await wait(for: "the question is answered") { window.attachedSheet !== asked }
    }
    func trustIfAsked(_ document: BookDocument) async throws {
        let window = try XCTUnwrap(document.book?.bookWindow)
        try await wait(for: "a question, or none") { label(document) == "In sync" || buttons(window.attachedSheet?.contentView).contains { $0.title == "Trust and Sync" } }
        if window.attachedSheet != nil { try await answer("Trust and Sync", on: window) }
    }
    func buttons(_ view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        return (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons)
    }
    func words(_ view: NSView?) -> [String] {
        guard let view else { return [] }
        return ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(words)
    }
    /// The alert before all windows, for a book without one.
    func alert() async throws -> (texts: [String], buttons: [String]) {
        try await wait(for: "the alert") { NSApp.modalWindow != nil }
        let view = NSApp.modalWindow?.contentView
        return (words(view), buttons(view).map(\.title).filter { !$0.isEmpty })
    }
    func pressInAlert(_ title: String) throws { try XCTUnwrap(buttons(NSApp.modalWindow?.contentView).first { $0.title == title }).performClick(nil) }
    /// What a test that failed has left open.
    func dismissSheets(of window: NSWindow) async {
        for _ in 0..<5 {
            guard let sheet = window.attachedSheet else { return }
            if sheet.sheetState(ConflictSheetState.self)?.press(title: "Cancel") != true, sheet.sheetState(UnreachableCopiesState.self)?.press(title: "Cancel") != true { window.endSheet(sheet, returnCode: .cancel) }
            for _ in 0..<50 where window.attachedSheet === sheet { try? await Task.sleep(for: .milliseconds(20)) }
        }
    }

    // MARK: What there is

    /// Sync Now, Start Syncing and Stop Syncing.
    func offered(_ window: NSWindow) throws -> [Bool] { try ["Sync Now", "Start Syncing", "Stop Syncing on This Mac…"].map { try menus(window).offers("File", "Sync", $0) } }
    func label(_ document: BookDocument) -> String? { document.sync?.words?.label }
    func shows(_ document: BookDocument, _ label: String, line: UInt = #line) async throws {
        try await wait(for: "“\(label)”, not “\(self.label(document) ?? "")”", within: 60, line: line) { self.label(document) == label }
    }
    func bookID(_ document: BookDocument) throws -> String { try XCTUnwrap(project(of: document.fileURL!)["bookId"] as? String) }
    func kept() throws -> [String: Any] { try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: userData.appendingPathComponent("preferences.json"))) as? [String: Any]) }
    /// The headings in a book folder.
    func headings(_ book: URL) throws -> [String: String] {
        let spreads = try XCTUnwrap(project(of: book)["spreads"] as? [[String: Any]])
        return Dictionary(uniqueKeysWithValues: spreads.compactMap { one in ((one["params"] as? [String: Any])?["heading"] as? String).map { (one["id"] as! String, $0) } })
    }
    func has(_ book: URL, _ spread: String, _ heading: String, line: UInt = #line) async throws {
        // The file is another one for a moment while a version is put in place.
        try await wait(for: "“\(heading)” in the folder", within: 60, line: line) { (try? headings(book))?[spread] == heading }
    }
    /// Until the page itself has the heading.
    func draws(_ document: BookDocument, _ spread: String, _ heading: String, line: UInt = #line) async throws {
        let book = try XCTUnwrap(document.book), script = "Promise.resolve(window.__imageflowSheetTest?.book()).then(one => one ? one.project.spreads.find(one => one.id === '\(spread)').params.heading : null)"
        try await wait(for: "“\(heading)” in the page", within: 60, line: line) {
            guard let browser = book.browser else { return false }
            return (try? await book.engine.evaluate(browser, script))?.contains(heading) == true
        }
    }
    /// The files of the storage in such a folder.
    func stored(_ part: String, _ end: String) -> [String] {
        (FileManager.default.enumerator(atPath: shared.path)?.compactMap { $0 as? String } ?? []).filter { $0.contains(part) && $0.hasSuffix(end) }
    }
    /// How many versions of its books the storage has.
    func versions() -> Int { stored("/snapshots/", ".json").count }
    func versions(_ document: BookDocument) throws -> Int { try stored("books/" + bookID(document) + "/snapshots/", ".json").count }
}

private extension EditOperation {
    static func heading(_ spread: String, _ text: String) -> EditOperation {
        .setParameter(ParameterAddress(sheet: ExactString(spread), key: "heading"), to: .string(text))
    }
}

// MARK: - The other Mac

/// Another Mac with a copy of the book: state of its own, and the scheduler of the app, which syncs when the test says so.
@MainActor
private final class OtherMac {
    let folder: URL
    private let scheduler: SyncScheduler, storage: SyncStorageID, session: BookSession, editing: BookEditing, id: OpenBookID
    private struct Silence: SyncSignals { func signals() -> AsyncStream<SyncSignal> { AsyncStream { _ in } } }
    private struct NotSynced: Error { let result: String }

    init(_ book: URL, state: URL, shared: URL, _ engine: any EditorEngine) async throws {
        folder = BookPlace.canonical(book)
        let locations = BookLocations(books: state), store = SyncStorage.ready(SyncRemote(FolderStore(root: shared, isExpected: true)), account: nil), parts = BookParts(engine)
        storage = try XCTUnwrap(store.id)
        scheduler = SyncScheduler(store, locations: locations, mac: "Laptop", signals: Silence()) { _ in throw CancellationError() }
        await scheduler.syncsAutomatically(false)
        let opening = await scheduler.willOpen(folder)
        session = try await BookSession.open(folder, locations: locations, rules: parts.rules, outsideChanges: .watched)
        editing = BookEditing(session, parts, isCopy: true, pictures: nil, facts: nil)
        if await session.question != nil { try await session.answer(.same) }
        id = await scheduler.opened(opening, SyncableBook(session: session, pictures: nil))
    }
    func edit(_ spread: String, _ heading: String) async throws {
        let outcome = await editing.queue.request(EditRequest(basedOn: BookRevision(id: ""), edit: .operations([.heading(spread, heading)]), label: "Heading", ifStale: .apply))
        guard case .applied = outcome else { throw NotSynced(result: "\(outcome)") }
        _ = try await session.save(within: 10)
    }
    /// The first edit of a book of ImageFlow 1.1, once its user has said Convert.
    func convert() async throws { try await session.convert(.convert) }
    func turnOn() async throws { try inSync(await scheduler.turnOn(id, on: storage)) }
    func sync() async throws { try inSync(await scheduler.sync(id)) }
    private func inSync(_ outcome: SyncOutcome) throws { guard case .inSync = outcome.result else { throw NotSynced(result: "\(outcome.result)") } }
    func deleteFromStorage() async throws { try await scheduler.deleteFromRemote(id, after: scheduler.deletionWarning(id, on: storage), on: storage) }
    func end() async {
        editing.end()
        _ = await session.close(within: 10)
        await scheduler.closed(id)
        _ = await scheduler.shutDown()
    }
}

/// The template library of another Mac, with the app's own sync.
@MainActor
private final class OtherLibrary {
    let userData: URL, sync: AppSync, templates: AppTemplates
    init(_ userData: URL, _ setup: DocumentSetup, templatesOf: AppSync) {
        let templates = AppTemplates(userData, engine: setup.engine)
        (self.userData, self.templates) = (userData, templates)
        sync = AppSync(userData, engine: setup.engine, locations: setup.locations, pictures: nil, timing: SyncAppTests.timing) { templates }
        sync.start()
    }
    func choose(_ folder: URL) async throws { try sync.choose(.folder(folder)) }
}
#endif
