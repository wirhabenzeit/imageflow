import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowLocations

/// What waits for a change: of a state (`StateChanges`), of a folder (`FolderChanges`).
final class ChangesTests: BookTestCase {
    private actor State {
        nonisolated let changes = StateChanges()
        var number = 0
        func set(_ number: Int) {
            self.number = number
            changes.note()
        }
        /// Returns once there is as much as this.
        func reaches(_ wanted: Int) async throws { while number < wanted { try await changes.next() } }
        func becomes(_ wanted: Int, within limit: Duration) async throws -> Bool { try await changes.wait(within: limit) { number == wanted } }
    }

    func testAllWhoWaitLookAgain() async throws {
        let state = State(), waiting = (1...3).map { wanted in Task { try await state.reaches(wanted) } }
        try await until("all wait") { state.changes.count == 3 }
        await state.set(2)
        try await waiting[0].value
        try await waiting[1].value
        try await until("the last waits again") { state.changes.count == 1 }
        await state.set(3)
        try await waiting[2].value
        XCTAssertEqual(state.changes.count, 0)
    }

    func testWhoIsCancelledStopsWaitingAndTheOthersDoNot() async throws {
        let state = State(), given = Task { try await state.reaches(1) }, other = Task { try await state.reaches(1) }
        try await until("both wait") { state.changes.count == 2 }
        given.cancel()
        do { try await given.value; XCTFail("waited on") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(state.changes.count, 1)
        // One that is cancelled before does not begin to wait.
        let late = Task { withUnsafeCurrentTask { $0?.cancel() }; try await state.changes.next(within: .seconds(600)) }
        do { try await late.value; XCTFail("waited") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        await state.set(1)
        try await other.value
    }

    func testAWaitMayHaveAnEnd() async throws {
        let changes = StateChanges()
        for time in [Duration.zero, .milliseconds(20)] { try await changes.next(within: time) }
        XCTAssertEqual(changes.count, 0)
        // A change comes before the end.
        let start = ContinuousClock.now, told = Task { try await changes.next(within: .seconds(600)) }
        try await until("it waits") { changes.count == 1 }
        changes.note()
        try await told.value
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(300))
    }

    func testWhatIsWaitedForIsSoOrTheTimeIsUp() async throws {
        let state = State(), isSo = try await state.becomes(0, within: .zero)
        XCTAssertTrue(isSo, "At once, whatever the limit is")
        let waiting = Task { try await state.becomes(3, within: .seconds(600)) }, given = Task { try await state.becomes(4, within: .seconds(600)) }
        try await until("both wait") { state.changes.count == 2 }
        await state.set(2)
        try await until("both wait on") { state.changes.count == 2 }
        await state.set(3)
        let isThree = try await waiting.value
        XCTAssertTrue(isThree)
        try await until("the other one waits on") { state.changes.count == 1 }
        given.cancel()
        do { _ = try await given.value; XCTFail("waited on") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        // Changes of something else do not put off the end.
        let noise = Task { while !Task.isCancelled { state.changes.note(); try? await Task.sleep(for: .milliseconds(5)) } }
        let isFour = try await state.becomes(4, within: .milliseconds(60))
        noise.cancel()
        XCTAssertFalse(isFour)
        XCTAssertEqual(state.changes.count, 0)
    }

    /// Nobody is left waiting when changes, ends and cancellations come at the same time on many threads.
    func testNobodyIsForgotten() async throws {
        let changes = StateChanges()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<400 {
                group.addTask {
                    let one = Task { try await changes.next(within: .milliseconds(index % 5)) }
                    if index % 3 == 0 { one.cancel() }
                    if index % 7 == 0 { changes.note() }
                    _ = await one.result
                }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(changes.count, 0)
    }

    func testAFolderTellsOfItsChangesUntilNobodyListens() async throws {
        #if os(macOS)
        let folder = work.appendingPathComponent("watched", isDirectory: true), other = work.appendingPathComponent("also", isDirectory: true), heard = Box(0), ended = Box(false)
        for one in [folder, other] { try FileManager.default.createDirectory(at: one, withIntermediateDirectories: true) }
        XCTAssertTrue(FolderChanges.tells(of: folder.path))
        let changes = FolderChanges.stream(in: [folder.path, other.path], latency: 0.02)
        let listening = Task {
            for await _ in changes { heard.value += 1 }
            ended.value = true
        }
        for (number, one) in [folder, other, folder].enumerated() {
            let before = heard.value
            // Written again until it is heard: an event of before may be told late, and then counts for this.
            try await until("change \(number)") {
                try Data("\(UUID())".utf8).write(to: one.appendingPathComponent("a"), options: .atomic)
                try await Task.sleep(for: .milliseconds(50))
                return heard.value > before
            }
        }
        listening.cancel()
        await listening.value
        XCTAssertTrue(ended.value)
        #endif
    }

    func testAStreamOfNoFolderEnds() async {
        for await _ in FolderChanges.stream(in: [String]()) { XCTFail("heard something") }
    }

    /// Before there are declarations to read a book by, and after.
    func testABookSaysWhichTemplateItNames() throws {
        let photos = Data("{}".utf8)
        func book(_ project: String) -> HeldBook { HeldBook(project: Data(project.utf8), photos: photos) }
        XCTAssertEqual(book(#"{"template":{"id":"a","version":1},"format":"square"}"#).choice, .init(templateID: "a", format: "square"))
        XCTAssertEqual(book(#"{"template":{"id":"a"}}"#).choice, .init(templateID: "a", format: nil))
        for none in ["", "{}", #"{"template":{}}"#] { XCTAssertNil(book(none).choice) }
        // Read already: it need not be read again for this.
        let read = book(#"{"schemaVersion":1,"title":"T","template":{"id":"t","version":"1"},"format":"square","params":{},"texts":{},"files":{},"spreads":[]}"#)
        _ = try read.book(by: BookDeclarations(Template(JSONParser.parse(#"{"parameters":{},"format":{"structure":{"facingPages":true}},"spreads":{}}"#))))
        XCTAssertEqual(read.choice, .init(templateID: "t", format: "square"))
    }
}
