import AppKit
import ImageFlowBookCore
@testable import ImageFlowCanvas
import XCTest

/// The controls of settings as `InspectorModel` describes them: groups in groups, lists, dates, files, limits.
@MainActor
final class SettingControlsTests: XCTestCase {
    private typealias Item = InspectorModel.Item
    private var window: NSWindow!
    private var committed: [Value] = []

    private func item(_ key: String, _ parameter: Parameter, _ value: Value, description: String? = nil, when: ControlCondition? = nil) -> Item {
        .field(.init(target: ParameterAddress(sheet: "coast", key: ExactString(key)), parameter: parameter, label: parameter.label, description: description, value: value, when: when))
    }
    private func condition(_ key: String, _ value: Value) -> ControlCondition {
        var when = ControlCondition()
        when[key] = [value]
        return when
    }
    private func settings(_ items: [Item], _ values: [(ExactString, Value)] = []) -> InspectorForm.Settings {
        var record = Record()
        for (key, value) in values { record.set(key, value) }
        return .init(items: items, values: record)
    }
    /// In a window, so that its fields can be typed into.
    private func box(_ settings: InspectorForm.Settings, files: [InspectorForm.File]? = []) -> SettingsBox {
        _ = NSApplication.shared
        let box = SettingsBox(settings.items, showsFilesOnly: files == nil)
        box.onCommit = { [weak self] _, value in self?.committed.append(value) }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(box.stack)
        box.show(settings, files: files, enabled: true, basis: nil)
        return box
    }
    private func views<V: NSView>(_ type: V.Type, in view: NSView) -> [V] { view.subviews.flatMap { sub in (sub as? V).map { [$0] } ?? [] + views(type, in: sub) } }
    private func texts(_ view: NSView) -> [String] { views(NSTextField.self, in: view).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue) }
    private func press(_ words: String, in box: SettingsBox) throws {
        let button = try XCTUnwrap(views(NSButton.self, in: box.stack).first { $0.accessibilityLabel() == words || $0.title == words }, words)
        XCTAssertTrue(button.isEnabled, words)
        button.sendAction(button.action, to: button.target)
    }

    // MARK: Groups

    func testAGroupInAGroupShowsWithBothConditions() {
        let word = Parameter(.string(maxLength: nil, isMarkdown: false), label: "Word")
        let inner = Item.group(.init(label: "Inner", when: condition("deep", .bool(true)), items: [item("word", word, .text("a"))]))
        let outer = Item.group(.init(label: "Outer", description: "What it is for", when: condition("mode", .text("on")), items: [inner]))
        let all = [item("first", word, .text("b")), outer]
        let shown = settings(all, [("mode", .text("on")), ("deep", .bool(true))]), box = box(shown)
        XCTAssertEqual(box.visibleFields.map(\.target.editPath), ["first", "word"])
        XCTAssertTrue(texts(box.stack).contains("Outer"))
        XCTAssertTrue(texts(box.stack).contains("What it is for"))
        // The outer group has nothing left to show, and goes with its heading.
        box.show(settings(all, [("mode", .text("on")), ("deep", .bool(false))]), files: [], enabled: true, basis: nil)
        XCTAssertEqual(box.visibleFields.map(\.target.editPath), ["first"])
        XCTAssertFalse(texts(box.stack).contains("Outer"))
    }

    func testAParameterSaysWhatItIsForInATooltipAndAControlBelow() throws {
        let word = Parameter(.string(maxLength: nil, isMarkdown: false), label: "Word", description: "Of the parameter")
        let plain = box(settings([item("a", word, .text(""))]))
        XCTAssertEqual(plain.controls[0].stack.toolTip, "Of the parameter")
        XCTAssertFalse(texts(plain.stack).contains("Of the parameter"))
        let described = box(settings([item("a", word, .text(""), description: "Of the control")]))
        XCTAssertNil(described.controls[0].stack.toolTip)
        XCTAssertTrue(texts(described.stack).contains("Of the control"))
    }

    // MARK: Texts

    func testATextOverItsLimitIsNotCommittedAndStays() throws {
        let word = Parameter(.string(maxLength: 5, isMarkdown: true), label: "Word"), shown = settings([item("word", word, .text("one"))]), box = box(shown)
        let field = try XCTUnwrap(views(NSTextField.self, in: box.stack).first { $0.isEditable })
        XCTAssertTrue(box.controls[0].beginTyping(" *two*"))
        XCTAssertTrue(texts(box.stack).contains("7 / 5"), "marks of formatting do not count")
        box.controls[0].commitPending()
        XCTAssertEqual(committed, [])
        XCTAssertTrue(texts(box.stack).contains("Enter a value within the field’s limits."))
        window.makeFirstResponder(nil)
        box.show(shown, files: [], enabled: true, basis: nil)
        XCTAssertEqual(field.stringValue, "one *two*", "the user can mend it")
        field.stringValue = "*five*"
        field.sendAction(field.action, to: field.target)
        XCTAssertEqual(committed, [.text("*five*")])
        XCTAssertFalse(texts(box.stack).contains("Enter a value within the field’s limits."))
    }

    // MARK: Dates

    private func date(_ precision: Parameter.Precision, _ value: String) throws -> (box: SettingsBox, picker: NSDatePicker) {
        let day = Parameter(.date(min: "2020-02-01", max: "2030-12-31"), label: "Day", precision: precision), box = box(settings([item("day", day, .text(ExactString(value)))]))
        return (box, try XCTUnwrap(views(NSDatePicker.self, in: box.stack).first))
    }
    func testADateIsCommittedOnceTheUserPauses() throws {
        let (box, picker) = try date(.day, "2024-02-28")
        XCTAssertEqual(picker.dateValue.timeIntervalSince1970, 1_709_078_400)
        picker.dateValue = Date(timeIntervalSince1970: 1_709_164_800)
        picker.sendAction(picker.action, to: picker.target)
        XCTAssertEqual(committed, [])
        XCTAssertEqual(box.uncommitted(in: nil)?.value, .text("2024-02-29"))
        box.commitPending()
        XCTAssertEqual(committed, [.text("2024-02-29")])
        XCTAssertNil(box.uncommitted(in: nil))
    }
    func testAMonthIsSavedByItsFirstDay() throws {
        let (box, picker) = try date(.month, "2024-02-01")
        XCTAssertEqual(picker.datePickerElements, .yearMonth)
        picker.dateValue = Date(timeIntervalSince1970: 1_713_139_200)   // 15 April 2024
        picker.sendAction(picker.action, to: picker.target)
        box.commitPending()
        XCTAssertEqual(committed, [.text("2024-04-01")])
    }

    // MARK: Files

    private let files = [InspectorForm.File(id: "fl-1", name: "track.GPX", path: "files/track.GPX"), .init(id: "fl-2", name: "data.csv", path: "files/data.csv")]

    func testAFileIsChosenAmongThoseOfItsTypes() throws {
        let track = Parameter(.file(accepts: [".gpx"]), label: "Track"), box = box(settings([item("track", track, .text(""))]), files: files)
        let popUp = try XCTUnwrap(views(NSPopUpButton.self, in: box.stack).first)
        XCTAssertEqual(popUp.itemArray.map(\.title), ["No file", "track.GPX", "", "Choose File…"])
        popUp.selectItem(at: 1)
        popUp.sendAction(popUp.action, to: popUp.target)
        XCTAssertEqual(committed, [.text("fl-1")])
        box.show(settings([item("track", track, .text("fl-9"))]), files: files, enabled: true, basis: nil)
        XCTAssertEqual(popUp.titleOfSelectedItem, "Missing file")
    }
    func testAFileIsOnlyShownWhereNoneCanBeChosen() {
        let box = box(settings([item("track", Parameter(.file(accepts: []), label: "Track"), .text("fl-1"))]), files: nil)
        XCTAssertEqual(views(NSPopUpButton.self, in: box.stack).count, 0)
        XCTAssertTrue(texts(box.stack).contains("fl-1"))
    }

    // MARK: Lists

    private var stops: Parameter {
        var fields = OrderedMap<Parameter>()
        fields["name"] = Parameter(.string(maxLength: nil, isMarkdown: true), label: "Name", defaultValue: .text(""))
        fields["days"] = Parameter(.number(min: 0, max: 9, isInteger: true), label: "Days", defaultValue: .number(1), unit: "d")
        return Parameter(.list(item: fields, min: 1, max: 3), label: "Stops")
    }
    private func stop(_ id: String, _ name: String, _ days: Double = 1) -> Value {
        var record = Record()
        record.set("id", .text(ExactString(id)))
        record.set("name", .text(ExactString(name)))
        record.set("days", .number(days))
        return .record(record)
    }
    private func list(_ items: [Value]) -> InspectorForm.Settings { settings([item("stops", stops, .list(items))]) }

    func testAListNamesItsItemsAndMovesThem() throws {
        let box = box(list([stop("a", "*Bern*", 2), stop("b", "Basel")]))
        XCTAssertTrue(views(NSButton.self, in: box.stack).contains { $0.title == "Bern · 2 d" })
        try press("Move Stops 1 down", in: box)
        XCTAssertEqual(committed, [.list([stop("b", "Basel"), stop("a", "*Bern*", 2)])])
    }
    func testChangesInQuickSuccessionBuildOnEachOther() throws {
        let first = [stop("a", "A"), stop("b", "B"), stop("c", "C")], box = box(list(first))
        try press("Move Stops 1 down", in: box)
        try press("Move Stops 2 down", in: box)
        let once = [stop("b", "B"), stop("a", "A"), stop("c", "C")], twice = [stop("b", "B"), stop("c", "C"), stop("a", "A")]
        XCTAssertEqual(committed, [.list(once), .list(twice)])
        // The book gets there one after the other, and is asked in between more than once.
        for state in [first, once, once] {
            box.show(list(state), files: [], enabled: true, basis: nil)
            XCTAssertTrue(views(NSButton.self, in: box.stack).contains { $0.title == "A · 1 d" && $0.tag == 2 }, "the last change stays on show")
        }
        box.show(list(twice), files: [], enabled: true, basis: nil)
        // From here on what comes is news.
        box.show(list([stop("z", "Z")]), files: [], enabled: true, basis: nil)
        XCTAssertTrue(views(NSButton.self, in: box.stack).contains { $0.title == "Z · 1 d" && $0.tag == 0 })
    }
    func testAnItemOpensToItsFieldsAndANewOneIsOpen() throws {
        let box = box(list([stop("a", "Bern")]))
        XCTAssertFalse(box.controls[0].beginTyping("x"))
        try press("Bern · 1 d", in: box)
        XCTAssertTrue(box.controls[0].beginTyping("e"))
        XCTAssertEqual(box.uncommitted(in: window.firstResponder)?.value, .list([stop("a", "Berne")]))
        // A button of the list takes along what is being typed.
        try press("Add to Stops", in: box)
        guard committed.count == 2, let items = committed[1].list, items.count == 2 else { return XCTFail("\(committed)") }
        XCTAssertEqual(committed[0], .list([stop("a", "Berne")]))
        XCTAssertEqual(items[0], stop("a", "Berne"))
        XCTAssertEqual(items[1].record?["days"], .number(1))
        XCTAssertNotNil(items[1].record?["id"]?.text)
        XCTAssertTrue(box.controls[0].beginTyping("Chur"), "the new item is open")
        box.commitPending()
        XCTAssertEqual(committed.last?.list?.last?.record?["name"], .text("Chur"))
    }
    func testWhatIsTypedInAnItemStaysWithItWhenTheListChanges() throws {
        let box = box(list([stop("a", "Bern")]))
        try press("Bern · 1 d", in: box)
        XCTAssertTrue(box.controls[0].beginTyping("e"))
        box.show(list([stop("b", "Basel"), stop("a", "Bern", 4)]), files: [], enabled: true, basis: nil)
        XCTAssertEqual(committed, [.list([stop("b", "Basel"), stop("a", "Berne", 4)])])
    }
    func testAListKeepsItsLimits() throws {
        let box = box(list([stop("a", "A"), stop("b", "B"), stop("c", "C")]))
        XCTAssertTrue(texts(box.stack).contains("At most 3."))
        let buttons = views(NSButton.self, in: box.stack)
        XCTAssertFalse(try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "Add to Stops" }).isEnabled)
        XCTAssertFalse(try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "Duplicate Stops 1" }).isEnabled)
        try press("Remove Stops 1", in: box)
        try press("Remove Stops 1", in: box)
        XCTAssertFalse(try XCTUnwrap(views(NSButton.self, in: box.stack).first { $0.accessibilityLabel() == "Remove Stops 1" }).isEnabled, "it needs one")
        XCTAssertEqual(committed.last, .list([stop("c", "C")]))
    }

    // MARK: What the page has marked

    func testMarksAreKeptForEachLayoutAndTextsForTheSheetOnShow() {
        func mark(_ edits: [String], _ order: Int, owner: PageMarkOwner? = nil) -> PageMark { PageMark(edits: edits, occurrence: 0, order: order, owner: owner) }
        var memory = PageMarkMemory()
        let coast = PageMarks(spread: "coast", places: [.init(page: nil, layout: "hero", targets: [
            mark(["subtitle"], 1), mark(["title", "document.name"], 0), mark(["title", "document.name"], 2), mark(["boxes.main.credit"], -1, owner: .init(type: "photo", id: "main")),
        ])])
        XCTAssertNil(memory.marks(of: "hero", template: "t"))
        XCTAssertTrue(memory.take(coast, template: "t"))
        XCTAssertFalse(memory.take(coast, template: "t"))
        XCTAssertEqual(memory.marks(of: "hero", template: "t")?.count, 4)
        XCTAssertEqual(memory.marks(of: "hero", template: "t")?.last?.owner, .box("main"))
        XCTAssertNil(memory.marks(of: "hero", template: "changed"))
        XCTAssertEqual(memory.texts(on: .init(sheet: "coast", page: nil), layout: "hero").map(\.edits), [["title", "document.name"], ["subtitle"]])
        XCTAssertEqual(memory.texts(on: .init(sheet: "coast", page: nil), layout: "grid").count, 0)
        _ = memory.take(PageMarks(spread: "dunes", places: []), template: "t")
        XCTAssertNotNil(memory.marks(of: "hero", template: "t"), "of every sheet with the layout")
        XCTAssertEqual(memory.texts(on: .init(sheet: "coast", page: nil), layout: "hero").count, 0)
    }
    func testAMarkedTextIsNamedByTheSettingsItEdits() {
        let word = Parameter(.string(maxLength: nil, isMarkdown: false), label: "Title")
        let field = InspectorModel.Field(target: ParameterAddress(sheet: "coast", key: "title"), parameter: word, label: "Title", value: .text(""))
        let row = SpreadContentItem(PageMark(edits: ["title", "gone"], occurrence: 2, order: 0), fields: [field], page: "left")
        XCTAssertEqual(row, SpreadContentItem(id: "field:title gone@left", kind: "text", label: "Title", value: "Empty", page: "left", edits: ["title", "gone"], occurrence: 2))
        let formatted = Parameter(.string(maxLength: nil, isMarkdown: true), label: "Title")
        let quiet = InspectorModel.Field(target: ParameterAddress(sheet: "coast", key: "title"), parameter: formatted, label: "Title", value: .text("Quiet **light**\nover water"))
        XCTAssertEqual(SpreadContentItem(PageMark(edits: ["title"], occurrence: 0, order: 0), fields: [quiet], page: nil)?.value, "Quiet light over water")
        XCTAssertNil(SpreadContentItem(PageMark(edits: ["gone"], occurrence: 0, order: 0), fields: [field], page: nil))
    }
}
