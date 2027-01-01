import ImageFlowBookCore
import ImageFlowPictures
import XCTest
@testable import ImageFlowUI

/// What the list of all assets shows and offers.
@MainActor
final class ManageAssetsTests: XCTestCase {
    private func item(_ kind: AssetKind, _ id: String, _ provider: SourceProvider = .package, _ state: PictureReport.State? = .available, unused: Bool = true, repairs: [AssetRepair] = []) -> AssetItem {
        var item = AssetItem(kind == .photo ? .photo(.init()) : kind == .text ? .text(.init()) : .file, source: id, name: id.capitalized, fileName: id + ".file", provider: provider)
        (item.state, item.isUnused, item.repairs, item.path) = (state, unused, repairs, state == .available ? "/" + id : nil)
        return item
    }
    private func model() -> ManageAssetsModel {
        let model = ManageAssetsModel()
        var old = item(.photo, "old", .lightroom)
        old.isOutOfDate = true
        model.show([item(.photo, "shore", unused: false), old, item(.photo, "loading", .photos, .pending), item(.photo, "gone", .linked, .missing, repairs: [.locate, .locateFolder]), item(.text, "shore", unused: false), item(.file, "map", .linked)])
        return model
    }

    func testOnlyWhatIsInViewIsActedOn() {
        let model = model()
        var run: [String] = []
        model.onCommand = { command, items in run.append("\(command) " + items.map(\.id.text).joined(separator: " ")) }
        XCTAssertTrue(model.buttons.map(\.title).contains("Copy All 4 into Book…"))
        model.selection = [AssetKey(.photo, "shore"), AssetKey(.photo, "old"), AssetKey(.file, "map")]
        XCTAssertTrue(model.buttons.map(\.title).contains("Copy 2 Selected into Book…"), "what is in the book already is not copied")
        model.kind = .photo
        let copy = model.buttons.first { $0.command == .copyIntoBook }
        XCTAssertEqual(copy?.title, "Copy 1 Selected into Book…")
        model.run(copy!)
        let remove = model.menu(for: model.selection).joined().first { $0.command == .remove }
        XCTAssertEqual(remove?.title, "Remove 2 Assets from Book")
        model.isEnabled = false
        model.run(remove!)
        XCTAssertEqual(run, ["copyIntoBook photo:old"], "a book that takes no edits is not changed")
        model.run(model.menu(for: [AssetKey(.photo, "old")]).joined().first { $0.command == .reveal }!)
        XCTAssertEqual(run.last, "reveal photo:old")
        // Assets that went are no longer selected.
        model.show([item(.photo, "shore")])
        XCTAssertEqual(model.selection, [AssetKey(.photo, "shore")])
    }

    func testOnlyFilesThatWereChosenGoToTheTrash() {
        let model = ManageAssetsModel()
        var trashed: [[String]] = []
        model.onTrash = { trashed.append($0) }
        model.show(unused: [.init(id: "a", name: "a", size: 1), .init(id: "b", name: "b", size: 2)])
        model.showsUnusedFiles = true
        model.trash()
        XCTAssertEqual(trashed, [], "nothing is chosen for the user")
        model.chosenFiles = ["b"]
        model.trash()
        XCTAssertEqual(trashed, [["b"]])
        model.show(unused: [.init(id: "a", name: "a", size: 1)])
        model.trash()
        XCTAssertEqual(trashed.count, 1, "nothing is left that may go")
        model.show(unused: [])
        XCTAssertFalse(model.showsUnusedFiles)
        XCTAssertEqual(model.chosenFiles, [])
    }

    func testCopyingAsksAndNamesWhatIsNotTakenFromItsOriginal() throws {
        func text(_ id: String, _ file: String, _ state: PictureReport.State) -> AssetItem { AssetItem(.text(.init()), source: id, name: "Its heading", fileName: file, provider: .linked, state: state) }
        let own = AssetItem(.photo(.init()), source: "q", name: "Own.jpg", fileName: "Own.jpg", provider: .package, state: .available)
        // Whatever is away or still loading.
        let question = CopyQuestion([text("a", "Away.md", .missing), text("b", "Here.md", .available),
                                     AssetItem(.photo(.init()), source: "p", name: "Loading.jpg", fileName: "Loading.jpg", provider: .linked, state: .pending), own])
        XCTAssertEqual(question.keys, ["markdown:a", "markdown:b", "photo:p"])
        let detail = try XCTUnwrap(question.words).detail
        XCTAssert(detail.contains("“Away.md” is not on this Mac"), detail)
        XCTAssertFalse(detail.contains("Here.md") || detail.contains("Loading.jpg"), detail)
        XCTAssertNil(CopyQuestion([own]).words)
    }
}
