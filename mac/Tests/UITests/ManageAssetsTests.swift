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

    func testWhatIsShown() {
        let model = model()
        XCTAssertEqual(model.shown.count, 6)
        model.needsAttentionOnly = true
        XCTAssertEqual(model.shown.map(\.id), ["photo:old", "photo:gone"], "what is loading needs nothing")
        model.kind = .text
        XCTAssertEqual(model.shown, [])
        model.showAll()
        XCTAssertFalse(model.isNarrowed)
        model.search = "SHÖre file"
        XCTAssertEqual(model.shown.map(\.id), ["photo:shore", "markdown:shore"], "every word, in the name or the file's, by any case and accent")
        model.kind = .photo
        XCTAssertEqual(model.shown.map(\.id), ["photo:shore"])
        model.showAll()
        model.placement = .placed
        XCTAssertEqual(model.shown.map(\.id), ["photo:shore", "markdown:shore"])
        model.showAll()
        model.order = [KeyPathComparator(\.name, comparator: .localizedStandard, order: .reverse)]
        XCTAssertEqual(model.shown.last?.name, "Gone")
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

    func testRepairs() {
        let model = model(), buttons = model.buttons
        XCTAssertEqual(buttons.first { $0.command == .locateFolder }?.items.map(\.id), ["photo:gone"])
        XCTAssertEqual(buttons.first { $0.command == .refresh }?.title, "Refresh 1 Photo from Lightroom Classic")
        XCTAssertFalse(buttons.contains { $0.command == .launchLightroom || $0.command == .allowPhotos })
        let gone = model.menu(for: ["photo:gone"]).joined()
        XCTAssertTrue(gone.contains { $0.command == .locate && $0.isEnabled })
        XCTAssertFalse(gone.contains { ($0.command == .reveal || $0.command == .quickLook) && $0.isEnabled }, "there is no file")
        XCTAssertFalse(model.menu(for: ["file:map"]).joined().contains { $0.command == .rename && $0.isEnabled }, "a linked original keeps its name")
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

    func testTheFilterOfTheStrip() throws {
        var filter = AssetFilter(placement: .unused)
        filter.needsAttention = true
        XCTAssertEqual(filter.summary(for: .file), "Unused · Needs Attention")
        let chip = try XCTUnwrap(filter.chips(for: .file).first { $0.key == "attention" })
        XCTAssertEqual(chip.remove, .unused)
        XCTAssertFalse(AssetFilter.needsAttention(state: nil, isPending: false, isOutOfDate: false), "not known yet")
        XCTAssertFalse(AssetFilter.needsAttention(state: "offline", isPending: true, isOutOfDate: true))
        XCTAssertTrue(AssetFilter.needsAttention(state: "available", isPending: false, isOutOfDate: true))
    }
}
