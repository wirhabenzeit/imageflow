import XCTest
import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing

/// Many rounds in which edits, another program, listeners and closing meet in any order. Only with `IMAGEFLOW_EDITING_STRESS=<rounds>`.
final class EditingStress: EditingTestCase {
    private func rounds() throws -> Int {
        guard let rounds = ProcessInfo.processInfo.environment["IMAGEFLOW_EDITING_STRESS"].flatMap(Int.init) else { throw XCTSkip("IMAGEFLOW_EDITING_STRESS names no number") }
        return rounds
    }
    private static func operation(_ text: String) throws -> EditOperation { EditOperation(Record(try XCTUnwrap(JSONParser.parse(Data(text.utf8)).object))) }
    private static func title(_ title: String) throws -> EditOperation { try operation(#"{"op":"set_title","title":"\#(title)"}"#) }
    private static func text(_ content: String) throws -> EditOperation { try operation(#"{"op":"test","text":{"path":"texts/arrival.md","content":"\#(content)"}}"#) }

    /// A document service, as far as it counts here: it has the two files it was sent, and the text it read from the folder when a reload was due.
    private actor Service {
        let book: Open
        private(set) var last: FollowerBook?, text = Data(), received = 0, reloads = 0, older = 0, repeated = 0, again = 0
        init(_ book: Open) { self.book = book }
        func feed(_ listener: FollowerBooks) async throws {
            var before = 0
            while let next = await listener.next() {
                // A listener tells each state once. Another one, used in between, may have told this one already.
                if next.number < last?.number ?? 0 { older += 1 }
                if next.number <= before { repeated += 1 } else if next.number == last?.number, !next.needsReload { again += 1 }
                before = next.number
                if next.needsReload {
                    // As the app does: when a conflict waits, the book is sent and the reload stays due.
                    try await book.queue.saveNow()
                    text = try book.file("texts/arrival.md")
                    reloads += 1
                }
                (last, received) = (next, received + 1)
            }
        }
        func hasReached(_ number: Int) -> Bool { last?.number ?? 0 >= number }
    }

    /// The service ends with the book of the session, whoever changed it and however often it was started again.
    func testTheFollowerWhateverHappens() async throws {
        let rounds = try rounds(), golden = try EditGolden("everything")
        var received = 0, reloads = 0, edits = 0, cancelled = 0, again = 0
        let book = try await open(golden) { TestRules(rules: $0) }, steady = Service(book), steadyFeed = Task { [listener = book.queue.follow()] in try await steady.feed(listener) }
        for round in 0..<rounds {
            let service = Service(book), listener = book.queue.follow()
            var feed = Task { try await service.feed(listener) }
            // Another program writes where nothing is unsaved, so that it is no conflict; and edits come at the same time.
            try await book.queue.saveNow()
            if round % 3 == 0 {
                let project = try XCTUnwrap(JSONParser.parse(book.file("project.json")).object)
                project["title"] = .string("Theirs \(round)")
                try Data(JSONText.file(project)).write(to: book.folder.appendingPathComponent("project.json"), options: .atomic)
            }
            async let looking: Void = book.session.checkOutside()
            await looking
            let start = await book.revision
            var answers: [EditAnswer] = []
            for n in 0..<Int.random(in: 1...6) {
                let edit: EditRequest.Edit = switch Int.random(in: 0..<5) {
                case 0: .undo
                case 1: .redo
                case 2: .operations([try Self.text("Text \(round) \(n)")])
                default: .operations([try Self.title("Mine \(round) \(n)")])
                }
                answers.append(book.queue.submit(EditRequest(basedOn: start, edit: edit, ifStale: .apply)))
                if Bool.random() {
                    // The service stops, and another one is fed by the same listener or a new one.
                    feed.cancel()
                    _ = await feed.result
                    cancelled += 1
                    let next = Bool.random() ? book.queue.follow() : listener
                    feed = Task { try await service.feed(next) }
                }
            }
            for answer in answers { if await answer.value.refusal != nil { XCTFail("round \(round)") } }
            edits += answers.count
            let now = await book.session.current
            for service in [service, steady] {
                try await soon("round \(round)") { while await !service.hasReached(now.number) { await Task.yield() } }
                let (last, text, wrong) = await (service.last, service.text, [service.older, service.repeated])
                XCTAssertEqual(last?.number, now.number, "round \(round)")
                XCTAssertEqual(last?.project, now.snapshot.project, "round \(round)")
                XCTAssertEqual(text, now.snapshot.documents["texts/arrival.md"], "round \(round)")
                XCTAssertEqual(wrong, [0, 0], "round \(round)")
            }
            feed.cancel()
            _ = await feed.result
            received += await service.received
            reloads += await service.reloads
            again += await service.again
        }
        await book.session.close()
        try await steadyFeed.value
        print("STRESS follower: \(rounds) rounds, \(edits) edits, \(cancelled) listeners cancelled on the way, \(received) books received, \(reloads) reloads, \(again) books that another listener had told")
    }

    /// Edits from several tasks while books are prepared to close, go on, and close: each edit is applied or refused as closed, and none
    /// that was submitted before the closing began is refused.
    func testClosingWhateverHappens() async throws {
        let rounds = try rounds(), golden = try EditGolden("everything")
        var applied = 0, refused = 0, resumed = 0
        for round in 0..<rounds {
            var books: [Open] = []
            for _ in 0..<2 { books.append(try await open(golden)) }
            var before: [[EditAnswer]] = [], during: [Task<[EditAnswer], Error>] = []
            for book in books {
                let start = await book.revision
                before.append(try (0..<Int.random(in: 1...20)).map { book.queue.submit(EditRequest(basedOn: start, edit: .operations([try Self.title("Before \($0)")]), ifStale: .apply)) })
                during.append(Task {
                    var answers: [EditAnswer] = []
                    for n in 0..<10 {
                        answers.append(book.queue.submit(EditRequest(basedOn: start, edit: .operations([try Self.title("During \(n)")]), ifStale: .apply)))
                        if Bool.random() { await Task.yield() }
                    }
                    return answers
                })
            }
            var mustApply = Array(before.joined())
            if Bool.random() {
                // Prepared, and then the user does not quit. All count that were submitted until now.
                for book in books { let problem = await book.session.prepareToClose(); XCTAssertNil(problem) }
                for task in during { mustApply += try await task.value }
                for book in books { await book.session.resume() }
                resumed += 1
            }
            let left = await BookSession.closeAll()
            XCTAssertEqual(left.count, 0, "round \(round)")
            for answer in mustApply { let outcome = try await soon("an edit") { await answer.value }; XCTAssertNil(outcome.refusal, "round \(round)") }
            for (index, book) in books.enumerated() {
                var last: FollowerBook?
                for answer in before[index] + (try await during[index].value) {
                    let outcome = try await soon("an edit") { await answer.value }
                    if let edit = outcome.edit { (last, applied) = (edit.follower.number > last?.number ?? 0 ? edit.follower : last, applied + 1) } else if let refusal = outcome.refusal {
                        XCTAssertEqual(refusal.code, EditRefusal.closed, "round \(round)")
                        refused += 1
                    }
                }
                XCTAssertEqual(try book.file("project.json"), last?.project, "round \(round): the last applied edit is on the disk")
                try FileManager.default.removeItem(at: book.folder)
            }
        }
        print("STRESS closing: \(rounds) rounds of 2 books, \(applied) edits applied, \(refused) refused as closed, \(resumed) rounds resumed")
    }
}
