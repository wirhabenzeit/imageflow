import XCTest
@testable import ImageFlowBook
import ImageFlowConcurrency

final class TurnsTests: BookTestCase {
    /// Asks for a turn, and says in `had` that it got it. The next asks only when this one is in the line.
    private func ask(_ turns: Turns, _ name: String, _ had: Box<[String]>, _ wait: @escaping @Sendable (Turns) async throws -> Void) async throws -> Task<Void, Error> {
        let before = turns.count()
        let task = Task {
            try await wait(turns)
            had.value.append(name)
            turns.end()
        }
        try await until("\(name) waits") { turns.count() == before + 1 }
        return task
    }

    func testWhoIsCancelledLeavesTheLineAndTheOthersKeepTheirPlaces() async throws {
        let turns = Turns(), had = Box<[String]>([])
        try await turns.wait()
        var tasks: [Task<Void, Error>] = []
        for name in ["first", "second", "third", "last"] { tasks.append(try await ask(turns, name, had) { try await $0.wait() }) }
        // The one in front and one in the middle, while the turn is still taken.
        for at in [0, 2] {
            tasks[at].cancel()
            do { try await tasks[at].value; XCTFail("had a turn") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        }
        XCTAssertEqual(turns.count(), 2)
        XCTAssertEqual(had.value, [], "nobody goes before the turn has ended")
        turns.end()
        for at in [1, 3] { try await tasks[at].value }
        XCTAssertEqual(had.value, ["second", "last"])
        // Free again, and one that is cancelled already does not take it.
        let late = Task { withUnsafeCurrentTask { $0?.cancel() }; try await turns.wait() }
        do { try await late.value; XCTFail("had a turn") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        try await turns.wait()
        turns.end()
    }

    func testWhatHasToBeDoneGetsItsTurnAlsoWhenItIsCancelled() async throws {
        let turns = Turns(), had = Box<[String]>([])
        await turns.enter()
        let save = try await ask(turns, "save", had) { await $0.enter() }, next = try await ask(turns, "next", had) { try await $0.wait() }
        save.cancel()
        XCTAssertEqual(turns.count(), 2)
        turns.end()
        try await save.value
        try await next.value
        XCTAssertEqual(had.value, ["save", "next"])
    }

    func testNamesDoNotWaitForOneAnother() async throws {
        let turns = Turns()
        try await turns.wait(for: "one")
        try await turns.wait(for: "other")
        turns.end("one")
        try await turns.wait(for: "one")
        turns.end("one")
        turns.end("other")
    }

    /// Who asks on an actor has its place, or the turn, before the actor lets anybody else in.
    func testAnActorsTurnsAreInTheOrderInWhichItAsked() async throws {
        actor Asker {
            let turns = Turns()
            var asked: [Int] = [], had: [Int] = []
            func ask(_ n: Int) async throws {
                asked.append(n)
                if n % 2 == 0 { try await turns.wait() } else { await turns.enter() }
                had.append(n)
                if n % 5 == 0 { await Task.yield() }
                turns.end()
            }
        }
        let asker = Asker()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<1000 { group.addTask { try await asker.ask(n) } }
            try await group.waitForAll()
        }
        let (asked, had) = (await asker.asked, await asker.had)
        XCTAssertEqual(asked.count, 1000)
        XCTAssertEqual(had, asked)
    }

    /// Wherever the cancelling meets the waiting, the turn is not lost.
    func testCancellingAtAnyMomentLosesNoTurn() async throws {
        let turns = Turns(), inside = Box(0)
        try await FirstAnswer<Void>.answer(within: .seconds(60)) {
            await withTaskGroup(of: Void.self) { group in
                for n in 0..<500 {
                    group.addTask {
                        let task = Task {
                            try await turns.wait()
                            inside.value += 1
                            XCTAssertEqual(inside.value, 1)
                            await Task.yield()
                            inside.value -= 1
                            turns.end()
                        }
                        if n % 3 == 0 { await Task.yield(); task.cancel() }
                        _ = await task.result
                    }
                }
            }
            try await turns.wait()
        }
        XCTAssertEqual(turns.count(), 0)
        turns.end()
    }

    /// An edit nobody wants any more is not made, and the edits behind it are.
    func testAnEditThatIsCancelledBeforeItsTurn() async throws {
        let asked = Box(0), session = try await open(try makeBook(), rules: TestRules(hanging: { asked.value += 1 }))
        let start = await session.current.snapshot.revision, hanging = try command([:], hangs: true)
        let first = Task { try await session.apply(hanging, basedOn: start) }
        try await until("the rules are asked") { asked.value == 1 }
        let edits = try ["Unwanted", "Wanted"].map { try command(["project.json": Self.project($0)]) }
        var tasks: [Task<BookCommit, Error>] = []
        for (n, edit) in edits.enumerated() {
            tasks.append(Task { try await session.apply(edit, basedOn: start) })
            try await until("the edit waits") { await session.waiting.edits == n + 1 }
        }
        tasks[0].cancel()
        do { _ = try await tasks[0].value; XCTFail("made") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        first.cancel()
        _ = await first.result
        let made = try await tasks[1].value
        XCTAssertEqual(String(decoding: made.snapshot.project, as: UTF8.self), Self.project("Wanted"))
        await session.close()
    }

    /// An edit may be open for hours, and syncs give up waiting for it again and again.
    func testWhoGivesUpWaitingForOpenEditsLeavesNothing() async throws {
        let edits = OpenEdits(), edit = try OpenEdit(edits)
        for _ in 0..<3 {
            do { try await edits.ended(by: .now + .milliseconds(5)); XCTFail("It is open.") } catch { XCTAssertEqual(error as? SyncRefusal, .heldBack) }
        }
        try await until("nobody waits") { edits.waiting == 0 }
        let cancelled = Task { try await edits.ended() }, patient = Task { try await edits.ended() }
        try await until("both wait") { edits.waiting == 2 }
        cancelled.cancel()
        do { try await cancelled.value; XCTFail("It was cancelled.") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(edits.waiting, 1)
        edit.end()
        try await patient.value
        XCTAssertEqual(edits.waiting, 0)
    }

    /// Whoever wants to begin while a synced version is put in place waits for the end of that, and for no longer than they said.
    func testWhoWantsToBeginAnOpenEditWaitsUntilItCan() async throws {
        let edits = OpenEdits()
        try await edits.letGone(by: .now)
        XCTAssertTrue(edits.hold())
        XCTAssertThrowsError(try OpenEdit(edits))
        do { try await edits.letGone(by: .now + .milliseconds(5)); XCTFail("It is held.") } catch { XCTAssertTrue(error is NoAnswer, "\(error)") }
        let cancelled = Task { try await edits.letGone(by: .now + .seconds(600)) }, patient = Task { try await edits.letGone(by: .now + .seconds(600)) }
        try await until("both wait") { edits.waitingToBegin == 2 }
        cancelled.cancel()
        do { try await cancelled.value; XCTFail("It was cancelled.") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        edits.letGo()
        try await patient.value
        XCTAssertEqual(edits.waitingToBegin, 0)
        try OpenEdit(edits).end()

        XCTAssertTrue(edits.hold())
        let left = Task { try await edits.letGone(by: .now + .seconds(600)) }
        try await until("it waits") { edits.waitingToBegin == 1 }
        edits.giveUp()
        do { try await left.value; XCTFail("The book is closed.") } catch { XCTAssertEqual(error as? BookError, .closed) }
    }
}
