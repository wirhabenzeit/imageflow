import XCTest
import ImageFlowBook
@testable import ImageFlowBookDocument

@MainActor
final class ClosingBooksTests: XCTestCase {
    /// A book whose saves fail `failures` times.
    private actor Book: ClosableBook {
        let name: String
        var failures: Int
        var copyFailures = 0
        let reason: BookError
        var copies: [CopyAside] = []
        private(set) var log: [String] = []
        init(_ name: String = "Book", failures: Int = 0, copyFailures: Int = 0, copies: [CopyAside] = [], reason: BookError = .diskFull) {
            (self.name, self.failures, self.copyFailures, self.copies, self.reason) = (name, failures, copyFailures, copies, reason)
        }
        var isOpen: Bool { !log.contains("closed") && !log.contains("abandon") }
        func close(within limit: TimeInterval) -> BookCloseResult {
            guard failures > 0 else { log.append("closed"); return .closed }
            failures -= 1
            log.append("failed")
            return .notSaved(reason)
        }
        func abandon(within limit: TimeInterval) { log.append("abandon") }
        func copyAside(to url: URL) throws -> CopyAside {
            if copyFailures > 0 { copyFailures -= 1; throw BookError.busy }
            log.append("copy " + url.lastPathComponent)
            return copies.isEmpty ? CopyAside(isCurrent: true) : copies.removeFirst()
        }
        /// As `prepareToClose` and `finish` of a session.
        func save() -> BookError? {
            guard failures > 0 else { return nil }
            failures -= 1
            return reason
        }
        func finish() { if isOpen { log.append("closed") } }
    }

    private final class User: UnsavedQuestions {
        var answers: [UnsavedAnswer]
        var places: [URL?]
        private(set) var asked: [String] = []
        init(_ answers: UnsavedAnswer..., places: [String?] = []) {
            (self.answers, self.places) = (answers, places.map { $0.map { URL(fileURLWithPath: "/" + $0) } })
        }
        func ask(about reason: BookError, copyProblem: Error?) async -> UnsavedAnswer {
            asked.append("\(reason)" + (copyProblem.map { " \($0)" } ?? ""))
            return answers.removeFirst()
        }
        func placeForCopy() async -> URL? { places.removeFirst() }
        func copyLacks(_ files: [String], at url: URL) async { asked.append("lacks \(files)") }
    }

    private func close(_ book: Book, _ user: User) async -> Bool { await ClosingBooks.close(book, within: 1, asking: user) }
    /// What is typed while the last edit is sent is entered as well.
    func testWhatIsTypedWhileItIsSentIsEntered() async {
        var typed = ["before"], entered: [String] = []
        func settle() -> Bool {
            entered += typed
            typed = []
            return entered.last != "refused"
        }
        var isReady = await ClosingBooks.prepare(settle: { settle() }) {
            XCTAssertEqual(entered, ["before"])
            typed = ["meanwhile"]
        }
        XCTAssertTrue(isReady)
        XCTAssertEqual(entered, ["before", "meanwhile"])
        isReady = await ClosingBooks.prepare(settle: { settle() }) { typed = ["refused"] }
        XCTAssertFalse(isReady, "the book stays open")
        isReady = await ClosingBooks.prepare(settle: { settle() }) { XCTFail("nothing is sent of a book that stays open") }
        XCTAssertFalse(isReady)
    }

    private func assertLog(_ book: Book, _ expected: [String], line: UInt = #line) async {
        let log = await book.log
        XCTAssertEqual(log, expected, line: line)
    }

    func testABookThatSavesIsClosedWithoutAQuestion() async {
        let book = Book(), user = User()
        let closed = await close(book, user)
        XCTAssertTrue(closed)
        XCTAssertEqual(user.asked, [])
        await assertLog(book, ["closed"])
    }

    func testTryAgainAsksUntilItIsSaved() async {
        let book = Book(failures: 2), user = User(.tryAgain, .tryAgain)
        let closed = await close(book, user)
        XCTAssertTrue(closed)
        XCTAssertEqual(user.asked, ["diskFull", "diskFull"])
        await assertLog(book, ["failed", "failed", "closed"])
    }

    func testCancelKeepsTheBookAndDontSaveDropsIt() async {
        let kept = Book(failures: 1)
        let closed = await close(kept, User(.cancel))
        XCTAssertFalse(closed)
        await assertLog(kept, ["failed"])
        let dropped = Book(failures: 1)
        let gone = await close(dropped, User(.dontSave))
        XCTAssertTrue(gone)
        await assertLog(dropped, ["failed", "abandon"])
    }

    func testOnlyACopyThatWasMadeLetsTheEditsGo() async {
        let book = Book(failures: 1, copyFailures: 1), user = User(.saveCopy, .saveCopy, .saveCopy, places: [nil, "a", "b"])
        let closed = await close(book, user)
        XCTAssertTrue(closed)
        XCTAssertEqual(user.asked, ["diskFull", "diskFull", "diskFull busy"], "no place chosen, then a copy that failed")
        await assertLog(book, ["failed", "copy b", "abandon"])
    }

    func testAnEditThatIsNotInTheCopyIsAskedAboutAgain() async {
        let book = Book(failures: 2, copies: [CopyAside(isCurrent: false)]), user = User(.saveCopy, .cancel, places: ["a"])
        let closed = await close(book, user)
        XCTAssertFalse(closed)
        await assertLog(book, ["failed", "copy a", "failed"])
    }

    func testACopyDoesNotStandForAnEditThatStillWaitsInTheQueue() async {
        let book = Book(failures: 1, reason: .stillEditing), user = User(.saveCopy, places: ["a"])
        let closed = await close(book, user)
        XCTAssertTrue(closed)
        XCTAssertEqual(user.asked, ["stillEditing"])
        await assertLog(book, ["failed", "copy a", "closed"])
    }

    func testWhatACopyLacksIsSaid() async {
        let book = Book(failures: 1, copies: [CopyAside(isCurrent: true, lacking: ["photos/a.jpg"])]), user = User(.saveCopy, places: ["a"])
        let closed = await close(book, user)
        XCTAssertTrue(closed)
        XCTAssertEqual(user.asked, ["diskFull", "lacks [\"photos/a.jpg\"]"])
    }

    // MARK: Quitting

    private func quit(_ books: [Book], _ users: [String: User], after closings: [() async -> Bool] = []) async -> Bool {
        await ClosingBooks.closeAll(after: closings, within: 1, closeAll: {
            var unsaved: [ClosingBooks.Unsaved<Book>] = []
            for book in books where await book.isOpen { if let reason = await book.save() { unsaved.append(.init(book, reason)) } }
            if unsaved.isEmpty { for book in books { await book.finish() } }
            return unsaved
        }, asking: { users[$0.name]! })
    }

    func testQuittingAsksForEachBookThatFails() async {
        let fine = Book("Fine"), a = Book("A", failures: 9), b = Book("B", failures: 1)
        let users = ["A": User(.dontSave), "B": User(.tryAgain)]
        let quits = await quit([fine, a, b], users)
        XCTAssertTrue(quits)
        await assertLog(a, ["abandon"])
        await assertLog(b, ["closed"])
        await assertLog(fine, ["closed"])
    }

    func testACancelAtTheLastQuestionDropsNothing() async {
        let a = Book("A", failures: 9), b = Book("B", failures: 9)
        let quits = await quit([a, b], ["A": User(.dontSave), "B": User(.cancel)])
        XCTAssertFalse(quits)
        await assertLog(a, [])
        await assertLog(b, [])
    }

    func testACancelAfterATryAgainThatFailedDropsNothing() async {
        let a = Book("A", failures: 9), b = Book("B", failures: 9), users = ["A": User(.dontSave), "B": User(.tryAgain, .cancel)]
        let quits = await quit([a, b], users)
        XCTAssertFalse(quits)
        XCTAssertEqual(users["A"]!.asked.count, 1, "what was said of a book holds")
        await assertLog(a, [])
        await assertLog(b, [])
    }

    func testQuittingWaitsForAClosingThatIsUnderWay() async {
        let book = Book()
        let refused = await quit([book], [:], after: [{ false }])
        XCTAssertFalse(refused)
        await assertLog(book, [])
        let quits = await quit([book], [:], after: [{ true }])
        XCTAssertTrue(quits)
        await assertLog(book, ["closed"])
    }

    // MARK: With a real session

    private struct Rules: BookRules {
        func validate(_ book: BookSnapshot) async throws {}
        func apply(_ commands: Data, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            BookChange(edits: ["texts/a.md": .write(commands)], label: "Write")
        }
        func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            BookChange(edits: step.edits(direction), label: step.label)
        }
    }

    private func withSession(_ body: (URL, BookSession) async throws -> Void) async throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-document-tests-" + UUID().uuidString, isDirectory: true)
        let book = work.appendingPathComponent("Book.imageflow", isDirectory: true)
        try FileManager.default.createDirectory(at: book.appendingPathComponent("texts"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        try Data(#"{"schemaVersion":1,"title":"Book","template":{"id":"test","version":"1"},"texts":{"a":"texts/a.md"},"spreads":[]}"#.utf8).write(to: book.appendingPathComponent("project.json"))
        try Data("{}".utf8).write(to: book.appendingPathComponent("photos.json"))
        try Data("before".utf8).write(to: book.appendingPathComponent("texts/a.md"))
        let session = try await BookSession.open(book, locations: BookLocations(books: work.appendingPathComponent("state")), rules: Rules(), saving: .onRequest)
        do { try await body(book, session) } catch { await session.abandon(); throw error }
        await session.abandon()
    }

    private func write(_ text: String, _ session: BookSession) async throws {
        _ = try await session.apply(Data(text.utf8), basedOn: await session.current.snapshot.revision)
    }

    /// The folder of a book is gone: what is in memory is saved elsewhere, and the user hears what is not.
    func testACopyOfABookThatIsGone() async throws {
        try await withSession { book, session in
            try Data("picture".utf8).write(to: book.appendingPathComponent("picture"))
            try await write("after", session)
            let copy = book.deletingLastPathComponent().appendingPathComponent("Copy.imageflow")
            let whole = try await session.copyAside(to: copy)
            XCTAssertEqual(whole, CopyAside(isCurrent: true))
            XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("texts/a.md"), encoding: .utf8), "after")
            try FileManager.default.removeItem(at: book)
            let rescued = book.deletingLastPathComponent().appendingPathComponent("Rescued.imageflow"), user = User(.saveCopy)
            user.places = [rescued]
            let closed = await ClosingBooks.close(session, within: 5, asking: user)
            XCTAssertTrue(closed)
            XCTAssertEqual(user.asked.first, "missing")
            XCTAssertEqual(try String(contentsOf: rescued.appendingPathComponent("texts/a.md"), encoding: .utf8), "after")
        }
    }
}
