import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowOpenBook
import XCTest

/// A window edits a book of ImageFlow 1.1: it asks its user first.
@MainActor
final class ConversionQuestionTests: OpenBookTestCase {
    @MainActor
    private final class Window {
        private(set) var token: ObservationToken!, asked: [BookToConvert] = [], refusals: [String] = [], notices: [String] = []
        var answer: ConversionAnswer?
        /// Kept until it is let go.
        var waits = false

        init(_ editing: BookEditing, _ answer: ConversionAnswer?) {
            self.answer = answer
            var book = BookParticipant()
            book.askConversion = { [weak self] question in
                self?.asked.append(question)
                while self?.waits == true { try? await Task.sleep(for: .milliseconds(5)) }
                return self?.answer
            }
            token = editing.observe(as: book) { [weak self] in
                switch $0 {
                case .refused(let words): self?.refusals.append(words)
                case .notice(let words): self?.notices.append(words)
                default: break
                }
            }
        }
    }
    private func title(_ editing: BookEditing) async throws -> ImageFlowBookCore.Value? { try await Value(parsing: editing.session.current.snapshot.project).record?["title"] }
    private func retitle(_ title: String) -> [EditOperation] { [EditOperation.setTitle(ExactString(title))] }
    private func format(_ editing: BookEditing) async -> Int { await editing.session.bookFormat }
    private func revision(_ editing: BookEditing) async -> BookRevision { await editing.session.current.snapshot.revision }

    func testTheEditThatWasRefusedIsMadeAfterTheAnswer() async throws {
        try makeLegacy()
        let editing = try await open(), other = Window(editing, .decline), window = Window(editing, .convert)
        let isMade = await BookEditing.$origin.withValue(window.token) { await editing.edit(retitle("After"), basedOn: await revision(editing), ifStale: .refuse) }
        XCTAssertTrue(isMade, editing.refusals.words)
        XCTAssertEqual([window.asked.count, other.asked.count], [1, 0], "The window whose user edits asks")
        XCTAssertEqual(window.asked.first?.writes, 8)
        let (now, name) = (await format(editing), try await title(editing))
        XCTAssertEqual(now, 8)
        XCTAssertEqual(name, .string("After"))
        // Undo leads to the converted book.
        let undone = await editing.queue.request(EditRequest(basedOn: revision(editing), edit: .undo, ifStale: .apply))
        guard case .applied(let applied) = undone else { return XCTFail("\(undone)") }
        XCTAssertNil(applied.history.undo)
        let after = await format(editing)
        XCTAssertEqual(after, 8)
        _ = await editing.edit(retitle("Again"), basedOn: await revision(editing))
        XCTAssertEqual(window.asked.count + other.asked.count, 1)
    }

    func testEditsThatComeWhileTheUserIsAskedShareTheQuestion() async throws {
        try makeLegacy()
        let editing = try await open(), window = Window(editing, .convert), seen = await revision(editing)
        window.waits = true
        let renamed = retitle("One"), one = Task { await editing.edit(renamed, basedOn: seen, ifStale: .apply) }
        let two = Task { await editing.edit([.setImportMode(.link)], basedOn: seen, ifStale: .apply) }
        for _ in 0..<500 where window.asked.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        // Nothing of the queue waits for the user.
        let saved = try await editing.queue.saveNow(within: 5).revision
        XCTAssertEqual(saved, seen)
        window.waits = false
        let made = await [one.value, two.value]
        XCTAssertEqual(made, [true, true], editing.refusals.words)
        XCTAssertEqual(window.asked.count, 1)
    }

    func testABookThatIsNotToBeEditedStaysAsItIs() async throws {
        let files = try makeLegacy(), editing = try await open(), window = Window(editing, nil)
        func edit() async -> Bool { await editing.edit(retitle("After"), basedOn: await revision(editing)) }
        func assertUntouched(_ line: UInt = #line) throws { XCTAssertEqual(try ["project.json", "photos.json"].map { try Data(contentsOf: folder.appendingPathComponent($0)) }, files, line: line) }
        // The sheet was taken down: they are asked again.
        var isMade = await edit()
        XCTAssertFalse(isMade)
        window.answer = .decline
        isMade = await edit()
        XCTAssertFalse(isMade)
        XCTAssertEqual(window.asked.count, 2)
        // From now on they are told.
        isMade = await edit()
        XCTAssertFalse(isMade)
        XCTAssertEqual([window.asked.count, window.refusals.count], [2, 3])
        XCTAssertTrue(window.refusals.last?.contains("File → Convert Book…") == true, window.refusals.last ?? "")
        do { _ = try await editing.newText("Notes"); XCTFail("A text was added") } catch {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("texts").path).count, 3, "Nothing was copied for an edit that is refused")
        try await editing.queue.saveNow()
        try assertUntouched()

        // The menu item asks again, with the same answers.
        var words = try await editing.convertBook()
        XCTAssertNil(words)
        try assertUntouched()
        window.answer = .keepCopy
        words = try await editing.convertBook()
        XCTAssertNotNil(words)
        XCTAssertEqual(window.notices, ["Kept “Book (ImageFlow 1.1).imageflow” as it was, and converted the book."])
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("Book (ImageFlow 1.1).imageflow/photos.json")), files[1])
        isMade = await edit()
        XCTAssertTrue(isMade, editing.refusals.words)
        XCTAssertEqual(window.asked.count, 4)
    }

    /// Whoever is not the user does not bring up the question.
    func testAnotherSenderIsRefused() async throws {
        try makeLegacy()
        let editing = try await open(), window = Window(editing, .convert)
        let outcome = await editing.queue.request(EditRequest(basedOn: revision(editing), edit: .operations(retitle("After"))), asks: false)
        guard case .refused(let refusal) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(refusal.code, EditRefusal.conversionRequired)
        XCTAssertTrue(window.asked.isEmpty)
    }
}
