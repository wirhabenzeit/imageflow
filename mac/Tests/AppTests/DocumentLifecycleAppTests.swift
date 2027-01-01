#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowOpenBook
import ImageFlowUI
import XCTest

/// Tests of books as documents that make saves fail and answer what the user is asked.
///
/// A save fails here because the folder takes no changes. The app says so with a beep, as it does for a user: `NSSound.beep` goes by no port.
@MainActor
class DocumentAppTestCase: AppTestCase {
    private var refusals: [String] = [], locked: Set<URL> = []

    override func setUp() async throws {
        try await super.setUp()
        refusals = AppKitRefusals.all
    }
    /// Also after a test that failed: the books can be written again, and no question keeps one open.
    override func tearDown() async throws {
        // One that was moved has been unlocked where it is now.
        for folder in locked where FileManager.default.fileExists(atPath: folder.path) { try lock(folder, false) }
        for document in controller.books { try await letGo(document) }
        UnsavedSheet.place = nil
        BookDocument.placeOfDuplicate = nil
        XCTAssertEqual(AppKitRefusals.all, refusals, "AppKit wanted to do something with a book by itself")
        try await super.tearDown()
    }

    /// Closes a book whose test has failed: one that cannot be saved would ask, and stay open for all tests that follow.
    func letGo(_ document: BookDocument) async throws {
        guard let window = document.book?.bookWindow, document.problem != nil || window.attachedSheet != nil else { return }
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        try await wait(for: "the question is over") { window.attachedSheet == nil && document.closing == nil && !controller.isQuitting }
        window.performClose(nil)
        try await wait(for: "the book is let go") {
            buttons(window).first { $0.title == "Don’t Save" }?.performClick(nil)
            return !controller.books.contains { $0 === document }
        }
    }
    /// As `open`, with what the controller answers, and without waiting for the window.
    func request(_ folder: URL) async -> (document: BookDocument?, wasOpen: Bool, error: (any Error)?) {
        await withCheckedContinuation { answer in
            controller.openDocument(withContentsOf: folder, display: true) { document, wasOpen, error in answer.resume(returning: (document as? BookDocument, wasOpen, error)) }
        }
    }
    /// An edit from elsewhere than the window: these words after the title.
    func append(_ words: String, _ document: BookDocument) async throws {
        let snapshot = await document.session.current.snapshot
        let before = (try JSONSerialization.jsonObject(with: snapshot.project) as? [String: Any])?["title"] as? String ?? ""
        let edit = EditOperation.setTitle(ExactString(before + " " + words))
        if case .refused(let refusal) = await document.editing.queue.request(EditRequest(basedOn: snapshot.revision, edit: .operations([edit]), label: "Add Line", ifStale: .apply)) { throw EditorError(refusal.message) }
    }
    func title(_ folder: URL) throws -> String { try project(of: folder)["title"] as? String ?? "" }
    func write(_ project: [String: Any], _ folder: URL) throws {
        try JSONSerialization.data(withJSONObject: project, options: .prettyPrinted).write(to: folder.appendingPathComponent("project.json"))
    }
    /// The folder of a book takes no new files, and so no save, or takes them again. Not by its permissions: a run that is stopped here would leave a folder that the next one cannot delete.
    func lock(_ folder: URL, _ isLocked: Bool = true) throws {
        if isLocked { locked.insert(folder) } else { locked.remove(folder) }
        let chmod = Process()
        chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
        chmod.arguments = (isLocked ? ["+a", "everyone deny add_file,add_subdirectory"] : ["-N"]) + [folder.path, folder.appendingPathComponent("texts").path]
        try chmod.run()
        chmod.waitUntilExit()
        XCTAssertEqual(chmod.terminationStatus, 0)
    }
    func move(_ document: BookDocument, to place: URL) async throws {
        let problem: (any Error)? = await withCheckedContinuation { answer in document.move(to: place) { answer.resume(returning: $0) } }
        if let problem { throw problem }
    }

    func saved(_ document: BookDocument) async throws {
        try await wait(for: "the book is saved") { await !document.session.current.hasUnsavedEdits && !document.hasUnsavedEdits && document.problem == nil && document.book?.bookWindow.isDocumentEdited == false }
    }
    func failing(_ document: BookDocument) async throws {
        try await wait(for: "a save that failed") { document.problem != nil && document.book?.bookWindow.isDocumentEdited == true }
    }
    func gone(_ document: BookDocument) async throws { try await wait(for: "the book is closed") { !controller.books.contains { $0 === document } } }

    // The questions about a book are sheets of its window, which no port answers.
    func all<View: NSView>(_ kind: View.Type, in view: NSView?) -> [View] { view.map { ($0 as? View).map { [$0] } ?? $0.subviews.flatMap { all(kind, in: $0) } } ?? [] }
    func buttons(_ window: NSWindow) -> [NSButton] { all(NSButton.self, in: window.attachedSheet?.contentView).filter { !$0.title.isEmpty && !$0.isHidden } }
    func texts(_ window: NSWindow) -> [String] { all(NSTextField.self, in: window.attachedSheet?.contentView).map(\.stringValue) }
    /// Answers the question that is there or comes, and waits until it is taken down.
    func press(_ title: String, _ window: NSWindow) async throws {
        try await wait(for: "the button " + title) { buttons(window).contains { $0.title == title } }
        let sheet = window.attachedSheet
        buttons(window).first { $0.title == title }?.performClick(nil)
        try await wait(for: "the answer is taken") { window.attachedSheet !== sheet }
    }
    func redo(_ bar: MenuBar) throws -> NSMenuItem { try XCTUnwrap(bar.items("Edit").first { $0.action == #selector(BookDocumentWindow.redoBook(_:)) }) }
}

/// A book as a document of the app: opened, saved, moved, changed by other programs, copied and closed, with what the user is asked meanwhile (mac/checks/swift-document.mjs).
@MainActor
final class DocumentLifecycleAppTests: DocumentAppTestCase {
    // MARK: Opening

    func testABookIsOpenedInPlaceAndOnce() async throws {
        let alpha = try starterBook("Alpha"), beta = try starterBook("Beta"), link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: alpha)
        let first = try await open(alpha), session = await first.document.session.current
        XCTAssertEqual([first.document.fileURL?.path, session.snapshot.folder.path], [alpha.path, alpha.path])
        XCTAssertEqual([session.hasUnsavedEdits, first.book.bookWindow.isDocumentEdited, first.document.isDocumentEdited, first.document.hasUnautosavedChanges], [false, false, false, false])
        XCTAssertEqual([first.document.editing.canUndo, first.document.editing.canRedo], [false, false])

        let second = try await open(beta)
        XCTAssertFalse(second.document === first.document)
        for place in [alpha, link] {
            let again = try await open(place)
            XCTAssertTrue(again.document === first.document, place.lastPathComponent)
            XCTAssertTrue(again.book === first.book, "In the window it has")
        }
        XCTAssertEqual(controller.books.count, 2)
        XCTAssertEqual(NSApp.windows.filter { $0 is BookDocumentWindow && $0.isVisible }.count, 2)
    }

    func testTwoRequestsForOneBookAreOneOpeningAndAFolderWithoutABookIsNone() async throws {
        let gamma = try starterBook("Gamma"), empty = folder.appendingPathComponent("Empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        // On the main actor all, where a document cannot leave.
        func asked(_ folder: URL) -> Task<(document: ObjectIdentifier?, wasOpen: Bool, error: (any Error)?), Never> {
            Task {
                let answer = await self.request(folder)
                return (answer.document.map(ObjectIdentifier.init), answer.wasOpen, answer.error)
            }
        }
        let none = asked(empty), first = asked(gamma), second = asked(gamma)
        let (nothing, one, other) = await (none.value, first.value, second.value)
        XCTAssertNil(nothing.document)
        XCTAssertTrue(nothing.error?.localizedDescription.contains("Missing book file") == true, String(describing: nothing.error))
        XCTAssertNotNil(one.document)
        XCTAssertEqual(one.document, other.document)
        XCTAssertEqual([one.wasOpen, other.wasOpen].filter { $0 }.count, 1, "One of them has opened it")
        XCTAssertEqual(controller.books.count, 1)
        let opened = try XCTUnwrap(controller.books.first)
        XCTAssertEqual(one.document, ObjectIdentifier(opened))
        try await ready(opened)
    }

    func testABookThatCannotBeReadOpensOnceItCanAgain() async throws {
        let book = try starterBook(), file = book.appendingPathComponent("project.json"), good = try Data(contentsOf: file)
        try Data(good.prefix(good.count / 2)).write(to: file)
        let broken = await request(book)
        XCTAssertNil(broken.document)
        XCTAssertNotNil(broken.error)
        XCTAssertEqual(controller.books.count, 0)
        try good.write(to: file)
        let (document, _) = try await open(book)
        XCTAssertEqual(document.shownTitle, "Along the coast")
    }

    // MARK: Saving

    func testAnEditShowsTheDotAndIsSavedAndUndoneInTheBook() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), window = book.bookWindow, bar = menus(window)
        try await append("first edit", document)
        try await wait(for: "the dot") { window.isDocumentEdited }
        XCTAssertFalse(document.isDocumentEdited, "AppKit is told nothing of it")
        try await saved(document)
        XCTAssertTrue(try title(folder).hasSuffix("first edit"))
        let modified = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: folder.path)[.modificationDate] as? Date)
        try await wait(for: "AppKit knows the date of the folder") { abs(document.fileModificationDate?.timeIntervalSince(modified) ?? 1) < 0.001 }

        XCTAssertEqual(try bar.undo().title, "Undo Add Line")
        XCTAssertFalse(try bar.isOffered(redo(bar)))
        try bar.choose(bar.undo())
        try await wait(for: "undone on the disk") { try !title(folder).hasSuffix("first edit") }
        try await wait(for: "the menu follows") { try bar.undo().title == "Undo" && !bar.isOffered(bar.undo()) && redo(bar).title == "Redo Add Line" }
        try bar.choose(redo(bar))
        try await wait(for: "done again on the disk") { try title(folder).hasSuffix("first edit") }
    }

    func testUndoWhileTextIsTypedIsAboutThatText() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), window = book.bookWindow, bar = menus(window)
        try await append("first edit", document)
        try await saved(document)
        let field = NSTextField(string: "")
        window.contentView?.addSubview(field)
        window.makeFirstResponder(field)
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertFalse(try bar.isOffered(bar.undo()), "Nothing is typed yet")
        editor.insertText("word", replacementRange: editor.selectedRange())
        XCTAssertTrue(try bar.isOffered(bar.undo()))
        XCTAssertFalse(try bar.undo().title.contains("Add Line"))
        try bar.choose(bar.undo())
        XCTAssertEqual(editor.string, "")
        XCTAssertFalse(try bar.isOffered(bar.undo()))
        try bar.choose(redo(bar))
        XCTAssertEqual(editor.string, "word")
        window.makeFirstResponder(nil)
        field.removeFromSuperview()
        XCTAssertEqual(try bar.undo().title, "Undo Add Line")
        XCTAssertTrue(try title(folder).hasSuffix("first edit"))
    }

    func testTheCommandsAppKitWouldCarryOutItselfAreOff() async throws {
        let folder = try starterBook(), (_, book) = try await open(folder), bar = menus(book.bookWindow)
        let off = ["lockDocument:", "unlockDocument:", "browseDocumentVersions:", "duplicateDocument:", "revertDocumentToSaved:", "saveDocumentAs:", "saveDocumentTo:", "moveDocumentToUbiquityContainer:",
                   "printDocument:", "runPageLayout:", "saveDocumentToPDF:", "shareUbiquitousDocument:"]
        for name in off { XCTAssertFalse(bar.isOffered(NSMenuItem(title: "", action: Selector((name)), keyEquivalent: "")), name) }
        for name in ["saveDocument:", "renameDocument:", "moveDocument:", "performClose:"] { XCTAssertTrue(bar.isOffered(NSMenuItem(title: "", action: Selector((name)), keyEquivalent: "")), name) }
        // The Finder's Print, also of a book that is not open.
        let printed = try starterBook("Printed")
        for file in [folder, printed] { XCTAssertEqual(delegate.application(NSApp, printFiles: [file.path], withSettings: [:], showPrintPanels: false), .printingCancelled) }
        XCTAssertEqual(controller.books.count, 1)
    }

    func testABookThatCannotBeSavedSaysSoUntilItCan() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), bar = menus(book.bookWindow), before = try title(folder)
        try lock(folder)
        try await append("edit on a locked disk", document)
        try await failing(document)
        XCTAssertNotNil(book.statusText.range(of: "not saved.*cannot be changed", options: [.regularExpression, .caseInsensitive]), book.statusText)
        book.report("Something else")
        try await append("another", document)
        XCTAssertTrue(book.statusText.contains("not saved"), "It stands before other messages: " + book.statusText)
        // Save does not wait for the session, which tries again by itself in 2 s and then ever later.
        try lock(folder, false)
        try bar.choose("File", "Save")
        try await saved(document)
        XCTAssertFalse(book.statusText.contains("not saved"), book.statusText)
        XCTAssertEqual(try title(folder), before + " edit on a locked disk another")
    }

    func testRevertDropsWhatWasNotSavedAndGoesBackToWhatWasOpened() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), bar = menus(book.bookWindow), opened = try title(folder)
        XCTAssertFalse(try bar.offers("File", "Revert To", "Version on Disk"), "Nothing is unsaved")
        try await append("saved", document)
        try await saved(document)
        try lock(folder)
        try await append("not saved", document)
        try await failing(document)
        try bar.choose("File", "Revert To", "Version on Disk")
        try await wait(for: "the version on the disk") { document.title == opened + " saved" && !document.hasUnsavedEdits }
        try lock(folder, false)

        try bar.choose("File", "Revert To", "Last Opened…")
        try await press("Cancel", book.bookWindow)
        try bar.choose("File", "Revert To", "Last Opened…")
        try await press("Restore", book.bookWindow)
        try await wait(for: "the book as it was opened") { try title(folder) == opened }
        XCTAssertEqual(document.title, opened)
        try await wait(for: "Undo is offered") { try bar.isOffered(bar.undo()) }
        try bar.choose(bar.undo())
        try await wait(for: "Undo brings it back") { try title(folder) == opened + " saved" }
    }

    func testAColourThatWaitsForItsPauseIsSavedAndClosedWithTheBook() async throws {
        let folder = folder.appendingPathComponent("Colours.imageflow", isDirectory: true)
        try FileManager.default.copyItem(at: Self.repository.appendingPathComponent("sample/typography"), to: folder)
        try convert(folder)
        let (document, book) = try await open(folder)
        func type(_ colour: String) -> Bool { book.inspector.sections.parameters.beginTyping(key: "accent", text: colour) || book.sidebar.model.settings.beginTyping(key: "accent", text: colour) }
        func accent() throws -> String? { (try project(of: folder)["params"] as? [String: Any])?["accent"] as? String }
        try await wait(for: "the settings") { type("#0a5c36") }
        try await save(document)
        XCTAssertEqual(try accent(), "#0a5c36")
        try await wait(for: "the settings again") { type("#123456") }
        try await close(document)
        XCTAssertEqual(try accent(), "#123456")
    }

    // MARK: Moving and copying

    func testABookIsFollowedToItsNewPlaceWithTheEditThatWaits() async throws {
        let place = try starterBook("Alpha"), (document, book) = try await open(place), renamed = folder.appendingPathComponent("Renamed.imageflow"), elsewhere = folder.appendingPathComponent("Elsewhere.imageflow")
        try await append("edit before the move", document)
        try await move(document, to: renamed)
        try await saved(document)
        let moved = await document.session.current.snapshot.folder
        XCTAssertEqual([document.fileURL?.path, moved.path], [renamed.path, renamed.path])
        XCTAssertTrue(book.bookWindow.title.hasSuffix("edit before the move"), "The title is the book’s and not the file’s")
        XCTAssertTrue(try title(renamed).hasSuffix("edit before the move"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: place.path))

        let other = Process()
        (other.executableURL, other.arguments) = (URL(fileURLWithPath: "/bin/mv"), [renamed.path, elsewhere.path])
        try other.run()
        try await wait(for: "the book is followed") { await document.session.current.snapshot.folder.path == elsewhere.path && document.fileURL?.path == elsewhere.path }
        try await append("edit after the move", document)
        try await saved(document)
        XCTAssertTrue(try title(elsewhere).hasSuffix("edit after the move"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamed.path))
    }

    func testADuplicateHasTheLastEditAndIsABookOfItsOwn() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), copy = self.folder.appendingPathComponent("Second.imageflow")
        // The panel of this command asks no port: checks answer it here.
        BookDocument.placeOfDuplicate = nil
        try menus(book.bookWindow).choose("File", "Duplicate…")
        try await wait(for: "it is cancelled") { !document.isDuplicating }
        XCTAssertEqual(controller.books.count, 1)

        try await append("for both", document)
        BookDocument.placeOfDuplicate = (copy, true)
        try menus(book.bookWindow).choose("File", "Duplicate…")
        try await wait(for: "the copy is open, and its window, which comes after it") { controller.books.contains { $0.fileURL?.path == copy.path && $0.book != nil } }
        let second = try await ready(XCTUnwrap(controller.books.first { $0.fileURL?.path == copy.path })).document
        XCTAssertEqual(second.title, "Second", "It is called as its file is")
        XCTAssertNotEqual(try project(of: copy)["bookId"] as? String, try project(of: folder)["bookId"] as? String)
        try await saved(document)
        XCTAssertTrue(try title(folder).hasSuffix("for both"))
        try await append("alone", second)
        try await saved(second)
        XCTAssertFalse(try title(folder).contains("alone"))
        XCTAssertEqual(try (project(of: copy)["spreads"] as? [Any])?.count, try (project(of: folder)["spreads"] as? [Any])?.count)
    }

    // MARK: Other programs

    func testAnotherProgramThatCoordinatesReadsTheEditThatWaitsAndIsRead() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), text = "Written by another program.\n"
        try await append("edit for a reader", document)
        let read = try await Task.detached { () -> String? in
            var problem: NSError?, contents: String?
            NSFileCoordinator().coordinate(readingItemAt: folder, options: [], error: &problem) { contents = try? String(contentsOf: $0.appendingPathComponent("project.json"), encoding: .utf8) }
            if let problem { throw problem }
            return contents
        }.value
        XCTAssertTrue(read?.contains("edit for a reader") == true)

        try await Task.detached {
            var problem: NSError?
            NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: &problem) { try? Data(text.utf8).write(to: $0.appendingPathComponent("texts/notebook.md")) }
            if let problem { throw problem }
        }.value
        try await append("edit beside another program", document)
        try await wait(for: "the text is taken in") { await document.session.current.snapshot.documents["texts/notebook.md"] == Data(text.utf8) }
        try await saved(document)
        XCTAssertNil(document.problem)
        XCTAssertNil(book.bookWindow.attachedSheet)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("texts/notebook.md"), encoding: .utf8), text)
        XCTAssertTrue(try title(folder).hasSuffix("edit beside another program"))
    }

    func testWhatAnotherProgramWritesIsShownInALinkedTextToo() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), original = self.folder.appendingPathComponent("Day.md")
        try Data("We left early.\n".utf8).write(to: original)
        let taken = try await document.editing.importFiles([original.path], mode: .link, dragged: []), id = try XCTUnwrap(taken.sources.first)
        func shown() async -> String? { await document.editing.pictures?.linked()["markdown:" + id]?.contents.map { String(decoding: $0, as: UTF8.self) } }
        try await wait(for: "the text of the original") { await shown() == "We left early.\n" }
        try await saved(document)
        XCTAssertEqual(((try project(of: folder)["texts"] as? [String: Any])?[id] as? [String: Any])?["linked"] as? [String: String], ["name": "Day.md"])
        try Data("We left late.\n".utf8).write(to: original)
        try await wait(for: "the text as it is now") { await shown() == "We left late.\n" }

        var other = try project(of: folder)
        other["title"] = "From outside"
        try write(other, folder)
        try await wait(for: "the title from outside") { book.bookWindow.title == "From outside" }
        XCTAssertFalse(document.hasUnsavedEdits)
        XCTAssertNil(book.bookWindow.attachedSheet, "Nobody is asked, as nothing was unsaved")
    }

    func testAnotherVersionBesideUnsavedEditsIsAskedAbout() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), window = book.bookWindow
        func differ(_ mine: String, _ theirs: String) async throws {
            try await append(mine, document)
            var other = try project(of: folder)
            other["title"] = theirs
            try write(other, folder)
            try await wait(for: "the question") { window.attachedSheet != nil }
            XCTAssertEqual(buttons(window).map(\.title).sorted(), ["Decide Later", "Keep My Version", "Use Version on Disk"])
            XCTAssertTrue(book.statusText.contains("not saved"), book.statusText)
            guard case .unresolvedConflict? = document.problem else { return XCTFail(String(describing: document.problem)) }
        }
        try await differ("mine", "Theirs")
        try await press("Decide Later", window)
        try await wait(for: "it is put off") { document.versionQuestion == nil }
        XCTAssertEqual(try title(folder), "Theirs", "Nothing is written before it is decided")
        XCTAssertTrue(window.isDocumentEdited)
        document.askForVersion()
        try await press("Keep My Version", window)
        try await saved(document)
        XCTAssertEqual(try title(folder), "Along the coast mine")

        try await differ("again", "Theirs again")
        try await press("Use Version on Disk", window)
        try await wait(for: "the version on the disk") { document.title == "Theirs again" && document.problem == nil }
        try await wait(for: "Undo is offered") { document.editing.canUndo }
        document.undo()
        try await wait(for: "Undo brings mine back") { try title(folder) == "Along the coast mine again" }
    }

    func testABookThatBecomesUnreadableIsKeptAsItWasSeen() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), window = book.bookWindow, file = folder.appendingPathComponent("project.json"), good = try Data(contentsOf: file)
        // Half written, and whole a moment later: nobody is asked.
        try Data(good.prefix(100)).write(to: file)
        try await wait(for: "the problem") { document.problem != nil }
        XCTAssertEqual([window.isDocumentEdited, window.attachedSheet == nil], [true, true], "The book in memory is the only good one")
        try good.write(to: file)
        try await wait(for: "it can be read again") { document.problem == nil && !window.isDocumentEdited }
        try await Task.sleep(for: .seconds(3.5))
        XCTAssertNil(window.attachedSheet)

        try Data(good.prefix(100)).write(to: file)
        try await wait(for: "the question") { window.attachedSheet != nil }
        XCTAssertEqual(buttons(window).map(\.title).sorted(), ["Decide Later", "Keep My Version"], "There is no other version to use")
        try await press("Keep My Version", window)
        try await saved(document)
        XCTAssertEqual(try title(folder), "Along the coast")
        XCTAssertEqual(try (project(of: folder)["spreads"] as? [Any])?.count, try (XCTUnwrap(JSONSerialization.jsonObject(with: good) as? [String: Any])["spreads"] as? [Any])?.count)
    }

    func testABookThatAnotherProgramDeletesIsRescuedByACopy() async throws {
        let folder = try starterBook("Delta"), (document, book) = try await open(folder), window = book.bookWindow, rescued = self.folder.appendingPathComponent("Rescued.imageflow")
        try await append("edit of a lost book", document)
        try await saved(document)
        try await Task.detached {
            var problem: NSError?
            NSFileCoordinator().coordinate(writingItemAt: folder, options: .forDeleting, error: &problem) { try? FileManager.default.removeItem(at: $0) }
            if let problem { throw problem }
        }.value
        try await wait(for: "the book is missing") { if case .missing? = document.problem { window.isDocumentEdited } else { false } }
        window.performClose(nil)
        UnsavedSheet.place = rescued
        try await press("Save a Copy…", window)
        // The photos are gone with the folder, which is said.
        try await press("OK", window)
        try await gone(document)
        XCTAssertTrue(try title(rescued).hasSuffix("edit of a lost book"))
    }

    // MARK: Closing with what cannot be saved

    func testClosingAsksOnceAndCancelKeepsTheBookUntilTryAgainSavesIt() async throws {
        let folder = try starterBook("Alpha"), (document, book) = try await open(folder), window = book.bookWindow
        try lock(folder)
        try await append("edit that fails", document)
        try await failing(document)
        window.performClose(nil)
        try await wait(for: "the question") { window.attachedSheet != nil }
        XCTAssertEqual(buttons(window).map(\.title).sorted(), ["Cancel", "Don’t Save", "Save a Copy…", "Try Again"])
        XCTAssertTrue(texts(window).contains { $0.contains("“Alpha") }, texts(window).description)
        XCTAssertNotNil(document.closing)
        try await press("Cancel", window)
        try await wait(for: "the book goes on") { document.closing == nil && document.takesInput }
        XCTAssertTrue(window.isDocumentEdited)
        XCTAssertTrue(window.isVisible)
        try await append("edit after Cancel", document)

        window.performClose(nil)
        try await press("Try Again", window)
        try await wait(for: "it asks again") { window.attachedSheet != nil }
        try lock(folder, false)
        try await press("Try Again", window)
        try await gone(document)
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(try title(folder).hasSuffix("edit that fails edit after Cancel"))
    }

    func testSaveACopyHasTheEditAndTheBookHasNot() async throws {
        let folder = try starterBook("Alpha"), taken = try starterBook("Taken"), (document, book) = try await open(folder), window = book.bookWindow, copy = self.folder.appendingPathComponent("Copy.imageflow")
        try lock(folder)
        try await append("edit for the copy", document)
        try await failing(document)
        window.performClose(nil)
        UnsavedSheet.place = taken
        try await press("Save a Copy…", window)
        try await wait(for: "the reason why not") { texts(window).contains { $0.hasPrefix("The copy of") } }
        UnsavedSheet.place = copy
        try await press("Save a Copy…", window)
        try await gone(document)
        XCTAssertTrue(try title(copy).hasSuffix("edit for the copy"))
        XCTAssertEqual([try title(folder), try title(taken)], ["Along the coast", "Along the coast"])
    }

    func testDontSaveDropsTheEdit() async throws {
        let folder = try starterBook("Alpha"), (document, book) = try await open(folder)
        try lock(folder)
        try await append("edit to drop", document)
        try await failing(document)
        book.bookWindow.performClose(nil)
        try await press("Don’t Save", book.bookWindow)
        try await gone(document)
        try lock(folder, false)
        XCTAssertEqual(try title(folder), "Along the coast")
        let next = try await open(folder)
        XCTAssertFalse(next.document === document)
        XCTAssertEqual([next.document.title, next.book.bookWindow.isDocumentEdited.description], ["Along the coast", "false"])
    }

    func testABookThatIsAskedForWhileItClosesOpensAgain() async throws {
        let folder = try starterBook("Alpha"), (document, book) = try await open(folder), window = book.bookWindow
        try lock(folder)
        try await append("edit before opening again", document)
        try await failing(document)
        window.performClose(nil)
        try await wait(for: "the question") { window.attachedSheet != nil }
        let again = Task { await request(folder) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.books.count, 1)
        XCTAssertTrue(window.isVisible)
        try lock(folder, false)
        try await press("Try Again", window)
        let next = await again.value
        XCTAssertNotNil(next.document)
        XCTAssertFalse(next.document === document, "Another window: the first was closed")
        try await ready(XCTUnwrap(next.document))
        XCTAssertEqual(controller.books.count, 1)
        XCTAssertTrue(try title(folder).hasSuffix("edit before opening again"))
    }

    // MARK: Quitting

    /// Only as far as a Cancel: the tests end with the app. That it ends is of mac/checks.
    func testQuittingThatIsCancelledKeepsTheBooksAndOpensWhatWasAskedFor() async throws {
        let alpha = try starterBook("Alpha"), beta = try starterBook("Beta"), third = try starterBook("Third"), first = try await open(alpha), second = try await open(beta), window = second.book.bookWindow
        try lock(beta)
        try await append("edit that keeps the app open", second.document)
        try await failing(second.document)
        try await append("edit beside it", first.document)
        let quits = Task { await controller.quit() }
        try await wait(for: "the question") { window.attachedSheet != nil }
        XCTAssertTrue(controller.isQuitting)
        let asked = Task { await request(third) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.books.count, 2, "Nothing opens while the app quits")
        try await press("Cancel", window)
        let isQuit = await quits.value
        XCTAssertFalse(isQuit)
        XCTAssertFalse(controller.isQuitting)
        let opened = await asked.value
        try await ready(XCTUnwrap(opened.document))
        XCTAssertEqual(controller.books.count, 3)
        XCTAssertTrue(window.isDocumentEdited)
        try await append("edit after a refused quit", first.document)
        try await saved(first.document)
        XCTAssertTrue(try title(alpha).hasSuffix("edit beside it edit after a refused quit"))
        try lock(beta, false)
        try await save(second.document)
        XCTAssertTrue(try title(beta).hasSuffix("edit that keeps the app open"))
    }
}
#endif
