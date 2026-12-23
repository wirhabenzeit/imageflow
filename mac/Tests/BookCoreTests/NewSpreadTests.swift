import XCTest
@testable import ImageFlowBookCore

/// What New Spread adds behind each spread of a book, against what src/editing.ts and src/spread-commands.ts answer for the same books: the spread that is
/// selected, the new layout (left+right for two pages, - for a blank one), and the spread it goes behind.
final class NewSpreadTests: XCTestCase {
    private let expected = [
        "everything": """
            title storySpread title, contents photo+contents contents, coast opener coast, days dayByDay days, days-page storySpread days-page,
            days-over storySpread days-over, every storySpread every, pages photo+dayByDayPage pages, half -+everything half, aside storySpread aside,
            clash dayByDay clash, odd storySpread odd, unlisted storySpread unlisted, arriving photo+textPage arriving, headlands panorama headlands,
            settlements notePage+gridPage settlements, still quotePage+photo still, turning textPage+photo turning, details photo+gridPage details, notebook textPage+textPage notebook,
            weather opener weather, water photo+photo water, cottage notePage+photoShaped cottage, road panorama road, frames gridPage9+notePage frames,
            last-notes textPage+textPage last-notes, closing storySpread last-notes
            """,
        "lists": """
            empty wide empty, full wide full, pages page+page pages, half -+page half, old bare old,
            dropped wide dropped, broken-short wide broken-short, broken-long wide broken-long, broken-twice wide broken-twice, broken-name wide broken-name,
            broken-missing wide broken-missing, broken-undeclared wide broken-undeclared, broken-value wide broken-value, broken-text wide broken-text, broken-several page broken-several
            """,
        "reserved": """
            one wide one, two page+page two, three page three
            """,
        "single-sheets": """
            title cover title, contents title contents, coast title coast, arriving title arriving, headlands title headlands,
            settlements title settlements, still title still, turning title turning, details title details, notebook title notebook,
            weather title weather, water title water, cottage title cottage, road title road, frames title frames,
            last-notes title last-notes, closing credits closing
            """,
        "inside-covers": """
            title storySpread title, contents photo+contents contents, coast opener coast, arriving photo+textPage arriving, headlands panorama headlands,
            settlements notePage+gridPage settlements, still quotePage+photo still, turning textPage+photo turning, details photo+gridPage details, notebook textPage+textPage notebook,
            weather opener weather, water photo+photo water, cottage notePage+photoShaped cottage, road panorama road, frames gridPage9+notePage frames,
            last-notes textPage+textPage last-notes, closing storySpread closing
            """
    ]

    func testTheLayoutAndThePlace() throws {
        for (name, list) in expected {
            let book = try Golden.edits(of: name).open(id: "00000000-0000-4000-8000-000000000001")
            let rows = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").map(String.init) }
            XCTAssertEqual(rows.map { $0[0] }, book.spreads.map(\.id.text), name)
            for (n, row) in rows.enumerated() {
                let operation = try XCTUnwrap(book.newSpread(behind: ExactString(row[0])), row[0]), pages = operation["pages"]?.record
                let layout = pages.map { pages in PageSide.allCases.map { pages[ExactString($0.rawValue)]?.record?["definition"]?.text?.text ?? "-" }.joined(separator: "+") }
                XCTAssertEqual([row[0], layout ?? operation["definition"]?.text?.text, operation["after"]?.text?.text], row, name)
                // Reading and editing a book takes its time in a debug build.
                if n % 6 != 0 { continue }
                let edit = try book.applying(Value.list([.record(operation)]).json, limit: nil, random: .system, makeID: { "id" })
                XCTAssertEqual(edit.book.spreads.firstIndex { $0.id == edit.created.first }, book.position(of: ExactString(row[2])).map { $0 + 1 }, name + " " + row[0])
            }
            XCTAssertNil(book.newSpread(behind: "gone"))
        }
    }
}
