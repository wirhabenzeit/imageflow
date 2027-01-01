import XCTest
@testable import ImageFlowUI

/// The text that is typed, the one that is saved, and one from outside.
@MainActor
final class MarkdownEditorTests: XCTestCase {
    private struct Failed: LocalizedError { var errorDescription: String? { "The disk is full." } }
    private final class File {
        var text: String, writes: [String] = [], fails = false, isGone = false
        /// Happens between the look and the write.
        var meanwhile: (() -> Void)?
        init(_ text: String) { self.text = text }
    }
    private func editor(_ file: File, delay: Duration = .seconds(60)) -> MarkdownEditorModel {
        MarkdownEditorModel(name: "note.md", linkedPath: nil, dialect: nil, text: file.text, storage: .init(read: {
            if file.isGone { throw Failed() }
            return file.text
        }, write: { expected, text in
            file.meanwhile?()
            if file.fails || !file.text.utf8.elementsEqual(expected.utf8) { throw Failed() }
            file.text = text
            file.writes.append(text)
        }), delay: delay)
    }

    func testTypingIsSavedOnceItPauses() async throws {
        let file = File("One"), model = editor(file, delay: .milliseconds(30))
        for text in ["One t", "One tw", "One two"] { model.type(text) }
        XCTAssertEqual(model.status, .edited)
        for _ in 0..<200 where model.isEdited { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(file.writes, ["One two"])
        XCTAssertEqual(model.status, .saved)
    }
    func testNothingIsWrittenThatWasNotTyped() async {
        let file = File("One"), model = editor(file)
        var followed: [String] = []
        model.onFollow = { followed.append(model.text) }
        await model.save()
        file.text = "Theirs"
        await model.refresh()
        await model.save()
        XCTAssertEqual([model.text, model.status.rawValue], ["Theirs", "Saved"])
        XCTAssertEqual(followed, ["Theirs"])
        XCTAssertFalse(model.isReplaced)
        let isSettled = await model.settle()
        XCTAssert(isSettled)
        XCTAssertEqual(file.writes, [])
    }
    func testWhatTheUserTypedIsNotReplacedWithoutAWord() async {
        let file = File("One"), model = editor(file)
        // What the text view shows, which the next key changes.
        var shown = "One"
        model.onFollow = { shown = model.text }
        model.type("One two")
        await model.save()
        file.text = "An old copy"
        await model.refresh()
        XCTAssertEqual([shown, model.text], ["An old copy", "An old copy"])
        XCTAssert(model.isReplaced)
        // Undo in the text view.
        model.type("One two")
        await model.save()
        XCTAssertEqual(file.text, "One two")
        model.acknowledge()
        XCTAssertFalse(model.isReplaced)
        // Of two reasons to take no keys, one can end before the other.
        model.hold(.closing)
        model.hold(.copying)
        model.release(.closing)
        XCTAssert(model.isLocked)
        model.release(.copying)
        XCTAssertFalse(model.isLocked)
    }
    func testAChangeOutsideWaitsForTheUser() async {
        let file = File("One"), model = editor(file)
        model.type("Mine")
        file.text = "Theirs"
        await model.save()
        XCTAssertEqual([model.conflict, model.text, file.text], ["Theirs", "Mine", "Theirs"])
        XCTAssertEqual(model.status, .conflict)
        // Neither more typing nor closing decides it.
        model.type("Mine, more")
        let isSettled = await model.settle()
        XCTAssertFalse(isSettled)
        XCTAssertEqual(file.writes, [])
        // Another change while the user looks at the first one.
        file.text = "Theirs again"
        await model.resolve(keepingTyped: true, seen: "Theirs")
        XCTAssertEqual([model.conflict, file.text], ["Theirs again", "Theirs again"])
        await model.resolve(keepingTyped: true, seen: "Theirs again")
        XCTAssertEqual([file.text, model.status.rawValue], ["Mine, more", "Saved"])
    }
    /// What was typed is taken back, so that nothing is unsaved. The version outside is another one still, and a job that needs the text settled would have to guess which one is meant.
    func testAConflictEndsOnlyWithAChoiceOrWithOneVersion() async {
        let file = File("One"), model = editor(file)
        func conflict() async {
            model.type("Mine")
            file.text = "Theirs"
            await model.refresh()
            model.type("One")
        }
        await conflict()
        XCTAssertFalse(model.isEdited)
        for _ in 0..<2 {
            let isSettled = await model.settle()
            XCTAssertFalse(isSettled)
            XCTAssertEqual([model.conflict, model.text, file.text, model.status.rawValue], ["Theirs", "One", "Theirs", "Changed outside ImageFlow"])
        }
        await model.resolve(keepingTyped: true, seen: "Theirs")
        var isSettled = await model.settle()
        XCTAssert(isSettled)
        XCTAssertEqual([file.text, model.text], ["One", "One"])

        await conflict()
        await model.resolve(keepingTyped: false, seen: "Theirs")
        isSettled = await model.settle()
        XCTAssert(isSettled)
        XCTAssertEqual([file.text, model.text], ["Theirs", "Theirs"])

        // The other program took its change back.
        model.type("One")
        await model.save()
        await conflict()
        file.text = "One"
        isSettled = await model.settle()
        XCTAssert(isSettled)
        XCTAssertNil(model.conflict)
    }
    func testAChangeBetweenTheLookAndTheWrite() async {
        let file = File("One"), model = editor(file)
        file.meanwhile = { file.text = "Theirs" }
        model.type("Mine")
        await model.save()
        XCTAssertEqual([model.conflict, model.text, file.text], ["Theirs", "Mine", "Theirs"])
    }
    func testAFailedSaveKeepsTheText() async {
        let file = File("One"), model = editor(file)
        file.fails = true
        model.type("Mine")
        let isSettled = await model.settle()
        XCTAssertFalse(isSettled)
        XCTAssertEqual([model.problem, model.text, model.status.rawValue], ["The disk is full.", "Mine", "Not saved"])
        // A look does not try again, and does not hide it.
        await model.refresh()
        XCTAssertEqual(model.status, .failed)
        file.fails = false
        await model.save()
        XCTAssertEqual([file.text, model.status.rawValue], ["Mine", "Saved"])
        file.isGone = true
        await model.refresh()
        XCTAssertEqual(model.status, .unavailable)
        file.isGone = false
        await model.refresh()
        XCTAssertEqual(model.status, .saved)
    }
}
