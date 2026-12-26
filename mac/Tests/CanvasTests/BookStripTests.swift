import XCTest
@testable import ImageFlowBookCore
@testable import ImageFlowCanvas
@testable import ImageFlowPictures
import ImageFlowUI

/// The strip of a book that the app edits itself, from what the book, the pictures and the texts' files say.
final class BookStripTests: XCTestCase {
    private func sources() throws -> BookSources {
        let photos = """
            {"file":{"path":"photos/ph-e33c351e-44e-a.jpg","title":"Mine"},"linked":{"path":"/x/b.jpg","linked":true},"elsewhere":{"path":"/imageflow-unlocated/c.jpg","linked":true},
             "lr":{"lightroom":{"catalog":"12345678","uuid":"12345678"}},"ph":{"photos":{"cloud":"CLOUD-0001:001:x","local":"LOCAL-1/L0/001"}},"new":{"path":"photos/new.jpg"}}
            """
        let project = """
            {"schemaVersion":1,"title":"Book","template":{"id":"t","version":"1"},"params":{"track":"f"},"spreads":[{"id":"s","definition":"wide","params":{},"boxes":{"main":{"photo":"file"}},"elements":{}}],
             "texts":{"t":"texts/t.md","u":{"path":"/x/u.md","linked":true}},"files":{"f":{"path":"/x/f.gpx","linked":true}}}
            """
        return try LiveBook.withoutTemplate(project: Array(project.utf8), photos: Array(photos.utf8)).sources(knowsLayouts: false)
    }

    func testTheKeysThatSelect() throws {
        func moved(_ move: AssetListing.Move, _ extending: Bool, _ selected: [Int], _ reach: (Int, Int)? = nil) -> [Int]? {
            AssetListing.moved(move, extending: extending, in: 5, selected: selected, reach: reach.map { (from: $0.0, to: $0.1) }).map { [$0.from, $0.to] }
        }
        XCTAssertEqual(moved(.by(1), false, []), [0, 0])
        XCTAssertEqual(moved(.by(-1), false, []), [4, 4])
        XCTAssertEqual(moved(.by(1), false, [1, 2]), [3, 3])
        XCTAssertEqual(moved(.by(-1), false, [1, 2]), [0, 0])
        XCTAssertEqual(moved(.by(1), false, [4]), [4, 4])
        // Out and back again, past the tile it began with.
        XCTAssertEqual(moved(.by(1), true, [2]), [2, 3])
        XCTAssertEqual(moved(.by(-1), true, [2, 3], (2, 3)), [2, 2])
        XCTAssertEqual(moved(.by(-1), true, [2], (2, 2)), [2, 1])
        XCTAssertEqual(moved(.last, true, [1, 2], (2, 1)), [2, 4])
        XCTAssertEqual(moved(.first, true, [2]), [2, 0])
        XCTAssertEqual(moved(.last, false, [2]), [4, 4])
        XCTAssertNil(AssetListing.moved(.last, extending: false, in: 0, selected: [], reach: nil))
    }

    @MainActor func testARejectedPhotoIsDimmedWhileItsFlagShows() {
        let item = AssetPhotoItem()
        _ = item.view
        let photo = PhotoAsset(id: "a", title: "A", fileName: "a.jpg", thumbnailPath: nil, originalPath: nil, rating: 3, flag: "reject", usage: "", unused: true, aspectRatio: 1.5)
        item.configure(photo: photo, at: 0, selected: false, detail: AssetTileDetail())
        XCTAssertEqual(item.thumbnailView.alphaValue, 0.45, accuracy: 0.01)
        item.configure(photo: photo, at: 0, selected: false, detail: AssetTileDetail(hiddenMarks: [.flag]))
        XCTAssertEqual(item.thumbnailView.alphaValue, 1)
    }

    func testTheStateOfEveryTile() throws {
        var ready = PictureDetails(.available), gone = PictureDetails(.missing, problem: "Not there."), elsewhere = PictureDetails(.unapproved, problem: "No.")
        (ready.width, ready.height, ready.title, ready.captured) = (300, 200, "Its library's", "2026-01-01T00:00:00")
        ready.thumbnail = URL(fileURLWithPath: "/t/a.jpg")
        (gone.isDrawn, elsewhere.isDrawn) = (true, true)
        gone.thumbnail = URL(fileURLWithPath: "/t/b.jpg")
        let pictures = ["file": ready, "linked": gone, "elsewhere": elsewhere, "lr": PictureDetails(.offline, problem: "Closed."), "ph": PictureDetails(.denied, problem: "Not allowed."), "new": PictureDetails(.pending)]
        let documents = ["markdown:t": AssetDocument(state: "available", file: URL(fileURLWithPath: "/b/t.md"), excerpt: TextExcerpt("# Day 1\n\nWe left.", dialect: nil)),
                         "markdown:u": AssetDocument(state: "missing", problem: "Gone."), "file:f": AssetDocument(state: "unapproved", problem: "No.")]
        let state = AssetState(try sources(), pictures: pictures, documents: documents), photos = Dictionary(uniqueKeysWithValues: state.photos.map { ($0.id, $0) })
        func label(_ id: String) -> String? { photos[id].flatMap { assetStateLabel($0.sourceState, isPending: $0.sourcePending == true, problem: $0.sourceProblem) } }

        XCTAssertEqual(["file", "linked", "elsewhere", "lr", "ph", "new"].map(label), [nil, "Missing", "On another Mac", "Offline", "No access", "Loading"])
        // What is drawn from the last preview keeps its thumbnail.
        XCTAssertEqual(photos["linked"]?.thumbnailPath, "/t/b.jpg")
        XCTAssertEqual(photos["linked"]?.sourceProblem, "Not there.")
        // Lightroom is opened and Photos asked; a file is looked for.
        XCTAssertEqual(["file", "linked", "lr", "ph"].map { photos[$0]?.repairs }, [["locate", "locate-folder"], ["locate", "locate-folder"], ["launch"], ["allow"]])
        XCTAssertEqual(["file", "linked", "lr", "ph"].map { photos[$0]?.provider }, ["package", "linked", "lightroom", "photos"])
        XCTAssertEqual([photos["file"]?.title, photos["file"]?.fileName, photos["file"]?.usage], ["Mine", "a.jpg", "Spread 1"])
        XCTAssertEqual(photos["file"]?.aspectRatio, 1.5)
        XCTAssertEqual(photos["file"]?.places, [AssetPlace(label: "Spread 1", sheet: 0)])
        XCTAssertEqual([photos["file"]?.unused, photos["linked"]?.unused], [false, true])
        XCTAssertEqual(photos["linked"]?.usage, "Not placed")

        XCTAssertEqual(state.texts.map { "\($0.title)|\($0.excerpt)|\($0.words)|\($0.sourceState ?? "-")" }, ["Day 1|We left.|4|available", "u.md||0|missing"])
        XCTAssertEqual((state.files ?? []).map { "\($0.fileName)|\($0.usage)|\($0.unused)|\($0.sourceState ?? "-")|\($0.repairs ?? ["none"])" }, ["f.gpx|Book settings|false|unapproved|[\"locate\", \"locate-folder\"]"])
        XCTAssertEqual(state.files?.first.flatMap { assetStateLabel($0.sourceState, isPending: false, problem: $0.sourceProblem) }, "Not approved")
    }
}
