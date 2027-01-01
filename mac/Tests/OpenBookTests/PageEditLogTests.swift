import XCTest
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowPageChannel
@testable import ImageFlowOpenBook

/// An edit of the page is made once, however often and however late it is asked for (#787, #807). tests/page-edit-settlement.test.ts has the page's side.
@MainActor
final class PageEditLogTests: OpenBookTestCase {
    /// Asks a log, and counts what it has made. An edit whose label is in `slow` is not answered until it is let go.
    @MainActor private final class Page {
        let log: PageEditLog
        var made: [String] = [], slow: Set<String> = [], held: [String: CheckedContinuation<Void, Never>] = [:]
        init(limit: Int = 100) { log = PageEditLog(limit: limit) }

        func edit(_ id: String, _ label: String, isQuestion: Bool = false) -> PageEdit {
            .operations(AppAsksRequestEdit(operationId: id, basedOn: "r1", operations: [], label: label, answerOnly: isQuestion ? true : nil))
        }
        func send(_ id: String, _ label: String, isQuestion: Bool = false) -> PageEditLog.Reply {
            log.reply(to: edit(id, label, isQuestion: isQuestion)) { [self] in
                made.append(label)
                if slow.contains(label) { await withCheckedContinuation { held[label] = $0 } }
                return PageEditAnswer(outcome: "applied", label: label)
            }
        }
        /// The label of the edit it is the answer of, or why there is none.
        func ask(_ id: String, _ label: String, isQuestion: Bool = false) async -> String? {
            switch send(id, label, isQuestion: isQuestion) {
            case .answer(let answer): await answer.value.label
            case .refused(let code, _): code
            }
        }
        func letGo(_ label: String) async {
            while held[label] == nil { await Task.yield() }
            held.removeValue(forKey: label)?.resume()
        }
    }

    func testAnEditThatComesAgainGetsTheFirstAnswer() async {
        let page = Page()
        page.slow = ["One"]
        let first = page.send("p/1", "One"), second = page.send("p/1", "One"), question = page.send("p/1", "One", isQuestion: true)
        await page.letGo("One")
        for reply in [first, second, question, page.send("p/1", "One"), page.send("p/1", "", isQuestion: true)] {
            guard case .answer(let answer) = reply else { return XCTFail("\(reply)") }
            let label = await answer.value.label
            XCTAssertEqual(label, "One")
        }
        let other = await page.ask("p/1", "Another")
        XCTAssertEqual(other, PageEditLog.reused)
        XCTAssertEqual(page.made, ["One"])
    }

    func testAnEditThatDidNotComeInItsTurnIsNotMade() async {
        let page = Page()
        // The first one is lost, another one is made, and the page asks what became of the first. Then it comes after all.
        var answers = [await page.ask("p/2", "Two"), await page.ask("p/1", "One", isQuestion: true), await page.ask("p/1", "One")]
        // A question for the newest one, which did not come either.
        answers += [await page.ask("p/3", "Three", isQuestion: true), await page.ask("p/3", "Three"), await page.ask("p/4", "Four")]
        XCTAssertEqual(answers, ["Two", PageEditLog.notMade, PageEditLog.notMade, PageEditLog.notMade, PageEditLog.notMade, "Four"])
        XCTAssertEqual(page.made, ["Two", "Four"])
    }

    func testAnswersAreGivenUpAndTheirEditsAreNotMadeAgain() async {
        let page = Page(limit: 3)
        page.slow = ["1"]
        let slow = page.send("p/1", "1")
        for n in 2...1000 { _ = await page.ask("p/\(n)", "\(n)") }
        XCTAssertEqual(page.log.count, 4, "the last three, and the one that is still being made")
        let again = page.send("p/1", "1")
        await page.letGo("1")
        for reply in [slow, again] {
            guard case .answer(let answer) = reply else { return XCTFail("\(reply)") }
            let label = await answer.value.label
            XCTAssertEqual(label, "1")
        }
        XCTAssertEqual(page.log.count, 3)
        for n in 2...998 {
            let answers = [await page.ask("p/\(n)", "\(n)"), await page.ask("p/\(n)", "\(n)", isQuestion: true)]
            XCTAssertEqual(answers, [PageEditLog.answered, PageEditLog.answered])
        }
        let last = await page.ask("p/1000", "1000")
        XCTAssertEqual(last, "1000")
        XCTAssertEqual(page.made, (1...1000).map(String.init))
        XCTAssertEqual(page.log.count, 3)
    }

    func testAPageThatIsLoadedAnewNumbersFromOne() async {
        let page = Page()
        page.slow = ["Old"]
        let old = page.send("old/1", "Old"), new = await page.ask("new/1", "New")
        XCTAssertEqual(new, "New")
        // The end of an edit of the old page is not one of the new page's.
        await page.letGo("Old")
        guard case .answer(let answer) = old else { return XCTFail("\(old)") }
        _ = await answer.value
        let again = await page.ask("new/1", "New")
        XCTAssertEqual(again, "New")
        XCTAssertEqual([page.made, ["\(page.log.count)"]], [["Old", "New"], ["1"]])
    }

    func testAnIDWithoutANumberIsNoEdit() async {
        let page = Page()
        for id in ["", "one", "/1", "p/", "p/0", "p/-1", "p/1/2", "p/x", "p/99999999999999999999"] {
            let answer = await page.ask(id, "One")
            XCTAssertEqual(answer, "INVALID_OPERATION", id)
        }
        XCTAssertEqual(page.made, [])
    }

    // MARK: In a book

    func testEditsOfThePageInABook() async throws {
        let editing = try await open(), log = PageEditLog(), start = await editing.session.current
        func edit(_ n: Int, _ operation: String, on revision: BookRevision, isQuestion: Bool = false) throws -> PageEdit {
            let record = try XCTUnwrap(Value(parsing: Data(operation.utf8)).record)
            return .operations(AppAsksRequestEdit(operationId: "p/\(n)", basedOn: revision.id, operations: [record], label: "Edit \(n)", answerOnly: isQuestion ? true : nil))
        }
        let title = #"{"op":"set_title","title":"From the page"}"#, first = try edit(1, title, on: start.snapshot.revision)
        // Whoever gives up waiting takes the edit from nobody, and the answer can be asked for later.
        let gone = Task { await editing.answer(first, log) }
        gone.cancel()
        _ = await gone.value
        for again in [first, try edit(1, title, on: start.snapshot.revision, isQuestion: true)] {
            let answer = await editing.answer(again, log)
            XCTAssertEqual(answer, PageEditAnswer(outcome: "applied", label: "Edit 1"))
        }
        let made = await editing.session.current
        XCTAssertEqual(made.number, start.number + 1)
        XCTAssertEqual(made.history, BookHistoryState(undo: "Edit 1", redo: nil))

        // One that the app makes itself is no edit of the page, and the page's next one is over what the page had: refused, and refused the same way when it comes again.
        let isSet = await editing.edit([.setTitle("From the app")], basedOn: made.snapshot.revision)
        XCTAssertTrue(isSet)
        for _ in 1...2 {
            let stale = await editing.answer(try edit(2, title, on: start.snapshot.revision), log)
            XCTAssertEqual(stale.code, EditRefusal.stale)
        }
        let now = await editing.session.current.snapshot.revision
        for (n, operation, code) in [(3, #"{"op":"nope"}"#, "INVALID_OPERATION"), (4, #"{"op":"set_title"}"#, "INVALID_OPERATION"), (5, #"{"op":"remove_spread","spread":"gone"}"#, "SPREAD_NOT_FOUND")] {
            let refused = await editing.answer(try edit(n, operation, on: now), log)
            XCTAssertEqual([refused.outcome, refused.code], ["refused", code], operation)
        }
        let after = await editing.session.current
        XCTAssertEqual([after.number, after.snapshot.revision == now ? 1 : 0], [made.number + 1, 1])
    }

    /// What a caption changes is worked out from the book as it is, which is another one the second time.
    func testACaptionThatComesAgain() async throws {
        let editing = try await open(), log = PageEditLog(), number = await editing.session.current.number
        func caption(_ n: Int, _ text: String, before: String, isQuestion: Bool = false) -> PageEdit {
            .caption(AppAsksSaveCaption(operationId: "p/\(n)", photo: "segla", caption: text, before: before, spread: "gone", layout: "photo", box: "hero", ofPhoto: true, answerOnly: isQuestion ? true : nil))
        }
        let before = try await book(editing).photos["segla"]?["caption"]?.text?.text ?? ""
        for isQuestion in [false, false, true] {
            let answer = await editing.answer(caption(1, "A peak", before: before, isQuestion: isQuestion), log)
            XCTAssertEqual(answer.outcome, "applied", "\(answer)")
        }
        let missed = [await editing.answer(caption(2, "Another", before: "A peak", isQuestion: true), log), await editing.answer(caption(2, "Another", before: "A peak"), log), await editing.answer(caption(1, "Another", before: "A peak"), log)]
        XCTAssertEqual(missed.map(\.code), [PageEditLog.notMade, PageEditLog.notMade, PageEditLog.reused])
        let now = await editing.session.current.number, text = try await book(editing).photos["segla"]?["caption"]?.text
        XCTAssertEqual(now, number + 1)
        XCTAssertEqual(text, "A peak")
    }
}
