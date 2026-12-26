import XCTest
@testable import ImageFlowBookCore

/// What the text editor and the Inspector list of a Markdown text.
final class TextHeaderTests: XCTestCase {
    func testFieldsAndWords() {
        let header = TextHeader("---\ntitle: Day one\ntags: [a, b]\nplace: { name: Rome, lat: 41.9 }\nend: { x: 1, y: true }\nempty:\ncount: 3\n---\n# Morning\n\nTwo words – yes.\n", dialect: nil)
        XCTAssertEqual(header.fields.map { $0.name + "=" + $0.value }, ["title=Day one", "tags=a, b", "place=Rome", "end=x: 1, y: true", "empty=—", "count=3"])
        XCTAssertNil(header.problem)
        XCTAssertEqual(header.body, "# Morning\n\nTwo words – yes.\n")
        XCTAssertEqual([header.words, header.characters], [4, 27])
    }
    func testAHeaderThatCannotBeRead() {
        XCTAssertEqual(TextHeader("---\ntitle: One\nplaces: [a, b\nend: 2\n---\nText", dialect: nil).problem?.line, 3)
        XCTAssertEqual(TextHeader("---\n- one\n- two\n---\nText", dialect: nil).problem, .init(line: 2, message: "The header must be a list of “key: value” fields."))
        XCTAssertEqual(TextHeader("---\ntitle: \"One\nend: 2\n---\nText", dialect: nil).body, "Text")
        // Markdown between two rules is no header.
        XCTAssertNil(TextHeader("---\nJust words\n---\nText", dialect: nil).problem)
        XCTAssertEqual(TextHeader("No header", dialect: nil).fields, [])
    }
    func testObsidianIsShownAsItIsPrinted() {
        XCTAssertEqual(TextHeader("A [[Page|link]] and ==light== %%not this%%", dialect: "obsidian").body, "A link and light  ")
        XCTAssertEqual(TextHeader("A [[Page|link]]", dialect: nil).body, "A [[Page|link]]")
    }
}
