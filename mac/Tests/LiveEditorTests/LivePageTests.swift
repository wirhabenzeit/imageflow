import Foundation
@testable import ImageFlowLiveEditor
@testable import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowUI
import XCTest

/// How the app ends what is open in an editor's page, and what becomes of what was typed there (#590, #592), against a page that is only its messages.
@MainActor
final class LivePageTests: XCTestCase {
    private final class Ends { var all: [String] = []
        func take(_ result: Result<PageFinished, PageFailure>) { all.append((try? result.get().revision) ?? { if case .failure(let failure) = result { failure.code.rawValue } else { "none" } }()) }
    }

    // MARK: Finishing

    /// The word that an input method has under way is in the text before the page is asked to save it, whichever way the edit ends.
    func testAnInputMethodEndsBeforeThePageIsAskedToFinish() async {
        let fake = FakePage()
        fake.replies["finishEditing"] = { _ in ["revision": "r2"] }
        fake.page.finish { _ in }
        XCTAssertEqual(fake.log, ["composed", "finishEditing"])
        let failure = await fake.page.settle(always: true)
        XCTAssertNil(failure)
        XCTAssertEqual(fake.log, ["composed", "finishEditing", "composed", "finishEditing"])
    }

    /// The question is on record before it goes, so an answer that is there before the call returns is heard like any other.
    func testAnAnswerThatComesAtOnce() {
        let fake = FakePage(), ends = Ends()
        fake.replies["finishEditing"] = { _ in ["revision": "r2"] }
        fake.page.finish { ends.take($0) }
        XCTAssertEqual(ends.all, ["r2"])
        XCTAssertEqual(fake.page.channel.inFlight, 0)
    }

    func testAnAnswerCountsOnceAndForItsOwnQuestion() {
        let fake = FakePage(), first = Ends(), second = Ends()
        fake.page.finish { first.take($0) }
        // Held back until the first is answered: it is about what comes after it.
        fake.page.finish { second.take($0) }
        XCTAssertEqual(fake.asked.map(\.kind), ["finishEditing"])
        let id = fake.asked[0].id
        fake.reply("finishEditing", ["revision": "r2"])
        XCTAssertEqual(first.all, ["r2"])
        XCTAssertEqual(fake.asked.map(\.kind), ["finishEditing"])
        // Once more the same answer: nobody waits for it, and least of all the second question.
        fake.replyAgain(id, ["revision": "r2"])
        XCTAssertEqual(first.all, ["r2"])
        XCTAssertEqual(second.all, [])
        fake.reply("finishEditing", ["revision": "r3"])
        XCTAssertEqual(second.all, ["r3"])
    }

    func testAnAnswerThatComesTooLateEndsNoLaterEdit() async {
        let fake = FakePage(), first = Ends(), second = Ends()
        fake.text("New")
        fake.page.finish(within: .milliseconds(20)) { first.take($0) }
        let id = fake.asked[0].id
        await waitUntil("the time is up") { first.all == ["timeout"] }
        XCTAssertEqual(fake.failures, [.timeout])
        fake.text("Newer", session: "s2")
        fake.page.finish { second.take($0) }
        fake.replyAgain(id, ["revision": "r2"])
        XCTAssertEqual(first.all, ["timeout"])
        XCTAssertEqual(second.all, [], "the editor that is open now has not been saved")
        XCTAssertTrue(fake.page.hasEditor)
        fake.replyAgain(fake.asked[1].id, ["revision": "r3"])
        XCTAssertEqual(second.all, ["r3"])
    }

    /// What the user did with the bar comes first, and a finish that is not wanted by then is not asked for.
    func testAFinishComesAfterTheActionsOfTheBar() {
        let fake = FakePage(), ends = Ends()
        fake.page.perform(.reset)
        fake.page.finish { ends.take($0) }
        XCTAssertEqual(fake.log, ["editBarAction"])
        fake.reply("editBarAction", ["ok": true])
        XCTAssertEqual(fake.log, ["editBarAction", "composed", "finishEditing"])
        fake.reply("finishEditing", ["revision": "r2"])
        fake.page.perform(.reset)
        // The sheet is wanted again by the time the page is done.
        fake.page.finish(isWanted: { false }) { ends.take($0) }
        fake.reply("editBarAction", ["ok": true])
        XCTAssertEqual(ends.all, ["r2"])
        XCTAssertEqual(fake.count("finishEditing"), 1)
    }

    // MARK: Before a save or a close

    func testAPageThatHasNothingToSayIsAskedOnce() async {
        let fake = FakePage()
        let isOpen = await fake.page.settle(always: false)
        XCTAssertNil(isOpen)
        XCTAssertEqual(fake.log, [])
        fake.replies["finishEditing"] = { _ in [:] }
        _ = await fake.page.settle(always: true)
        XCTAssertEqual(fake.count("finishEditing"), 1)
    }

    func testAnEditThatIsRefusedHoldsUpTheClose() async {
        let fake = FakePage()
        fake.text("New")
        let settled = Task { await fake.page.settle(always: true) }
        await waitUntil("the page is asked") { !fake.asked.isEmpty }
        fake.refuse("finishEditing", "The title is too long.")
        let failure = await settled.value
        XCTAssertEqual(failure?.message, "The title is too long.")
        XCTAssertEqual(fake.page.isStuck(after: failure!), false, "it is the user's to correct")
        fake.event("pending", ["active": true, "unconfirmed": "Title updated"])
        XCTAssertTrue(fake.page.isStuck(after: failure!))
    }

    func testAPageThatIsGoneHoldsNothingUp() async {
        let fake = FakePage()
        fake.text("New")
        fake.event("pending", ["active": true, "unconfirmed": "Title updated"])
        let settled = Task { await fake.page.settle(always: true) }
        await waitUntil("the page is asked") { !fake.asked.isEmpty }
        fake.page.channel.pageEnded()
        let failure = await settled.value
        XCTAssertNil(failure)
        XCTAssertEqual(fake.ends, [.init(arePending: true, unconfirmed: "Title updated")])
        XCTAssertFalse(fake.page.hasWork)
        XCTAssertNotNil(fake.drafts.recoverable("title", current: "Old"), "what was typed is offered again")
    }

    func testAStepThatThrowsEndsTheWait() async {
        struct Given: Error {}
        let fake = FakePage()
        fake.text("New")
        do {
            _ = try await fake.page.settle(always: true) { throw Given() }
            XCTFail("It goes on.")
        } catch {}
        XCTAssertEqual(fake.log, [])
    }

    // MARK: What was typed

    /// Every text is with the app as the page reports it, and the newest of them when the page goes at once.
    func testAPageThatGoesLeavesTheLastText() {
        let fake = FakePage()
        fake.text("N")
        fake.text("Ne")
        fake.text("New")
        fake.reload()
        XCTAssertEqual(fake.drafts.recoverable("title", current: "Old")?.text, "New")
        // The same field again, in the next page.
        fake.text("Old", session: "s2")
        XCTAssertEqual(fake.page.recovered?.text, "New")
        XCTAssertEqual(fake.page.recovered?.isOutdated, false)
    }

    func testATextThatIsTakenIsKeptUntilTheFieldHasIt() throws {
        let fake = FakePage()
        fake.text("New")
        fake.text(nil)
        fake.text("Old", session: "s2")
        try fake.page.answer(XCTUnwrap(fake.page.recovered), isTaken: true)
        XCTAssertEqual(fake.asked.last?.body["action"] as? [String: String], ["name": "replace", "text": "New"])
        XCTAssertNotNil(fake.page.recovered)
        fake.text("New", session: "s2")
        XCTAssertNil(fake.page.recovered)
        fake.text(nil)
        fake.text("Old", session: "s3")
        XCTAssertEqual(fake.page.recovered?.text, "New", "as the text of the second editor, which was not saved either")
        try fake.page.answer(XCTUnwrap(fake.page.recovered), isTaken: false)
        XCTAssertNil(fake.page.recovered)
        fake.text(nil)
        fake.text("Old", session: "s4")
        XCTAssertNil(fake.page.recovered)
    }

    /// Two windows of a book have the same field open. Neither is offered the other's text, and neither writes over it.
    func testTwoWindowsKeepTheirOwnText() {
        let drafts = BookDrafts(folder: nil), one = FakePage(drafts: drafts), other = FakePage(drafts: drafts)
        one.text("From one", session: "a")
        other.text("Old", session: "b")
        XCTAssertNil(other.page.recovered)
        other.text("From the other", session: "b")
        one.page.channel.pageEnded()
        other.page.channel.pageEnded()
        XCTAssertEqual(drafts.recoverable("title", current: "From the other")?.text, "From one")
        XCTAssertEqual(drafts.recoverable("title", current: "From one")?.text, "From the other")
    }

    // MARK: What is shown

    func testTheRevisionThatIsSeenIsWaitedFor() async {
        let fake = FakePage()
        fake.event("shown", ["spread": "a", "revision": "r1"])
        let seen = Task { await fake.page.waitUntilShown("a", "r2"); return fake.page.shown?.revision }
        await Task.yield()
        fake.event("shown", ["spread": "a", "revision": "r2"])
        let revision = await seen.value
        XCTAssertEqual(revision, "r2")
        // One that is passed over ends the wait, too, after a moment, and so does a page that goes.
        let later = Task { await fake.page.waitUntilShown("a", "r3", other: .milliseconds(20)) }
        await Task.yield()
        fake.event("shown", ["spread": "a", "revision": "r4"])
        await later.value
        let gone = Task { await fake.page.waitUntilShown("a", "r9") }
        await Task.yield()
        fake.page.channel.pageEnded()
        await gone.value
    }
}
