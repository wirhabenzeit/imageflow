import CoreGraphics
@testable import ImageFlowUI
import XCTest

@MainActor
final class AssetCardsTests: XCTestCase {
    private func text(_ title: String = "Towards Kegety", excerpt: String = "We left early", words: Int = 620, usage: String = "Pages 6–7", unused: Bool = false, state: String? = nil, problem: String? = nil) -> TextAsset {
        var text = TextAsset(id: "a", title: title, fileName: "a.md", excerpt: excerpt, words: words, originalPath: nil, usage: usage, unused: unused)
        (text.provider, text.sourceState, text.sourceProblem) = ("linked", state, problem)
        return text
    }
    private func file(_ id: String = "route.gpx", path: String? = "/books/maps/route.gpx", usage: String = "Page 3", state: String? = nil) -> FileAsset {
        var file = FileAsset(id: id, fileName: id, originalPath: path, usage: usage, unused: usage.isEmpty)
        (file.provider, file.sourceState) = ("linked", state)
        return file
    }

    func testWhatATextSays() {
        let words = AssetTextWords(text(), showSourceBadge: true)
        XCTAssertEqual([words.title, words.fileName, words.excerpt, words.line], ["Towards Kegety", "a.md", "We left early", "620 words · Pages 6–7"])
        XCTAssertEqual(words.tone, .text)
        XCTAssertEqual(words.source, .linked)
        XCTAssertEqual(words.help, "Towards Kegety\na.md\nPages 6–7")
        XCTAssertNil(AssetTextWords(text(), showSourceBadge: false).source)

        // Without a headline the file names it, once.
        let plain = AssetTextWords(text("", words: 1, usage: "", unused: true), showSourceBadge: false)
        XCTAssertEqual([plain.title, plain.fileName, plain.line, plain.label], ["a.md", "", "1 word · Not placed", "a.md, not placed"])

        let empty = AssetTextWords(text(excerpt: "", words: 0), showSourceBadge: false)
        XCTAssertEqual(empty.excerpt, "No text yet")
        XCTAssertEqual(empty.tone, .nothing)
    }

    func testATextThatIsNotHere() {
        let gone = AssetTextWords(text(excerpt: "", words: 0, state: "missing", problem: "No file at that place"), showSourceBadge: false)
        XCTAssertEqual([gone.excerpt, gone.state, gone.line], ["Missing file", "Missing", "Pages 6–7"], "it has no words to count")
        XCTAssertEqual(gone.tone, .absent)
        XCTAssertTrue(gone.help.hasSuffix("No file at that place"))
        // The book kept a copy of this one.
        let kept = AssetTextWords(text(state: "offline"), showSourceBadge: false)
        XCTAssertEqual([kept.excerpt, kept.state, kept.line], ["We left early", "Offline", "620 words · Pages 6–7"])
    }

    func testWhatAFileSays() {
        let words = AssetFileWords(file(), showSourceBadge: true)
        XCTAssertEqual([words.title, words.line, words.label], ["route.gpx", "Page 3 · in maps", "route.gpx, Page 3"])
        XCTAssertFalse(words.isAbsent)
        let lost = AssetFileWords(file(path: nil, usage: "", state: "missing"), showSourceBadge: false)
        XCTAssertEqual([lost.line, lost.state, lost.label], ["Not used", "Missing", "route.gpx, Not used, Missing"])
        XCTAssertTrue(lost.isAbsent)
    }

    func testThePencilIsThereForATextThatCanBeEdited() {
        let card = AssetTextCardModel()
        var edits = 0
        card.show(text(), isSelected: false, showSourceBadge: false) { edits += 1 }
        XCTAssertTrue(card.canEdit)
        card.edit()
        XCTAssertEqual(edits, 1)
        card.show(text(), isSelected: true, showSourceBadge: false, onEdit: nil)
        XCTAssertFalse(card.canEdit)
        XCTAssertTrue(card.isSelected)
        card.edit()
        XCTAssertEqual(edits, 1)
    }

    func testTheIconIsAskedForOnceForEachFile() {
        let card = AssetFileCardModel(thumbnails: AssetThumbnailCache())
        var asked: [String] = []
        let icon = { (file: FileAsset) -> CGImage? in asked.append(file.id); return nil }
        card.show(file(), isSelected: false, showSourceBadge: false, icon: icon)
        card.show(file(usage: "Page 4"), isSelected: true, showSourceBadge: true, icon: icon)
        XCTAssertEqual(asked, ["route.gpx"])
        XCTAssertEqual(card.words.line, "Page 4 · in maps")
        card.show(file("other.csv"), isSelected: false, showSourceBadge: false, icon: icon)
        card.show(file("other.csv", path: nil), isSelected: false, showSourceBadge: false, icon: icon)
        XCTAssertEqual(asked, ["route.gpx", "other.csv", "other.csv"], "one that came or went has another icon")
    }
}
