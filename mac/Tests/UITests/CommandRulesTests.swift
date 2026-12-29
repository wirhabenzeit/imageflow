import XCTest
@testable import ImageFlowUI

/// Which commands an asset and a spread have, whatever menu, key or action asks.
final class CommandRulesTests: XCTestCase {
    private let editable = AssetCommandContext(acceptsEdits: true, canPlace: true), readOnly = AssetCommandContext(acceptsEdits: false, canPlace: true)
    private static let files = ["locate", "locate-folder"], repairs: [AssetCommand] = [.locate, .locateFolder, .retry, .launchLightroom, .allowPhotos]

    private func photo(_ state: String?, isPending: Bool = false, provider: String = "linked", repairs: [String] = files) -> AssetSubject {
        AssetSubject(kind: .photo, id: "shore", provider: provider, state: state, isPending: isPending, repairs: repairs, hasFile: state == "available")
    }
    private func offered(_ commands: [AssetCommand], _ chosen: [AssetSubject], _ context: AssetCommandContext? = nil) -> [AssetCommand] {
        commands.filter { AssetCommandRules.offer($0, for: chosen, in: context ?? editable) != nil }
    }
    private func allowed(_ commands: [AssetCommand], _ chosen: [AssetSubject], _ context: AssetCommandContext? = nil) -> [AssetCommand] {
        commands.filter { AssetCommandRules.allows($0, for: chosen, in: context ?? editable) }
    }

    // MARK: Assets

    func testAPhotoIsRepairedOnlyOnceItCannotBeHad() {
        XCTAssertEqual(offered(Self.repairs, [photo("unreadable", isPending: true)]), [], "it is still loading")
        XCTAssertEqual(offered(Self.repairs, [photo("unreadable")]), [.locate, .locateFolder], "it could not be read")
        XCTAssertEqual(offered(Self.repairs, [photo("available")]), [], "it is back")
        XCTAssertEqual(offered(Self.repairs, [photo(nil)]), [], "nothing is known yet")
        // Each provider has a way of its own, and Retry is for one that has none.
        XCTAssertEqual(offered(Self.repairs, [photo("offline", provider: "lightroom", repairs: ["launch"])]), [.retry, .launchLightroom])
        XCTAssertEqual(offered(Self.repairs, [photo("offline", isPending: true, provider: "lightroom", repairs: ["launch"])]), [])
        XCTAssertEqual(offered(Self.repairs, [photo("denied", provider: "photos", repairs: ["allow"])]), [.retry, .allowPhotos])
        XCTAssertEqual(offered(Self.repairs, [photo("missing", provider: "photos", repairs: [])]), [.retry])
        // Of several, only those that are broken.
        var other = photo("unreadable", isPending: true)
        other.provider = "package"
        let offer = AssetCommandRules.offer(.locateFolder, for: [photo("missing"), other], in: editable)
        XCTAssertEqual(offer?.subjects, [photo("missing")])
        XCTAssertNil(AssetCommandRules.offer(.locate, for: [photo("missing"), photo("missing")], in: editable), "one at a time")
    }

    /// The strip and Manage Assets have an asset each in a form of its own.
    func testBothListsHaveTheSameRepairs() {
        func strip(_ state: String, _ isPending: Bool?) -> AssetSubject {
            AssetSubject(.photo(PhotoAsset(id: "shore", title: "Shore", fileName: "shore.jpg", thumbnailPath: nil, originalPath: nil, rating: nil, flag: nil, usage: "", unused: true, aspectRatio: nil,
                                           provider: "linked", sourceState: state, repairs: Self.files, sourcePending: isPending)))
        }
        func managed(_ state: String, _ isPending: Bool) -> AssetSubject {
            var item = AssetItem(kind: .photo, source: "shore", name: "Shore", fileName: "shore.jpg", provider: "linked")
            (item.state, item.isPending, item.repairs) = (state, isPending, Self.files)
            return AssetSubject(item)
        }
        XCTAssertEqual(strip("unreadable", true), managed("unreadable", true))
        for (state, isPending, expected) in [("unreadable", true, []), ("unreadable", false, [.locate, .locateFolder]), ("available", false, [])] as [(String, Bool, [AssetCommand])] {
            XCTAssertEqual(offered(Self.repairs, [strip(state, isPending ? true : nil)]), expected)
            XCTAssertEqual(offered(Self.repairs, [managed(state, isPending)]), expected)
        }
    }

    func testABookForReadingOnlyKeepsWhatChangesNothing() {
        let text = AssetSubject(kind: .text, id: "note", provider: "package", state: "available", hasFile: true, sheets: [2])
        let all: [AssetCommand] = [.edit, .quickLook, .placeOnCurrentSpread, .rename, .reveal, .openInApp, .goTo(2), .remove]
        XCTAssertEqual(allowed(all, [text]), all)
        XCTAssertEqual(allowed(all, [text], readOnly), [.quickLook, .reveal, .openInApp, .goTo(2)])
        XCTAssertEqual(offered(all, [text], readOnly), all, "they stay in the menu, switched off")
        XCTAssertEqual(allowed([.locate, .locateFolder, .copyIntoBook], [photo("missing")], readOnly), [])
        XCTAssertEqual(allowed([.goTo(3)], [text]), [], "it is not on that sheet any more")
    }

    func testPhotosAndTextsArePlacedWhileASheetIsOpen() {
        let text = AssetSubject(kind: .text, id: "note", state: "available"), file = AssetSubject(kind: .file, id: "track", state: "available")
        for one in [photo("available"), text] {
            XCTAssertTrue(AssetCommandRules.allows(.placeOnCurrentSpread, for: [one], in: editable))
            XCTAssertFalse(AssetCommandRules.allows(.placeOnCurrentSpread, for: [one], in: readOnly))
            XCTAssertFalse(AssetCommandRules.allows(.placeOnCurrentSpread, for: [one], in: .init(acceptsEdits: true, canPlace: false)), "no sheet is open")
        }
        XCTAssertNil(AssetCommandRules.offer(.placeOnCurrentSpread, for: [file], in: editable))
        XCTAssertNil(AssetCommandRules.offer(.placeOnCurrentSpread, for: [], in: editable))
        XCTAssertEqual(AssetCommandRules.offer(.placeOnCurrentSpread, for: [photo("available"), text], in: editable)?.subjects, [photo("available")], "of one kind")
    }

    func testOnlyAFileOfTheBookGetsAnotherName() {
        func may(_ kind: AssetKind, _ provider: String, _ state: String) -> Bool { AssetCommandRules.allows(.rename, for: [.init(kind: kind, id: "a", provider: provider, state: state)], in: editable) }
        XCTAssertEqual([may(.text, "package", "available"), may(.file, "package", "available")], [true, true])
        XCTAssertEqual([may(.photo, "package", "available"), may(.text, "linked", "available"), may(.file, "package", "missing")], [false, false, false])
    }

    /// A choice that was offered a while ago is for the assets as they are now.
    @MainActor
    func testManageAssetsAsksAgainAsAChoiceIsMade() throws {
        func item(_ state: String, isPending: Bool = false) -> AssetItem {
            var item = AssetItem(kind: .photo, source: "shore", name: "Shore", fileName: "shore.jpg", provider: "linked")
            (item.state, item.isPending, item.repairs) = (state, isPending, Self.files)
            return item
        }
        let model = ManageAssetsModel()
        var run: [ManageAssetsModel.Command] = []
        model.onCommand = { command, _ in run.append(command) }
        func locate() -> ManageAssetsModel.Choice? { model.menu(for: ["photo:shore"]).joined().first { $0.command == .locate } }
        model.show([item("unreadable", isPending: true)])
        XCTAssertNil(locate())
        XCTAssertFalse(model.buttons.contains { $0.command == .locateFolder })
        model.show([item("unreadable")])
        let choice = try XCTUnwrap(locate()), remove = try XCTUnwrap(model.menu(for: ["photo:shore"]).joined().first { $0.command == .remove })
        model.run(choice)
        XCTAssertEqual(run, [.locate])
        model.show([item("available")])
        XCTAssertNil(locate())
        model.run(choice)
        XCTAssertEqual(run, [.locate], "it was found meanwhile")
        model.isEnabled = false
        model.run(remove)
        model.isEnabled = true
        model.show([])
        model.run(remove)
        XCTAssertEqual(run, [.locate], "it takes no edits, and then the photo is gone")
    }

    // MARK: Spreads

    private static let all: [SpreadCommand] = [.newSpread, .duplicate, .delete, .moveUp, .moveDown, .moveToStart, .moveToEnd, .swapPages]

    /// The cover, two spreads and a closing page, which stays where it is.
    private let state = SidebarState(
        ids: [".cover", "a", "b", "end"], movable: [false, true, true, false], swappable: [false, true, false, false], canUndo: false, canRedo: false,
        actions: [
            .none,
            .init(add: true, duplicate: true, delete: true, up: false, down: true, start: false, end: true),
            .init(add: true, duplicate: true, delete: true, up: true, down: false, start: true, end: false),
            .init(add: false, duplicate: false, delete: true, up: false, down: false, start: false, end: false),
        ],
        layouts: [.none, .init(current: "grid", choices: [.init(id: "grid", label: "Grid"), .init(id: "wide", label: "Wide")]), .none, .none])

    private func context(_ state: SidebarState?, acceptsEdits: Bool = true) -> SpreadCommandContext {
        .init(state, acceptsEdits: acceptsEdits) { ids in
            ids == ["a", "b"] ? .init(add: false, duplicate: true, delete: true, up: false, down: false, start: false, end: false) : .none
        }
    }
    private func allowed(_ ids: [String], of commands: [SpreadCommand] = all, _ state: SidebarState? = nil, acceptsEdits: Bool = true) -> [SpreadCommand] {
        commands.filter { SpreadCommandRules.allows($0, on: ids, in: context(state ?? self.state, acceptsEdits: acceptsEdits)) }
    }

    func testASpreadHasWhatItsPlaceAllows() {
        XCTAssertEqual(allowed([".cover"]), [])
        XCTAssertEqual(allowed(["a"]), [.newSpread, .duplicate, .delete, .moveDown, .moveToEnd, .swapPages])
        XCTAssertEqual(allowed(["b"]), [.newSpread, .duplicate, .delete, .moveUp, .moveToStart])
        XCTAssertEqual(allowed(["end"]), [.delete], "the book has one closing page")
        for ids in [["a"], ["b"], ["a", "b"]] { XCTAssertEqual(allowed(ids, acceptsEdits: false), [], "for reading only") }
        XCTAssertFalse(SpreadCommandRules.allows(.delete, on: ["a"], in: .init(nil, acceptsEdits: true)), "the book is not there yet")
    }

    func testSeveralSpreadsHaveWhatAllOfThemAllow() {
        XCTAssertEqual(allowed(["a", "b"]), [.duplicate, .delete], "two spreads do not swap their pages")
        XCTAssertEqual(allowed([".cover", "a"]), [])
        XCTAssertFalse(SpreadCommandRules.allows(.delete, on: ["a", "b"], in: .init(state, acceptsEdits: true)), "one at a time where nothing is known of several")
    }

    func testASpreadMovesPastNoneThatStays() {
        func moves(_ id: String) -> [Int] { (-1...4).filter { SpreadCommandRules.allows(.move(to: $0), on: [id], in: context(state)) } }
        XCTAssertEqual(moves("a"), [2])
        XCTAssertEqual(moves("b"), [1])
        XCTAssertEqual(moves(".cover") + moves("end"), [])
    }

    func testALayoutIsOneOfThoseTheSpreadHas() {
        XCTAssertEqual(allowed(["a"], of: [.chooseLayout("wide"), .chooseLayout("other")]), [.chooseLayout("wide")])
        XCTAssertEqual(allowed(["b"], of: [.chooseLayout("wide")]), [])
    }

    func testTheCoverIsHiddenInABookForReadingOnlyToo() {
        XCTAssertEqual(allowed([], of: [.toggleCover], acceptsEdits: false), [.toggleCover])
        XCTAssertEqual(allowed([], of: [.toggleCover], SidebarState(ids: ["a"], movable: [true], swappable: [false], canUndo: false, canRedo: false)), [])
    }

    func testABookWithoutSpreadsGetsItsFirst() {
        for ids in [[], [".cover"]] {
            let empty = SidebarState(ids: ids, movable: ids.map { _ in false }, swappable: ids.map { _ in false }, canUndo: false, canRedo: false)
            XCTAssertEqual(allowed(ids, empty), [.newSpread])
            XCTAssertEqual(allowed(ids, empty, acceptsEdits: false), [])
        }
    }

    /// The menu was opened, or the drag begun, before the book became another one.
    func testACommandForABookThatChangedMeanwhile() {
        let without = SidebarState(ids: [".cover", "b", "end"], movable: [false, true, false], swappable: [false, false, false], canUndo: false, canRedo: false,
                                   actions: [.none, .init(add: true, duplicate: true, delete: true, up: false, down: false, start: false, end: false), .none])
        XCTAssertEqual(allowed(["a"], without), [], "the spread is gone, and no other is taken for it")
        XCTAssertEqual(allowed(["a", "b"], without), [])
        XCTAssertEqual(allowed(["b"], without), [.newSpread, .duplicate, .delete], "it cannot move any more")
        // A place in the list is one of the list it was chosen in.
        let move = SpreadCommand.move(to: 2)
        XCTAssertTrue(SpreadCommandRules.allows(move, on: ["a"], listed: state.ids, in: context(state)))
        XCTAssertFalse(SpreadCommandRules.allows(move, on: ["a"], listed: [".cover", "b", "a", "end"], in: context(state)))
        XCTAssertTrue(SpreadCommandRules.allows(.delete, on: ["a"], listed: [".cover", "b", "a", "end"], in: context(state)), "it means the same wherever the spread is")
    }

    func testTheNamesOfTheMenus() {
        XCTAssertEqual(["add", "duplicate", "delete", "up", "down", "start", "end", "swap"].map { SpreadCommand($0) }, Self.all)
        XCTAssertEqual(SpreadCommand("move", target: 3), .move(to: 3))
        XCTAssertEqual([SpreadCommand("move"), SpreadCommand("undo"), SpreadCommand("")], [nil, nil, nil])
    }

    @MainActor
    func testSidebarDeleteSpreadMenuCapturesSpreadIDAcrossInterveningRemovalAndReorder() throws {
        func sheets(_ ids: [String]) -> ([SheetItem], SidebarState) {
            let items = ids.map { SheetItem(url: URL(fileURLWithPath: "/tmp/\($0).png")) }
            let acts = ids.map { _ in SidebarSheetActions(add: true, duplicate: true, delete: true, up: true, down: true, start: true, end: true) }
            let state = SidebarState(ids: ids, movable: ids.map { _ in true }, swappable: ids.map { _ in false }, canUndo: false, canRedo: false, actions: acts)
            return (items, state)
        }
        let model = SidebarModel()
        var ran: [(String, Int)] = []
        model.onAction = { ran.append(($0, $1)) }

        let (initialItems, initialState) = sheets(["a", "b", "c"])
        model.update(items: initialItems, state: initialState, selection: 0)
        let menu = try XCTUnwrap(model.menu(for: 0))
        guard case .item(_, _, _, let deleteA) = menu.last else { return XCTFail("Expected Delete Spread item") }

        // Remove A while the context menu is open; B becomes selected at index 0.
        let (afterRemovalItems, afterRemovalState) = sheets(["b", "c"])
        model.update(items: afterRemovalItems, state: afterRemovalState, selection: 0)
        deleteA()
        XCTAssertTrue(ran.isEmpty, "Deleting removed spread A must not delete spread B")

        // If A was reordered from index 0 to index 2 instead of removed, the captured menu still targets A at index 2.
        model.update(items: initialItems, state: initialState, selection: 0)
        let menu2 = try XCTUnwrap(model.menu(for: 0))
        guard case .item(_, _, _, let deleteA2) = menu2.last else { return XCTFail("Expected Delete Spread item") }
        let (reorderedItems, reorderedState) = sheets(["b", "c", "a"])
        model.update(items: reorderedItems, state: reorderedState, selection: 0)
        deleteA2()
        XCTAssertEqual(ran.count, 1)
        XCTAssertEqual(ran.first?.0, "delete")
        XCTAssertEqual(ran.first?.1, 2, "Must delete A at its new index 2, not B at index 0")
    }
}
