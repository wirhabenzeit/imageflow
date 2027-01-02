import Foundation
@testable import ImageFlowBookCore
import ImageFlowBookCheck
import ImageFlowConcurrency
@testable import ImageFlowOpenBook
import ImageFlowPageChannel
import Observation
import XCTest

/// The Book check and the export of a book that several windows show: one of each for the book.
@MainActor
final class BookChecksTests: OpenBookTestCase {
    /// Draws whatever it is given, at once or when it is told to, and counts how often.
    private final class Pages: HiddenPageHost {
        var printFolder: String?, sites: ReachableSites?
        /// The whole book was drawn so often for a check, and for a print.
        private(set) var checks = 0, prints = 0, closed: Set<String> = []
        private var covers: Set<String> = []
        /// Pages wait for this before they have drawn.
        var isHeld = false { didSet { changes.note() } }
        /// What a page finds in the book.
        var finding = "first"
        private let changes = StateChanges(), declarations: String
        init(_ declarations: String) { self.declarations = declarations }

        func open(_ request: OpenHiddenPageRequest, load: @escaping HiddenPageLoad) async -> HiddenPageReply {
            if request.url.hasSuffix("?view=declarations") { return HiddenPageReply(value: declarations) }
            // The cover is a page of its own, on which nothing is found.
            if request.url.hasSuffix("?view=cover-check") {
                covers.insert(request.page)
                return HiddenPageReply(value: #"{"state":"ready"}"#)
            }
            if request.print == true { prints += 1 } else { checks += 1 }
            while isHeld, !closed.contains(request.page) { do { try await changes.next() } catch { break } }
            return closed.contains(request.page) ? HiddenPageReply(failure: "closed") : HiddenPageReply(value: #"{"state":"ready"}"#)
        }
        func evaluate(_ request: EvaluateHiddenPageRequest) async -> HiddenPageReply {
            let found = covers.contains(request.page) ? "" : #"{"message":"\#(finding)","code":"text-overflow","spread":"full","box":"body"}"#
            return closed.contains(request.page) ? HiddenPageReply(failure: "closed") : HiddenPageReply(value: #"{"state":"ready","report":{"state":"ready","errors":[\#(found)],"warnings":[]}}"#)
        }
        func print(_ request: PrintHiddenPageRequest) async -> HiddenPageReply { HiddenPageReply(failure: "unavailable", message: "There is no printer.") }
        func close(_ page: String) {
            closed.insert(page)
            changes.note()
        }
        func openView(_ page: String, url: String, network: [String], viewport: CGSize, scale: Double, load: @escaping HiddenPageLoad, answer: HiddenPageAnswer?) -> HiddenView? { nil }
        func closeAll() { isHeld = false }
        func record() async -> [String: Any] { [:] }
    }
    /// What a window tells of its user.
    @MainActor @Observable
    final class Window {
        var work = WindowWork()
        var hasInput = false
        @ObservationIgnored private(set) var token: ObservationToken!
        init(_ editing: BookEditing) {
            var book = BookParticipant()
            book.work = { [weak self] in self?.work ?? WindowWork() }
            book.hasInput = { [weak self] in self?.hasInput == true }
            token = editing.observe(as: book) { _ in }
        }
        func close() { token.cancel() }
    }

    private var pages: Pages!, windows: [Window] = []
    /// A book that is drawn and was checked once by itself, in two windows.
    private func opened() async throws -> BookEditing {
        pages = Pages(try Self.declarations())
        let editing = try await open(pages: pages)
        windows = [Window(editing), Window(editing)]
        editing.checks.quietTimes = (0.02, 0.02)
        try await editing.drawings.open()
        try await wait("the first check") { editing.checks.report != nil && !editing.checks.checking }
        XCTAssertEqual(pages.checks, 1, "One for both windows")
        return editing
    }
    private func wait(_ what: String, _ line: UInt = #line, _ isSo: () -> Bool) async throws {
        for _ in 0..<1000 where !isSo() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(isSo(), what, line: line)
    }
    /// Long enough for a check that is due to have begun.
    private func pause() async throws { try await Task.sleep(for: .milliseconds(150)) }
    private func remove(_ sheet: String, _ editing: BookEditing) async {
        let isRemoved = await editing.editSheets([.removeSpread(ExactString(sheet))], label: "Spread deleted", basedOn: nil, ifStale: .apply)
        XCTAssertTrue(isRemoved)
    }

    // MARK: Checks that nobody asked for

    func testAnEditIsCheckedOnceHoweverManyWindowsShowTheBook() async throws {
        let editing = try await opened()
        pages.finding = "second"
        await remove("half", editing)
        try await wait("the check of the edit") { self.pages.checks == 2 && !editing.checks.checking }
        XCTAssertEqual(editing.checks.findings.map(\.message), ["second"])
        try await pause()
        XCTAssertEqual(pages.checks, 2)
        editing.undo()
        try await wait("the book as it was is known") { editing.checks.findings.map(\.message) == ["first"] && !editing.checks.checking }
        XCTAssertEqual(pages.checks, 2)
    }

    func testACheckWaitsForTheUserInAnyWindow() async throws {
        let editing = try await opened()
        windows[1].work.isEditing = true
        windows[0].work.isDrawing = true
        await remove("half", editing)
        try await pause()
        windows[0].work.isDrawing = false
        try await pause()
        XCTAssertEqual(pages.checks, 1, "The other window still edits")
        XCTAssertFalse(editing.checks.checking)
        // Nobody has to say that it is over.
        windows[1].work.isEditing = false
        try await wait("the check") { self.pages.checks == 2 && !editing.checks.checking }

        windows[1].work.isEditing = true
        await remove("full", editing)
        try await pause()
        XCTAssertEqual(pages.checks, 2)
        windows[1].close()
        try await wait("the check that the closed window held back") { self.pages.checks == 3 && !editing.checks.checking }
        // Input that is not in the book holds back none: a check by itself is of the book as it is.
        windows[0].hasInput = true
        await remove("old", editing)
        try await wait("the check") { self.pages.checks == 4 && !editing.checks.checking }
    }

    func testAWindowThatGoesLeavesTheCheckToTheOthers() async throws {
        let editing = try await opened()
        pages.isHeld = true
        await remove("half", editing)
        try await wait("the check") { self.pages.checks == 2 }
        weak var closed = windows[0]
        windows.removeFirst().close()
        XCTAssertNil(closed, "Nothing keeps it")
        XCTAssertTrue(editing.checks.checking)
        pages.finding = "second"
        pages.isHeld = false
        try await wait("its report") { !editing.checks.checking }
        XCTAssertEqual(editing.checks.findings.map(\.message), ["second"])
        XCTAssertEqual(pages.checks, 2)
    }

    func testAnEditEndsTheCheckOfTheBookBefore() async throws {
        let editing = try await opened()
        pages.isHeld = true
        await remove("half", editing)
        try await wait("the check") { self.pages.checks == 2 }
        await remove("full", editing)
        try await wait("the next one") { self.pages.checks == 3 }
        pages.finding = "second"
        pages.isHeld = false
        try await wait("its report") { !editing.checks.checking }
        XCTAssertEqual(editing.checks.findings.map(\.message), ["second"])
        try await pause()
        XCTAssertEqual(pages.checks, 3)
    }

    // MARK: Checks that users ask for

    func testTwoWindowsThatAskForTheSameBookShareACheck() async throws {
        let editing = try await opened()
        pages.isHeld = true
        let asked = [editing.checks.checkNow(), editing.checks.checkNow()]
        XCTAssertTrue(editing.checks.checking, "At once")
        try await wait("a check") { self.pages.checks == 2 }
        try await pause()
        let third = editing.checks.checkNow()
        try await pause()
        pages.isHeld = false
        for one in asked + [third] { try await one.value }
        XCTAssertFalse(editing.checks.checking)
        XCTAssertEqual(pages.checks, 2)
        // Nothing changed, and it is made all the same: they may doubt what is said.
        try await editing.checks.checkNow().value
        XCTAssertEqual(pages.checks, 3)
    }

    func testTheCheckThatRunsByItselfIsTheOneThatIsAskedFor() async throws {
        let editing = try await opened()
        pages.isHeld = true
        await remove("half", editing)
        try await wait("the check") { self.pages.checks == 2 }
        let asked = editing.checks.checkNow()
        try await pause()
        XCTAssertEqual(pages.checks, 2)
        // It is the user's now, and is not ended by what they do next. That is checked after it.
        await remove("full", editing)
        try await pause()
        XCTAssertEqual(pages.checks, 2)
        for window in windows { window.close() }
        windows = []
        pages.isHeld = false
        try await asked.value
        XCTAssertEqual(pages.checks, 2)
        windows = [Window(editing)]
        try await wait("the check of the last edit, for a window that came since") { self.pages.checks == 3 && !editing.checks.checking }
    }

    func testAnEditBetweenTwoThatAskMakesTwoChecks() async throws {
        let editing = try await opened()
        pages.isHeld = true
        let first = editing.checks.checkNow()
        try await wait("a check") { self.pages.checks == 2 }
        await remove("half", editing)
        let second = editing.checks.checkNow()
        try await pause()
        XCTAssertEqual(pages.checks, 2, "One at a time")
        pages.isHeld = false
        try await first.value
        try await second.value
        XCTAssertEqual(pages.checks, 3)
        try await pause()
        XCTAssertEqual(pages.checks, 3, "The edit wants none of its own")
    }

    func testAllThatIsTypedInAnyWindowIsInTheBookBeforeACheckThatIsAskedFor() async throws {
        let editing = try await opened()
        var settled = 0
        editing.settleWindows = {
            settled += 1
            // The user goes on in the other window while the first is settled.
            self.windows[1].hasInput = settled == 1
        }
        try await editing.checks.checkNow().value
        XCTAssertEqual(settled, 2)
        XCTAssertEqual(pages.checks, 2)

        editing.settleWindows = { self.windows[1].hasInput = true }
        do {
            try await editing.checks.checkNow().value
            XCTFail("It would say nothing of what is typed")
        } catch { XCTAssertEqual(error.localizedDescription, "The book is still being edited. Finish what you are typing, and try again.") }
        XCTAssertFalse(editing.checks.checking)

        struct Unsaved: LocalizedError { let errorDescription: String? = "“notebook.md” is not saved." }
        editing.settleWindows = { throw Unsaved() }
        do {
            try await editing.checks.checkNow().value
            XCTFail("A text is not saved")
        } catch { XCTAssertEqual(error.localizedDescription, "“notebook.md” is not saved.") }
        XCTAssertEqual(pages.checks, 2)
        XCTAssertEqual(editing.checks.findings.map(\.message), ["first"], "The last report stays")
        editing.settleWindows = nil
        windows[1].hasInput = false
        try await editing.checks.checkNow().value
        XCTAssertEqual(pages.checks, 3)
    }

    func testACheckWhoseSitesAreTakenAwayIsMadeAgainForWhoeverAskedForIt() async throws {
        let editing = try await opened()
        pages.isHeld = true
        let asked = editing.checks.checkNow()
        try await wait("a check") { self.pages.checks == 2 }
        editing.sitesWithdrawn()
        try await wait("another one") { self.pages.checks == 3 }
        XCTAssertTrue(editing.checks.checking)
        pages.finding = "second"
        pages.isHeld = false
        try await asked.value
        XCTAssertEqual(editing.checks.findings.map(\.message), ["second"])
    }

    func testTheEndOfTheBookEndsItsCheck() async throws {
        let editing = try await opened()
        pages.isHeld = true
        let asked = editing.checks.checkNow(), later = editing.checks.checkNow()
        try await wait("a check") { self.pages.checks == 2 }
        editing.end()
        _ = await (asked.result, later.result)
        XCTAssertFalse(editing.checks.checking)
        try await pause()
        XCTAssertEqual(pages.checks, 2)
    }

    // MARK: Exports

    private func export(_ editing: BookEditing, _ tell: @escaping (BookExports.Ending) -> Void) -> Bool {
        editing.exports.begin(.content, to: work.appendingPathComponent("book.pdf"), ended: tell)
    }

    /// Both print into the one folder that the browser may write to.
    func testOneExportAtATimeForAllWindows() async throws {
        let editing = try await opened()
        pages.isHeld = true
        var endings: [String] = []
        func tell(_ ending: BookExports.Ending) {
            switch ending {
            case .saved: endings.append("saved")
            case .failed(let why): endings.append(why)
            case .cancelled(let isWithdrawn): endings.append(isWithdrawn ? "withdrawn" : "cancelled")
            }
        }
        XCTAssertTrue(export(editing, tell))
        XCTAssertFalse(export(editing, tell))
        try await wait("the export") { self.pages.prints == 1 }
        XCTAssertEqual(editing.exports.progress?.text, "Rendering spreads…")
        editing.exports.cancel()
        try await wait("its end") { !editing.exports.isRunning }
        XCTAssertEqual(endings, ["cancelled"])

        XCTAssertTrue(export(editing, tell))
        try await wait("the export") { self.pages.prints == 2 }
        editing.sitesWithdrawn()
        try await wait("its end") { !editing.exports.isRunning }
        XCTAssertEqual(endings, ["cancelled", "withdrawn"])

        editing.settleWindows = { throw BookEditing.SourceFailure(errorDescription: "“notebook.md” is not saved.") }
        XCTAssertTrue(export(editing, tell))
        try await wait("its end") { !editing.exports.isRunning }
        XCTAssertEqual(endings.last, "“notebook.md” is not saved.")
        XCTAssertEqual(pages.prints, 2)
        XCTAssertNil(editing.exports.progress)
    }

    // MARK: An export that is cancelled before it draws

    func testAnExportThatIsCancelledWhileItWaitsForTheSyncEntersNothing() async throws {
        let editing = try await opened()
        var resume: CheckedContinuation<Void, Never>?, settled = 0, isCancelled = false
        editing.exports.willBegin = { await withCheckedContinuation { resume = $0 } }
        editing.settleWindows = { settled += 1 }
        XCTAssertTrue(export(editing) { if case .cancelled = $0 { isCancelled = true } })
        try await wait("the wait for the sync") { resume != nil }
        editing.exports.cancel()
        resume?.resume()
        try await wait("its end") { isCancelled }
        XCTAssertEqual(settled, 0)
        XCTAssertEqual(pages.prints, 0)
    }
    /// The turns of the others are theirs, whichever of them is cancelled.
    func testAnExportThatIsStoppedBehindAnotherJobEntersNothingWhenItsTurnComes() async throws {
        let editing = try await opened()
        var calls = 0, resume: CheckedContinuation<Void, Never>?
        editing.settleWindows = {
            calls += 1
            if calls == 1 { await withCheckedContinuation { resume = $0 } }
        }
        let first = editing.checks.checkNow()
        try await wait("the preparation of the check") { resume != nil }
        XCTAssertTrue(export(editing) { _ in })
        try await pause()
        let last = editing.checks.checkNow()
        try await pause()
        editing.exports.stop()
        resume?.resume()
        try await first.value
        try await last.value
        try await wait("the end of the export") { !editing.exports.isRunning }
        XCTAssertEqual(calls, 2, "Once for each of the two checks")
        XCTAssertEqual(pages.prints, 0)
    }
    /// What is just going into the book gets there; what is typed afterwards stays where it is, and the check behind it has it.
    func testAnExportThatIsCancelledWhileAWindowIsSettledDoesNotTryAgain() async throws {
        let editing = try await opened()
        var calls = 0, committed = 0, resume: CheckedContinuation<Void, Never>?
        editing.settleWindows = { [windows] in
            calls += 1
            if calls == 1 { await withCheckedContinuation { resume = $0 } }
            committed += 1
            // The user goes on in the other window.
            windows[1].hasInput = calls == 1
        }
        XCTAssertTrue(export(editing) { _ in })
        try await wait("the preparation of the export") { resume != nil }
        let check = editing.checks.checkNow()
        try await pause()
        editing.exports.cancel()
        try await pause()
        XCTAssertTrue(editing.exports.isRunning, "Until what goes into the book is there")
        resume?.resume()
        try await wait("the end of the export") { !editing.exports.isRunning }
        try await check.value
        XCTAssertEqual([calls, committed], [2, 2], "Once for the export, and once for the check")
        XCTAssertFalse(windows[1].hasInput)
        XCTAssertEqual(pages.prints, 0)
    }
}
