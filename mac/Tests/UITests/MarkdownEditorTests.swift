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
    func testAnotherWritingOfALetterIsAnEdit() async {
        let file = File("e\u{301}"), model = editor(file)
        model.type("\u{e9}")
        XCTAssert(model.isEdited)
        await model.save()
        XCTAssertEqual(file.text.unicodeScalars.count, 1)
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
    func testTheOutsideTextCanBeTaken() async {
        let file = File("One"), model = editor(file)
        model.type("Mine")
        file.text = "Theirs"
        await model.refresh()
        await model.resolve(keepingTyped: false, seen: "Theirs")
        XCTAssertEqual([model.text, model.status.rawValue], ["Theirs", "Saved"])
        XCTAssertEqual(file.writes, [])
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
    func testWhatIsTypedDuringASaveIsSavedToo() async {
        let file = File("One"), model = editor(file)
        file.meanwhile = { [weak model] in
            file.meanwhile = nil
            model?.type("Two and more")
        }
        model.type("Two")
        let isSettled = await model.settle()
        XCTAssert(isSettled)
        XCTAssertEqual(file.writes, ["Two", "Two and more"])
    }

    func testThePreviewKnowsBlocks() {
        let blocks = MarkdownPreview("# Title\n\nSome *words* here.\n\n- one\n- two\n  1. deep\n\n> said\n\n---\n\n```\ncode\nmore\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n").blocks
        XCTAssertEqual(blocks.map(\.kind), [.heading(1), .paragraph, .paragraph, .paragraph, .paragraph, .paragraph, .rule, .code, .row(isHeader: true), .row(isHeader: false)])
        XCTAssertEqual(blocks.map(\.marker), [nil, nil, "•", "•", "1.", nil, nil, nil, nil, nil])
        XCTAssertEqual(blocks.map(\.lists), [0, 0, 1, 1, 2, 0, 0, 0, 0, 0])
        XCTAssertEqual([blocks[1], blocks[5], blocks[7]].map { String($0.text.characters) }, ["Some words here.", "said", "code\nmore"])
        XCTAssertEqual(blocks[9].cells.map { String($0.characters) }, ["1", "2"])
    }
    func testTheQuestionBeforeCopying() {
        func asset(_ key: String, _ provider: String?, _ isAvailable: Bool = true) -> CopyQuestion.Asset { .init(key: key, name: key + ".jpg", provider: provider, isAvailable: isAvailable) }
        let one = CopyQuestion([asset("a", "linked"), asset("b", "package"), asset("c", nil)])
        XCTAssertEqual(one.keys, ["a"])
        XCTAssertEqual(one.words?.message, "Copy “a.jpg” into the book?")
        XCTAssertEqual(one.words?.detail, "It no longer follows its original file: later edits there won’t reach the book. The book grows by the size of the originals. Undo does not take this back.")
        let more = CopyQuestion([asset("a", "linked"), asset("b", "lightroom"), asset("c", "photos"), asset("d", "photos")])
        XCTAssertEqual(more.words?.message, "Copy 4 assets into the book?")
        XCTAssert(more.words?.detail.hasPrefix("They no longer follow Lightroom Classic, Photos or their original files: ") == true)
        XCTAssertEqual(CopyQuestion([asset("a", "photos"), asset("b", "lightroom")]).words?.message, "Copy 2 photos into the book?")
        // What cannot be copied now is said by the copying itself.
        XCTAssertNil(CopyQuestion([asset("a", "linked", false)]).words)
        XCTAssertEqual(CopyQuestion([asset("b", "package")]).keys, [])
    }
}
