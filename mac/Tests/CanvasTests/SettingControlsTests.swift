import AppKit
import ImageFlowBookCore
@testable import ImageFlowCanvas
import ImageFlowUI
import SwiftUI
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
    private func model(_ settings: InspectorForm.Settings, files: [InspectorForm.File]? = []) -> SettingsModel {
        let model = SettingsModel(settings.items, showsFilesOnly: files == nil)
        model.onCommit = { [weak self] _, value in self?.committed.append(value) }
        model.show(settings, files: files, enabled: true, basis: nil)
        return model
    }
    private func list(of model: SettingsModel) throws -> SettingList { try XCTUnwrap(model.states[0].list) }
    /// The model on show in a window, so that its fields can be typed into.
    private func show(_ model: SettingsModel) -> NSView {
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: SettingsView(settings: model))
        window.contentView = view
        settle()
        return view
    }
    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        window.contentView?.layoutSubtreeIfNeeded()
    }
    private func views<V: NSView>(_ type: V.Type, in view: NSView) -> [V] { view.subviews.flatMap { sub in (sub as? V).map { [$0] } ?? [] + views(type, in: sub) } }

    // MARK: Groups

    func testAGroupInAGroupShowsWithBothConditions() {
        let word = Parameter(.string(maxLength: nil, isMarkdown: false), label: "Word")
        let inner = Item.group(.init(label: "Inner", when: condition("deep", .bool(true)), items: [item("word", word, .text("a"))]))
        let outer = Item.group(.init(label: "Outer", description: "What it is for", when: condition("mode", .text("on")), items: [inner]))
        let all = [item("first", word, .text("b")), outer]
        let shown = settings(all, [("mode", .text("on")), ("deep", .bool(true))]), model = model(shown)
        XCTAssertEqual(model.visibleFields.map(\.target.editPath), ["first", "word"])
        guard case .group(let group) = model.nodes[1] else { return XCTFail("a group") }
        XCTAssertTrue(group.isShown)
        XCTAssertEqual([group.label, group.description], ["Outer", "What it is for"])
        // The outer group has nothing left to show, and goes with its heading.
        model.show(settings(all, [("mode", .text("on")), ("deep", .bool(false))]), files: [], enabled: true, basis: nil)
        XCTAssertEqual(model.visibleFields.map(\.target.editPath), ["first"])
        XCTAssertFalse(group.isShown)
    }

    // MARK: Texts

    func testATextOverItsLimitIsNotCommittedAndStays() throws {
        let word = Parameter(.string(maxLength: 5, isMarkdown: true), label: "Word"), shown = settings([item("word", word, .text("one"))]), model = model(shown), state = model.states[0]
        XCTAssertTrue(state.beginTyping(" *two*"))
        XCTAssertEqual(state.length?.count, 7, "marks of formatting do not count")
        XCTAssertEqual(state.length?.limit, 5)
        model.commitPending()
        XCTAssertEqual(committed, [])
        XCTAssertTrue(state.hasProblem)
        model.show(shown, files: [], enabled: true, basis: nil)
        XCTAssertEqual(state.text, "one *two*", "the user can mend it")
        state.text = "*five*"
        state.submit()
        XCTAssertEqual(committed, [.text("*five*")])
        XCTAssertFalse(state.hasProblem)
    }

    func testWhatIsTypedStaysWithItsCaretWhenTheBookChanges() throws {
        let word = Parameter(.string(maxLength: nil, isMarkdown: false), label: "Word"), size = Parameter(.number(min: 0, max: 20, isInteger: true), label: "Size")
        func shown(_ text: String, _ number: Double) -> InspectorForm.Settings { settings([item("word", word, .text(ExactString(text))), item("size", size, .number(number))]) }
        let model = model(shown("one", 3)), view = show(model)
        let field = try XCTUnwrap(views(NSTextField.self, in: view).first { $0.isEditable && $0.stringValue == "one" })
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("X", replacementRange: NSRange(location: 1, length: 0))
        settle()
        XCTAssertEqual(model.uncommitted?.value, .text("oXne"))
        // Another setting was committed: the book comes back with it.
        model.show(shown("one", 4), files: [], enabled: true, basis: nil)
        settle()
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.string, "oXne")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0))
        window.makeFirstResponder(nil)
        settle()
        XCTAssertEqual(committed, [.text("oXne")], "as the field loses the focus")
    }

    func testTheSliderCommitsAsItIsLetGoOf() {
        let size = Parameter(.number(min: 0, max: 20, isInteger: true), label: "Size"), model = model(settings([item("size", size, .number(3))])), state = model.states[0]
        for position in [3.4, 5.2, 7.8] { state.hold(position) }
        XCTAssertEqual(committed, [])
        XCTAssertEqual(state.text, "8")
        XCTAssertEqual(state.position, 7.8, "the thumb is under the pointer")
        model.show(settings([item("size", size, .number(3))]), files: [], enabled: true, basis: nil)
        XCTAssertEqual(state.position, 7.8)
        state.submit()
        XCTAssertEqual(committed, [.number(8)])
    }

    // MARK: Dates

    private func date(_ precision: Parameter.Precision, _ value: String) throws -> (model: SettingsModel, picker: NSDatePicker) {
        let day = Parameter(.date(min: "2020-02-01", max: "2030-12-31"), label: "Day", precision: precision), model = model(settings([item("day", day, .text(ExactString(value)))]))
        return (model, try XCTUnwrap(views(NSDatePicker.self, in: show(model)).first))
    }
    func testADateIsCommittedOnceTheUserPauses() throws {
        let (model, picker) = try date(.day, "2024-02-28")
        XCTAssertEqual(picker.dateValue.timeIntervalSince1970, 1_709_078_400)
        picker.dateValue = Date(timeIntervalSince1970: 1_709_164_800)
        picker.sendAction(picker.action, to: picker.target)
        XCTAssertEqual(committed, [])
        XCTAssertEqual(model.uncommitted?.value, .text("2024-02-29"))
        model.commitPending()
        XCTAssertEqual(committed, [.text("2024-02-29")])
        XCTAssertNil(model.uncommitted)
    }
    func testAMonthIsSavedByItsFirstDay() throws {
        let (model, picker) = try date(.month, "2024-02-01")
        XCTAssertEqual(picker.datePickerElements, .yearMonth)
        picker.dateValue = Date(timeIntervalSince1970: 1_713_139_200)   // 15 April 2024
        picker.sendAction(picker.action, to: picker.target)
        model.commitPending()
        XCTAssertEqual(committed, [.text("2024-04-01")])
    }

    // MARK: Files

    private let files = [InspectorForm.File(id: "fl-1", name: "track.GPX", path: "files/track.GPX"), .init(id: "fl-2", name: "data.csv", path: "files/data.csv")]

    func testAFileIsChosenAmongThoseOfItsTypes() throws {
        let track = Parameter(.file(accepts: [".gpx"]), label: "Track"), model = model(settings([item("track", track, .text(""))]), files: files), state = model.states[0]
        XCTAssertEqual(state.fileChoices.map(\.name), ["No file", "track.GPX"])
        state.choose("fl-1")
        XCTAssertEqual(committed, [.text("fl-1")])
        model.show(settings([item("track", track, .text("fl-9"))]), files: files, enabled: true, basis: nil)
        XCTAssertEqual(state.fileChoices.first { $0.id == state.current.string }?.name, "Missing file")
    }
    func testAFileIsOnlyShownWhereNoneCanBeChosen() {
        XCTAssertTrue(model(settings([item("track", Parameter(.file(accepts: []), label: "Track"), .text("fl-1"))]), files: nil).states[0].showsFilesOnly)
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
        let model = model(list([stop("a", "*Bern*", 2), stop("b", "Basel")])), stops = try list(of: model)
        XCTAssertEqual(stops.summary(0).words, "Bern · 2 d")
        stops.move(0, by: 1)
        withExtendedLifetime(model) {}
        XCTAssertEqual(committed, [.list([stop("b", "Basel"), stop("a", "*Bern*", 2)])])
    }
    func testChangesInQuickSuccessionBuildOnEachOther() throws {
        let first = [stop("a", "A"), stop("b", "B"), stop("c", "C")], model = model(list(first)), stops = try list(of: model)
        stops.move(0, by: 1)
        stops.move(1, by: 1)
        let once = [stop("b", "B"), stop("a", "A"), stop("c", "C")], twice = [stop("b", "B"), stop("c", "C"), stop("a", "A")]
        XCTAssertEqual(committed, [.list(once), .list(twice)])
        // The book gets there one after the other, and is asked in between more than once.
        for state in [first, once, once] {
            model.show(list(state), files: [], enabled: true, basis: nil)
            XCTAssertEqual(stops.items, twice, "the last change stays on show")
        }
        model.show(list(twice), files: [], enabled: true, basis: nil)
        // From here on what comes is news.
        model.show(list([stop("z", "Z")]), files: [], enabled: true, basis: nil)
        XCTAssertEqual(stops.items, [stop("z", "Z")])
    }
    func testAnItemOpensToItsFieldsAndANewOneIsOpen() throws {
        let model = model(list([stop("a", "Bern")])), state = model.states[0], stops = try list(of: model)
        XCTAssertFalse(state.beginTyping("x"))
        stops.toggle(0)
        XCTAssertTrue(state.beginTyping("e"))
        XCTAssertEqual(model.uncommitted?.value, .list([stop("a", "Berne")]))
        // A button of the list takes along what is being typed.
        stops.add()
        guard committed.count == 2, let items = committed[1].list, items.count == 2 else { return XCTFail("\(committed)") }
        XCTAssertEqual(committed[0], .list([stop("a", "Berne")]))
        XCTAssertEqual(items[0], stop("a", "Berne"))
        XCTAssertEqual(items[1].record?["days"], .number(1))
        XCTAssertNotNil(items[1].record?["id"]?.text)
        XCTAssertTrue(state.beginTyping("Chur"), "the new item is open")
        model.commitPending()
        XCTAssertEqual(committed.last?.list?.last?.record?["name"], .text("Chur"))
    }
    func testWhatIsTypedInAnItemStaysWithItWhenTheListChanges() throws {
        let model = model(list([stop("a", "Bern")])), stops = try list(of: model)
        stops.toggle(0)
        XCTAssertTrue(model.states[0].beginTyping("e"))
        model.show(list([stop("b", "Basel"), stop("a", "Bern", 4)]), files: [], enabled: true, basis: nil)
        model.commitPending()
        XCTAssertEqual(committed, [.list([stop("b", "Basel"), stop("a", "Berne", 4)])])
    }
    func testAListKeepsItsLimits() throws {
        let model = model(list([stop("a", "A"), stop("b", "B"), stop("c", "C")])), stops = try list(of: model)
        XCTAssertEqual(stops.declared.min, 1)
        XCTAssertEqual(stops.declared.max, 3)
        stops.add()
        stops.duplicate(0)
        XCTAssertEqual(committed, [])
        for _ in 0 ..< 3 { stops.remove(0) }
        withExtendedLifetime(model) {}
        XCTAssertEqual(committed.last, .list([stop("c", "C")]), "it needs one")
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
        let row = InspectorContentItem(PageMark(edits: ["title", "gone"], occurrence: 2, order: 0), fields: [field], page: "left")
        XCTAssertEqual(row, InspectorContentItem(id: "field:title gone@left", kind: "text", label: "Title", value: "Empty", page: "left", edits: ["title", "gone"], occurrence: 2))
        let formatted = Parameter(.string(maxLength: nil, isMarkdown: true), label: "Title")
        let quiet = InspectorModel.Field(target: ParameterAddress(sheet: "coast", key: "title"), parameter: formatted, label: "Title", value: .text("Quiet **light**\nover water"))
        XCTAssertEqual(InspectorContentItem(PageMark(edits: ["title"], occurrence: 0, order: 0), fields: [quiet], page: nil)?.value, "Quiet light over water")
        XCTAssertNil(InspectorContentItem(PageMark(edits: ["gone"], occurrence: 0, order: 0), fields: [field], page: nil))
    }
}
