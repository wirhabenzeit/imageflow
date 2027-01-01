import XCTest
import ImageFlowBookCore
@testable import ImageFlowBook
@testable import ImageFlowLibrary
@testable import ImageFlowSyncSetup
@testable import ImageFlowUI

/// What the Welcome and Templates windows show and offer, the title that is changed in place, and what the user is asked about a book.
@MainActor
final class LibraryWindowsTests: XCTestCase {
    private func recent(_ id: String, _ path: String, bookID: String? = nil) -> RecentBook {
        RecentBook(id: id, folder: URL(fileURLWithPath: path, isDirectory: true), title: id.capitalized, openedAt: .distantPast, bookID: bookID)
    }
    private func synced(_ id: String, _ path: String? = nil, _ actions: [SyncedBookRow.Action] = [.download, .delete], status: String = "Up to date", needsUser: Bool = false, isBusy: Bool = false) -> SyncedBookRow {
        let folder = path.map { URL(fileURLWithPath: $0, isDirectory: true) }
        return SyncedBookRow(id: id, bookID: id, folder: folder, resolved: folder, title: id.capitalized, place: "Only in “Dropbox”", status: status, needsUser: needsUser, isBusy: isBusy,
                      isOn: nil, actions: actions, listing: nil)
    }

    func testABookIsOneRowWhicheverListHasIt() {
        let recents = [recent("both", "/b/x/Both.imageflow", bookID: "both"), recent("copy", "/b/x/Copy.imageflow", bookID: "both"), recent("gone", "/b/x/Gone.imageflow", bookID: "gone"), recent("lost", "/b/x/Lost.imageflow")]
        let rows = [synced("both", "/b/x/Both.imageflow", [.stop], status: "Changed on two Macs", needsUser: true), synced("gone"), synced("other", "/c/Other.imageflow", [.stop]), synced("far"), synced("coming", nil, [.cancelDownload])]
        let places = ["both": recents[0].folder, "copy": recents[1].folder], books = WelcomeBook.list(recents, at: places, rows) { _ in "yesterday" }
        XCTAssertEqual(books.map(\.id), ["recent:both", "recent:copy", "recent:gone", "recent:lost", "synced:other", "synced:far", "synced:coming"])
        XCTAssertEqual(books.map(\.detail), ["Changed on two Macs", "Opened yesterday", "Not found", "Not found", "Up to date", "Up to date", "Up to date"])
        XCTAssertEqual(books.map(\.isRemote), [false, false, false, false, false, true, true])
        XCTAssertEqual(books.map(\.actions), [
            [.open, .showInFinder, .rename, .manageSync, .remove], [.open, .showInFinder, .rename, .remove],
            // Thrown away here, and still in the storage.
            [.download, .locate, .manageSync, .remove], [.locate, .remove],
            [.open, .showInFinder, .rename, .manageSync], [.download, .manageSync], [.cancelDownload, .manageSync],
        ])
        XCTAssertEqual(books[0].place, "b › x")
        // While nobody has looked yet, no book is said to be missing.
        XCTAssertEqual(WelcomeBook.list(recents, at: nil, []).map(\.isMissing), [false, false, false, false])
    }

    /// One list may have a book by a link to its folder, and the other by the folder.
    func testABookIsOneRowWhicheverWayItsFolderIsWritten() async throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("welcome-" + UUID().uuidString, isDirectory: true), real = work.appendingPathComponent("real/Trip.imageflow", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let link = work.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: work.appendingPathComponent("real"))
        let trip = recent("trip", link.appendingPathComponent("Trip.imageflow").path), places = ["trip": trip.folder], resolved = await WelcomeBook.resolved([trip], at: places)
        let row = synced("trip", try XCTUnwrap(resolved["trip"]).path, [.stop])
        XCTAssertEqual(WelcomeBook.list([trip], at: places, resolved: resolved, [row]).map(\.id), ["recent:trip"])
    }

    func testRenamingInTheWelcomeWindow() {
        let state = WelcomeState()
        var renamed: [String] = [], performed: [WelcomeBook.Action] = []
        state.onRename = { renamed.append($0.title + " → " + $1) }
        state.onPerform = { action, _ in performed.append(action) }
        let here = recent("here", "/b/Here.imageflow")
        state.books = WelcomeBook.list([here, recent("lost", "/b/Lost.imageflow")], at: ["here": here.folder], [])
        XCTAssertFalse(state.perform(.rename, on: "recent:lost"), "it is not there")
        XCTAssertFalse(state.perform(.open, on: "recent:none"))
        for title in ["  ", "Here", " Trip \n"] {
            XCTAssertTrue(state.perform(.rename, on: "recent:here"))
            XCTAssertEqual(state.newTitle, "Here")
            state.newTitle = title
            state.finishRenaming()
            XCTAssertNil(state.renaming)
        }
        XCTAssertEqual(renamed, ["Here → Trip"])
        XCTAssertTrue(state.perform(.open, on: "recent:here"))
        XCTAssertTrue(state.perform(.remove, on: "recent:lost"))
        XCTAssertEqual(performed, [.open, .remove])
        XCTAssertEqual(state.title(of: .sync), "Set Up Sync…")
        state.isSyncSetUp = true
        XCTAssertEqual(state.title(of: .sync), "Synced Books")
    }

    func testTheTitleIsChangedInPlace() {
        let model = SidebarHeaderModel()
        var renamed: [String] = []
        model.rename = { renamed.append($0) }
        (model.title, model.fileName) = (" ", "Summer")
        XCTAssertEqual(model.shownTitle, "Summer")
        model.beginRenaming()
        XCTAssertNil(model.draft, "a book that cannot be edited")
        model.canRename = true
        model.beginRenaming()
        XCTAssertEqual(model.draft, "Summer")
        model.title = "Trip"
        XCTAssertTrue(model.offersFileName)
        model.finishRenaming(model.fileName)
        for draft in ["", "Trip", " Norway ", String(repeating: "x", count: 300)] {
            model.beginRenaming()
            model.draft = draft
            model.finishRenaming()
        }
        XCTAssertEqual(renamed, ["Summer", "Norway", String(repeating: "x", count: 200)])
        model.beginRenaming()
        model.canRename = false
        model.finishRenaming("Late")
        XCTAssertEqual(renamed.count, 3)
        XCTAssertNil(model.draft)
        model.actions = SheetList.Actions(add: true, duplicate: true, delete: true, up: true, down: true, start: true, end: true)
        XCTAssertTrue(SidebarHeaderModel.Action.allCases.allSatisfy(model.allows))
        model.isReadOnly = true
        XCTAssertFalse(SidebarHeaderModel.Action.allCases.contains(where: model.allows))
    }

    // MARK: Templates

    private func template(_ id: String, isBuiltIn: Bool = false, unavailable: String? = nil, manifest: String? = nil) -> LibraryTemplate {
        LibraryTemplate(nil, id: id, hash: id, folder: URL(fileURLWithPath: "/t/" + id), files: manifest.map { ["vendor/manifest.json": Data($0.utf8)] } ?? [:], isBuiltIn: isBuiltIn, unavailable: unavailable)
    }

    func testTheTemplatesThatAreShownAndWhatTheyOffer() {
        let state = TemplatesState()
        var performed: [String] = []
        state.onPerform = { performed.append($0.rawValue + " " + $1.id) }
        XCTAssertNil(state.templates)
        state.show([template("photo-book", isBuiltIn: true), template("travel-map"), template("broken", unavailable: "It is broken.")])
        XCTAssertEqual(state.selected, "photo-book")
        state.search = " MAP travel "
        XCTAssertEqual(state.shown.map(\.id), ["travel-map"])
        XCTAssertEqual(state.selected, "travel-map")
        state.search = "nothing of that name"
        XCTAssertNil(state.current)
        state.search = ""
        XCTAssertEqual([state.own.map(\.id), state.shipped.map(\.id)], [["travel-map", "broken"], ["photo-book"]])
        for template in state.shown { for action in TemplatesState.Action.allCases { state.perform(action, on: template.id) } }
        XCTAssertEqual(performed, ["New Book… photo-book", "Show in Finder photo-book", "Export… photo-book", "New Book… travel-map", "Show in Finder travel-map", "Export… travel-map", "Move to Trash travel-map",
                                   "Show in Finder broken", "Move to Trash broken"])
        state.selected = "broken"
        state.show([template("travel-map")])
        XCTAssertEqual(state.selected, "travel-map", "the one that was selected is gone")
        state.isBusy = true
        XCTAssertFalse(state.perform(.export, on: "travel-map"))
    }

    // MARK: Questions

    /// A button that is not there, as when a sheet is ended without one, decides nothing.
    func testTheAnswersToWhichVersion() {
        let conflict = OutsideChange(id: UUID(), paths: ["project.json", "photos.json", "a.md", "b.md", "c.md"], problem: nil), broken = OutsideChange(id: UUID(), paths: ["project.json"], problem: .unreadable(file: "project.json", reason: "It ends early."))
        for (change, answers) in [(conflict, [SyncQuestion.VersionAnswer.mine, .outside, .later]), (broken, [.mine, .later])] {
            let question = SyncQuestion.versions("Trip", change)
            XCTAssertEqual(question.buttons, answers.map(\.rawValue))
            XCTAssertEqual(question.buttons.indices.map { SyncQuestion.VersionAnswer($0, of: change) }, answers)
            for none in [-1, question.buttons.count, 1000] { XCTAssertEqual(SyncQuestion.VersionAnswer(none, of: change), .later) }
        }
        XCTAssertTrue(SyncQuestion.versions("Trip", conflict).detail.contains("project.json, photos.json, a.md and 2 more"))
        XCTAssertTrue(SyncQuestion.versions("Trip", broken).detail.contains("It ends early."))
    }

    func testWhatIsAskedOfImportsAndOnQuitting() {
        let old = template("travel"), new = template("travel", manifest: #"{"packages":{"d3":"7.0.0"},"licenseNames":{"d3":"ISC"}}"#)
        func asks(_ kind: TemplateImport.Kind, _ current: LibraryTemplate?) -> Bool { SyncQuestion.replacing(TemplateImport(kind: kind, template: new, current: current)) != nil }
        XCTAssertEqual([asks(.new, nil), asks(.newer, old), asks(.same, old), asks(.changed, old), asks(.older, old)], [false, false, false, true, true])
        XCTAssertTrue(SyncQuestion.importing(new).detail.contains("• d3 7.0.0 (ISC)"))
        XCTAssertFalse(SyncQuestion.importing(old).detail.contains("npm"))
        XCTAssertTrue(SyncQuestion.uploading([("Trip", 1), ("Norway", 12)]).detail.hasPrefix("“Trip”: 1 original\n“Norway”: 12 originals\n"))
        XCTAssertEqual([SyncQuestion.exporting("Trip", quits: true).buttons[0], SyncQuestion.exporting("Trip", quits: false).buttons[0]], ["Cancel Export and Quit", "Cancel Export and Close"])
        XCTAssertEqual([1, 2].map { SyncQuestion.downloading($0).message }, ["A book is still downloading.", "2 books are still downloading."])
    }
}
