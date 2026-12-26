import XCTest
@testable import ImageFlowUI

/// What the list of all assets shows and offers.
@MainActor
final class ManageAssetsTests: XCTestCase {
    private func item(_ kind: AssetKind, _ id: String, _ provider: String = "package", _ state: String? = "available", unused: Bool = true, repairs: [String] = []) -> AssetItem {
        var item = AssetItem(kind: kind, source: id, name: id.capitalized, fileName: id + ".file", provider: provider)
        (item.state, item.isUnused, item.repairs, item.path) = (state, unused, repairs, state == "available" ? "/" + id : nil)
        return item
    }
    private func model() -> ManageAssetsModel {
        let model = ManageAssetsModel()
        var old = item(.photo, "old", "lightroom")
        old.isOutOfDate = true
        var loading = item(.photo, "loading", "photos", "offline")
        loading.isPending = true
        model.show([item(.photo, "shore", unused: false), old, loading, item(.photo, "gone", "linked", "missing", repairs: ["locate", "locate-folder"]), item(.text, "shore", unused: false), item(.file, "map", "linked")])
        return model
    }

    func testOnlyWhatIsInViewIsActedOn() {
        let model = model()
        var run: [String] = []
        model.onCommand = { command, items in run.append("\(command) " + items.map(\.id).joined(separator: " ")) }
        XCTAssertTrue(model.buttons.map(\.title).contains("Copy All 4 into Book…"))
        model.selection = ["photo:shore", "photo:old", "file:map"]
        XCTAssertTrue(model.buttons.map(\.title).contains("Copy 2 Selected into Book…"), "what is in the book already is not copied")
        model.kind = .photo
        let copy = model.buttons.first { $0.command == .copy }
        XCTAssertEqual(copy?.title, "Copy 1 Selected into Book…")
        model.run(copy!)
        let remove = model.menu(for: model.selection).joined().first { $0.command == .remove }
        XCTAssertEqual(remove?.title, "Remove 2 Assets from Book")
        model.isEnabled = false
        model.run(remove!)
        XCTAssertEqual(run, ["copy photo:old"], "a book that takes no edits is not changed")
        model.run(model.menu(for: ["photo:old"]).joined().first { $0.command == .reveal }!)
        XCTAssertEqual(run.last, "reveal photo:old")
        // Assets that went are no longer selected.
        model.show([item(.photo, "shore")])
        XCTAssertEqual(model.selection, ["photo:shore"])
    }

    func testFilesThatAreToStay() {
        let model = ManageAssetsModel()
        var trashed: [[String]] = []
        model.onTrash = { trashed.append($0) }
        model.show(unused: [.init(id: "a", name: "a", size: 1), .init(id: "b", name: "b", size: 2)])
        (model.keptFiles, model.showsUnusedFiles) = (["a"], true)
        model.trash()
        XCTAssertEqual(trashed, [["b"]])
        model.show(unused: [.init(id: "a", name: "a", size: 1)])
        model.trash()
        XCTAssertEqual(trashed.count, 1, "nothing is left that may go")
        model.show(unused: [])
        XCTAssertFalse(model.showsUnusedFiles)
        XCTAssertEqual(model.keptFiles, [])
    }
}
