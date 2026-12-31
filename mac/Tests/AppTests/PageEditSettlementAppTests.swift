#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowAgentTools
import ImageFlowPageChannel
import XCTest

/// An edit of the page whose answer does not come back (#787): it is made once however often the page asks, and until the page knows, the book is neither saved nor closed
/// without a word, and an agent waits. The page's side alone is in tests/page-edit-settlement.test.ts.
@MainActor
final class PageEditSettlementAppTests: AppTestCase {
    /// The book gets the edit and the page no answer, not even to its second question.
    func testAnEditWhoseReplyIsLostIsInTheBookOnce() async throws {
        let (folder, document, book) = try await opened(), number = await document.session.current.number
        try await edits(.unanswered, book)
        book.performEditBarAction("turn", ["by": .number(90)])
        try await wait(for: "the page does not know") { book.pageUnconfirmed == "Photo rotated right" }
        XCTAssertTrue(book.pageHasEdits)
        XCTAssertTrue(book.isUserAtWork)
        guard case .busy(let what) = await WindowForAgents(document).state() else { return XCTFail("An agent would go on") }
        XCTAssertEqual(what, "confirming the change “Photo rotated right”")
        let made = await document.session.current.number
        XCTAssertEqual(made, number + 1)

        try await edits(.answered, book)
        try await save(document)
        XCTAssertNil(book.pageUnconfirmed)
        XCTAssertFalse(book.pageHasEdits)
        XCTAssertEqual(try hero(folder)["rotation"] as? Double, 90)
        let after = await document.session.current.number
        XCTAssertEqual(after, made, "It was not made again")
        document.undo()
        try await wait(for: "it is undone") { !document.editing.canUndo && document.editing.canRedo }
        try await save(document)
        XCTAssertNil(try hero(folder)["rotation"])
    }

    /// Neither edit nor question comes to the book: it says so instead of saving without it, and has the edit once they come.
    func testAnEditThatDidNotComeToTheBookIsNotSavedOverAndMadeLater() async throws {
        let (folder, document, book) = try await opened(), user = Answers()
        user.button = .alertThirdButtonReturn
        try await edits(.lost, book)
        book.performEditBarAction("turn", ["by": .number(90)])
        try await wait(for: "the page does not know") { book.pageUnconfirmed != nil }
        try await user.whileAsked {
            for times in 1...2 {
                do { XCTFail("Saved: \(try await save(document))") } catch { XCTAssertEqual((error as? CocoaError)?.code, .userCancelled) }
                try await wait(for: "the user is asked") { user.alerts.count == times }
            }
        }
        XCTAssertEqual(user.alerts.last, "ImageFlow could not confirm the change “Photo rotated right”.")
        XCTAssertTrue(book.pageHasEdits, "Cancel leaves it as it is")
        XCTAssertFalse(document.editing.canUndo)

        try await edits(.answered, book)
        try await save(document)
        XCTAssertEqual(try hero(folder)["rotation"] as? Double, 90)
        document.undo()
        try await wait(for: "it is undone") { !document.editing.canUndo && document.editing.canRedo }
    }

    /// The window stays open and asks; without the edit it then closes.
    func testABookIsClosedWithoutAnEditThatTheUserGivesUp() async throws {
        let (folder, document, book) = try await opened(), user = Answers()
        try await edits(.lost, book)
        book.performEditBarAction("turn", ["by": .number(90)])
        try await wait(for: "the page does not know") { book.pageUnconfirmed != nil }
        user.button = .alertSecondButtonReturn
        try await user.whileAsked {
            book.bookWindow.performClose(nil)
            try await wait(for: "the user has given it up") { user.alerts.count == 1 && !book.pageHasEdits }
        }
        try await wait(for: "the closing has ended") { document.closing == nil }
        XCTAssertTrue(controller.books.contains { $0 === document }, "Closed before the user had answered")
        XCTAssertNil(book.pageUnconfirmed)
        try await close(document)
        XCTAssertNil(try hero(folder)["rotation"])
    }

    /// A page that hangs cannot give anything up: another one takes its place.
    func testAPageThatDoesNotAnswerIsReplaced() async throws {
        let (_, document, book) = try await opened(), page = try XCTUnwrap(book.page)
        try await edits(.lost, book)
        book.performEditBarAction("turn", ["by": .number(90)])
        try await wait(for: "the page does not know") { book.pageUnconfirmed != nil }
        _ = try await evaluate("(setTimeout(() => { for (const end = Date.now() + 12000; Date.now() < end;); }, 0), 'true')", book)
        book.editorBridge.discardEdits()
        try await wait(for: "another page", within: 60) { book.page !== page && book.page?.isConnected == true && isLive(book) }
        XCTAssertFalse(book.pageHasEdits)
        XCTAssertNil(book.pageUnconfirmed)
        try await openCrop(book)
        book.performEditBarAction("turn", ["by": .number(90)])
        try await wait(for: "the new page edits") { document.editing.canUndo }
    }

    /// With the page goes what it knew of its edits. The user is told, and nothing waits for it.
    func testAPageThatEndsWithAnEditOnItsWayIsSaidAndHoldsUpNothing() async throws {
        let (_, document, book) = try await opened(), page = try XCTUnwrap(book.page)
        try await edits(.lost, book)
        book.performEditBarAction("turn", ["by": .number(90)])
        try await wait(for: "the page does not know") { book.pageUnconfirmed != nil }
        page.pageEnded()
        XCTAssertFalse(book.pageHasEdits)
        XCTAssertNil(book.pageUnconfirmed)
        XCTAssertEqual(book.notices.notice?.text, "The editor ended before the book confirmed your last change “Photo rotated right”. Look at the sheet: the change may be missing.")
        guard case .free = await WindowForAgents(document).state() else { return XCTFail("An agent waits for a page that is gone") }
        try await close(document)
    }

    /// What the app answers to the messages themselves. A caption is worked out from the book as it is, which is another one the second time.
    func testAnOperationIDCountsOnceForCaptionsToo() async throws {
        let (_, document, book) = try await opened(), number = await document.session.current.number
        let photo = try await onPage("one.project.spreads.find(({ id }) => id === 'coast').boxes.hero.photo", book), layout = try await onPage("one.project.spreads.find(({ id }) => id === 'coast').definition", book)
        func caption(_ id: String, _ text: String, before: String = "Northern lights over the fjord, Senja", _ more: String = "") async throws -> String {
            try await evaluate("""
            window.__imageflowChannel.request('saveCaption', { operationId: '\(id)', photo: '\(photo)', caption: '\(text)', before: '\(before)', spread: 'coast', layout: '\(layout)', box: 'hero', ofPhoto: true\(more) })
              .then(({ outcome, code }) => outcome + ' ' + (code ?? ''))
            """, book)
        }
        let first = try await caption("one", "A peak"), made = await document.session.current.number
        XCTAssertEqual(first, "applied ")
        XCTAssertGreaterThan(made, number)
        for more in ["", ", answerOnly: true"] {
            let again = try await caption("one", "A peak", more)
            XCTAssertEqual(again, "applied ")
        }
        let missed = try await caption("two", "Another", before: "A peak", ", answerOnly: true"), late = try await caption("two", "Another", before: "A peak"), other = try await caption("one", "Another", before: "A peak")
        XCTAssertEqual([missed, late, other], ["refused NOT_MADE", "refused NOT_MADE", "refused OPERATION_ID_REUSED"])
        let after = await document.session.current.number
        XCTAssertEqual(after, made)
        document.undo()
        try await wait(for: "one step takes it back") { !document.editing.canUndo && document.editing.canRedo }
    }

    /// A field of the Inspector that has not been entered is told to agents by its name, as it is entered before the book is saved.
    func testAFieldOfTheInspectorIsNamedToAgents() async throws {
        let (_, document, book) = try await opened(), form = book.inspector.sections.parameters
        try await select(".cover", book)
        try await wait(for: "the setting") { form.isEnabled && form.visibleFieldKeys.contains("frontFlapText") }
        XCTAssertTrue(form.beginTyping(key: "frontFlapText", text: "Typed"))
        guard case .editing(let editor) = await WindowForAgents(document).state() else { return XCTFail("An agent would go on") }
        XCTAssertEqual(editor.label, "Inspector")
        XCTAssertEqual(editor.field, book.inspector.uncommittedParameter?.field.label)
        XCTAssertNotNil(editor.field)
        try await save(document)
        guard case .free = await WindowForAgents(document).state() else { return XCTFail("It is entered") }
    }
}

private extension PageEditSettlementAppTests {
    /// What becomes of the page's edits: `lost` does not come to the app, and of `unanswered` the reply does not come back. The page is told at once what it would say after 30 s.
    enum Way: String { case answered, lost, unanswered }
    func edits(_ way: Way, _ book: BookWindowController) async throws {
        _ = try await evaluate("""
        (() => { const channel = window.__imageflowChannel, request = window.__request ??= channel.request, late = () => { throw Object.assign(new Error('No answer.'), { code: 'timeout' }); };
          channel.request = (kind, ...rest) => '\(way.rawValue)' === 'answered' || kind !== 'requestEdit' ? request.call(channel, kind, ...rest)
            : '\(way.rawValue)' === 'lost' ? Promise.resolve().then(late) : request.call(channel, kind, ...rest).then(late);
          return 'true'; })()
        """, book)
    }

    /// The starter book, with the crop of the photo on `coast` open.
    func opened() async throws -> (folder: URL, document: BookDocument, book: BookWindowController) {
        let folder = try starterBook(), (document, book) = try await open(folder)
        try await select("coast", book)
        try await openCrop(book)
        return (folder, document, book)
    }
    func isLive(_ book: BookWindowController) -> Bool { book.pending == nil && book.active == book.requested && book.browser?.alphaValue == 1 }
    func select(_ id: String, _ book: BookWindowController) async throws {
        try await wait(for: "the sheets on the canvas") { !book.canvas.document.sheetFrames.isEmpty && book.canvas.document.sheetFrames.count == book.sidebar.state?.ids.count }
        book.choose(try XCTUnwrap(book.sidebar.state?.ids.firstIndex(of: id), id))
        try await wait(for: id + " in the page and the panels", within: 60) {
            isLive(book) && book.selectedSpread == id && book.inspector.sections.parameters.state.spreadId == id && book.inspector.layoutPicker.state.spreadId == id
        }
    }
    func openCrop(_ book: BookWindowController) async throws {
        let contents = book.inspector.sections.contents
        try await wait(for: "the row of a photo") { contents.items.contains { $0.kind == .content(.photo) } }
        contents.onSelect?(try XCTUnwrap(contents.items.first { $0.kind == .content(.photo) }))
        try await wait(for: "the crop is open") { book.editBarState.kind == .crop }
    }
    func evaluate(_ script: String, _ book: BookWindowController) async throws -> String { try await book.engine.evaluate(XCTUnwrap(book.browser), script) ?? "" }
    func onPage(_ script: String, _ book: BookWindowController) async throws -> String { try await evaluate("window.__imageflowSheetTest.book().then((one) => \(script))", book) }
    func hero(_ folder: URL) throws -> [String: Any] {
        let coast = (try project(of: folder)["spreads"] as? [[String: Any]])?.first { $0["id"] as? String == "coast" }
        return try XCTUnwrap((coast?["boxes"] as? [String: Any])?["hero"] as? [String: Any])
    }
}
#endif
