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
        await model.save()
        file.text = "Theirs"
        await model.refresh()
        await model.save()
        XCTAssertEqual([model.text, model.status.rawValue], ["Theirs", "Saved"])
        XCTAssertEqual(model.adopted, 1)
        let isSettled = await model.settle()
        XCTAssert(isSettled)
        XCTAssertEqual(file.writes, [])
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
