import XCTest
@testable import ImageFlowBookCore

/// The Inspector of every sheet, box and element of the sample books and of four made up, as
/// `inspectorModel` of src/inspector-model.ts has it, and what the generator added to it.
final class InspectorTests: XCTestCase {
    func testInspectorsAsTypeScript() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Golden.fixtures.appendingPathComponent("inspector").path).filter { $0.hasSuffix(".json") }.sorted()
        XCTAssertGreaterThanOrEqual(files.count, 12)
        for file in files { try replay(try Golden.named("inspector/" + file.dropLast(5))) }
    }

    func testASettingKnowsTheSameOneOfTheFacingPage() throws {
        func page(_ parameters: String) -> String { #"{"label":"Page","span":"page","boxes":{},"elements":{},"parameters":{\#(parameters)}}"# }
        func choice(_ options: String, _ value: String) -> String { #"{"label":"Edge","type":"enum","options":[\#(options)],"default":"\#(value)"}"# }
        let info = try XCTUnwrap(Golden.named("template/starter").content["info"]?.object).shallowCopy()
        let layouts = #"{"one":\#(page(#""edge":\#(choice(#""bleed","safe""#, "bleed")),"size":\#(choice(#""s","l""#, "s")),"own":{"label":"Own","type":"boolean","default":false}"#)),"#
            + #""two":\#(page(#""edge":\#(choice(#""bleed","safe""#, "safe")),"size":\#(choice(#""s","m","l""#, "s"))"#))}"#
        info["spreads"] = try JSONParser.parse(Array(layouts.utf8))
        (info["openingSpreads"], info["layoutFamilies"]) = (nil, nil)
        let pages = #"{"id":"pair","definition":"one","split":true,"pages":{"left":{"definition":"one"},"right":{"definition":"two","params":{"edge":"safe"}}}}"#
        let project = #"{"schemaVersion":2,"title":"T","template":{"id":"imageflow-starter","version":"1"},"spreads":[\#(pages),{"id":"half","definition":"one","split":true,"pages":{"left":{"definition":"one"}}}]}"#
        let book = try LiveBook(project: Array(project.utf8), photos: Array("{}".utf8), template: Template(.object(info)))
        func settings(_ sheet: ExactString, _ page: PageSide) -> [InspectorModel.Field] { book.inspector(of: InspectorSelection(sheet: sheet, page: page)).section("layout")?.items.fields ?? [] }
        let left = settings("pair", .left), right = settings("pair", .right)
        XCTAssertEqual(left.map(\.target.key.text), ["edge", "size", "own"])
        // Another default is the same setting; other choices or none are not.
        XCTAssertEqual(left.map { $0.facing }, [.init(target: ParameterAddress(sheet: "pair", page: .right, key: "edge"), value: .text("safe")), nil, nil])
        XCTAssertEqual(right.first?.facing, .init(target: ParameterAddress(sheet: "pair", page: .left, key: "edge"), value: .text("bleed")))
        XCTAssertEqual(settings("half", .left).compactMap(\.facing), [], "beside a blank page")
    }

    private func replay(_ golden: Golden) throws {
        let info = try XCTUnwrap(golden.content.string("template").map { try Golden.named("template/" + $0).content["info"] } ?? golden.content["template"])
        let template = try Template(info), project = try XCTUnwrap(JSONParser.parse(Array(golden.text("project").utf8)).object), photos = Array(try golden.text("photos").utf8)
        let facts = golden.content.object("facts"), parts = golden.items("parts")
        func known(_ photo: ExactString) -> InspectorModel.PhotoFacts? {
            facts?.object(photo.text).map { .init(title: $0.string("title"), caption: $0.string("caption"), isPending: $0["pending"]?.bool == true) }
        }
        func open(_ format: String?) throws -> LiveBook {
            guard let format else { return try LiveBook(project: Array(golden.text("project").utf8), photos: photos, template: template) }
            let project = project.shallowCopy()
            project["format"] = .string(format)
            return try LiveBook(project: JSONText.compact(.record(Record(project))), photos: photos, template: template)
        }
        var books: [String: LiveBook] = [:]
        // A part that many cases share is compared once for each value the model gives for it.
        var compared: [Int: [InspectorModel.Section]] = [:]

        golden.replay("inspectors", golden.items("cases"), of: "inspector") { item in
            let item = try XCTUnwrap(item.object), format = item.string("format"), name = shown(.object(JObject(item.entries.filter { $0.key != "shown" }.map { ($0.key, $0.value) })))
            let book = try books[format ?? ""] ?? open(format)
            books[format ?? ""] = book
            let page = item.string("page").flatMap(PageSide.init), edits = item.object("edits")
            let selection = InspectorSelection(sheet: ExactString(item.string("sheet") ?? ""), page: page, owner: owner(item.object("owner")),
                                               edits: edits?.array("only").map { .only($0.strings) } ?? .all(and: edits?.array("and")?.strings ?? []))
            var onPage: [String] = []
            if let marks = item.array("marks")?.items.compactMap(\.object) {
                let place = book.inspector(of: selection).place, layout = place.layout.flatMap { place.isCover ? template.coverLayouts[$0.text] : template.layouts[$0.text] }
                onPage = layout?.settings(markedBy: marks.map { (owner($0.object("owner")), $0.array("edits")?.strings ?? []) }) ?? []
                if onPage != item.array("onPage")?.strings { return "\(name): on the page \(onPage)" }
            }
            let model = book.inspector(of: selection, onPage: onPage, photos: known), settings = book.bookSettings()
            // The settings of the book are the same without a selection.
            if settings.sections != model.sections.filter({ $0.kind == .document || $0.editor?.kind == .document }) || settings.formats != model.formats
                || settings.documentEditors.map(\.id) != model.documentEditors.map(\.id) { return "\(name): the settings of the book are \(settings.sections.map(\.id))" }
            let expected = try XCTUnwrap(item.object("shown"))
            func differ(_ made: JSON, _ expected: JSON?, _ what: String) -> String? {
                // As they would be written, so the order counts.
                sameBytes(shown(made), shown(expected ?? .null)) ? nil : "\(name): \(what) \(shown(made))\nnot \(shown(expected ?? .null))"
            }
            func part(_ key: String) -> JSON? { expected.number(key).map { parts[Int($0)] } ?? .null }

            let place = model.place
            if let problem = differ(record([("id", text(place.sheet)), ("page", place.page.map { .string($0.rawValue) }), ("cover", .bool(place.isCover)), ("split", .bool(place.isSplit)),
                ("layout", place.layout.map(text)), ("problem", place.problem.map { .string($0.rawValue) })]), expected["place"], "the place") { return problem }
            if place.settingsTitle != expected.string("title") || place.contentsTitle != expected.string("contentsTitle") { return "\(name): \(place.settingsTitle), \(place.contentsTitle)" }
            if let problem = differ(model.family.map(family) ?? .null, part("family"), "the family") ?? differ(.list(model.contents.map { content($0, page: place.page) }), part("contents"), "the contents")
                ?? differ(model.formats.map(formats) ?? .null, part("formats"), "the formats") ?? differ(model.selectedPhoto.map(photo) ?? .null, part("photo"), "the photo") { return problem }

            let numbers = (expected.array("sections")?.items ?? []).compactMap(\.number).map { Int($0) }
            if numbers.count != model.sections.count { return "\(name): sections \(model.sections.map(\.id)), not \(numbers.map { parts[$0].object?.string("id") ?? "" })" }
            for (section, number) in zip(model.sections, numbers) where compared[number]?.contains(section) != true {
                if let problem = try difference(section, try XCTUnwrap(parts[number].object), info) { return "\(name): \(section.id): \(problem)" }
                compared[number, default: []].append(section)
            }
            return nil
        }
    }

    private func owner(_ json: JObject?) -> ParameterAddress.Owner {
        guard let id = json?.string("id") else { return .layout }
        return json?.string("type") == "box" ? .box(ExactString(id)) : .element(ExactString(id))
    }
    private func record(_ pairs: [(String, JSON?)]) -> JSON { .record(pairs.compactMap { key, value in value.map { (key, $0) } }) }
    private func text(_ value: ExactString) -> JSON { .string(value.text) }

    private func family(_ family: InspectorModel.Family) -> JSON {
        record([("id", .string(family.id)), ("label", .string(family.label)), ("component", .bool(family.hasComponent)), ("axes", .list(family.axes.map { axis in
            record([("family", .string(family.id)), ("label", .string(axis.label)), ("tag", .string(axis.tag)), ("current", axis.current.map { .string($0) }),
                    ("options", .list(axis.options.map { .record([("value", .string($0.value)), ("label", .string($0.label)), ("definition", .string($0.layout))]) }))])
        }))])
    }
    private func content(_ item: InspectorModel.Content, page: PageSide?) -> JSON {
        // In separate statements: as one expression the compiler gives up on the CI runner.
        let side: (String, JSON?) = ("page", page.map { JSON.string($0.rawValue) } ?? JSON.null)
        let value: (String, JSON?) = ("value", JSON.string(item.value))
        let items: JSON? = item.kind == .photoSet ? JSON.list(item.items.map { content($0, page: page) }) : nil
        let overLimit: JSON? = item.isOverLimit ? JSON.bool(true) : nil
        var pairs: [(String, JSON?)] = [("id", JSON.string(item.id)), ("kind", JSON.string(item.kind.rawValue)), ("label", JSON.string(item.label))]
        pairs += item.kind == .photoSet || item.kind == .element ? [side, value] : [value, side]
        pairs += [("source", item.source.map(text)), ("items", items), ("overLimit", overLimit)]
        return record(pairs)
    }
    private func formats(_ formats: InspectorModel.Formats) -> JSON {
        .record([("current", .string(formats.current)), ("missing", formats.isMissing ? .string(formats.current) : .null),
                 ("options", .list(formats.options.entries.map { .record([("id", .string($0.key)), ("label", .string($0.value))]) }))])
    }
    private func photo(_ selected: InspectorModel.SelectedPhoto) -> JSON {
        .record([("box", text(selected.box)), ("label", .string(selected.label)), ("photo", selected.photo.map { .record([("id", text($0.id)), ("name", .string($0.title))]) } ?? .null),
                 ("caption", selected.photo?.caption.map { .record([("text", .string($0)), ("printed", .bool(selected.printsCaption))]) } ?? .null), ("pending", .bool(selected.photo?.isPending == true))])
    }

    private func difference(_ section: InspectorModel.Section, _ expected: JObject, _ info: JSON) throws -> String? {
        let head = record([("id", .string(section.id)), ("kind", .string(section.kind.rawValue)), ("title", .string(section.title)), ("values", .object(section.values.object)),
                           ("editor", section.editor.map { .record([("kind", .string($0.kind.rawValue)), ("id", .string($0.id))]) })])
        let wanted = record(["id", "kind", "title", "values", "editor"].map { ($0, expected[$0]) })
        if !sameBytes(shown(head), shown(wanted)) { return "\(shown(head))\nnot \(shown(wanted))" }
        if let problem = try difference(section.items, expected.array("nodes")?.items ?? [], info) { return problem }
        // What shows, with the saved values and with others.
        let fields = section.items.fields
        for trial in (expected.array("visible")?.items ?? []).compactMap(\.object) {
            let visible = section.items.visible(with: trial.object("values").map(Record.init) ?? section.values).fields
            let numbers = trial.array("fields")?.items.compactMap(\.number).map { Int($0) } ?? []
            if visible != numbers.map({ fields[$0] }) { return "shows \(visible.map(\.label)) with \(shown(.object(trial)))" }
        }
        return nil
    }
    private func difference(_ items: [InspectorModel.Item], _ expected: [JSON], _ info: JSON) throws -> String? {
        if items.count != expected.count { return "\(items.count) controls, not \(expected.count)" }
        for (item, json) in zip(items, expected) {
            let node = try XCTUnwrap(json.object), when = item.when.map { JSON.record($0.entries.map { ($0.key, .list($0.value.map(\.json))) }) }, made: [(String, JSON?)]
            switch item {
            case .group(let group):
                made = [("kind", .string("group")), ("label", .string(group.label)), ("description", group.description.map { .string($0) }), ("when", when)]
                if let problem = try difference(group.items, node.array("children")?.items ?? [], info) { return problem }
            case .field(let field):
                var bar: JSON?
                switch field.bar { case .row(let place): bar = .number(Double(place)); case .overflow: bar = .bool(false); case nil: bar = nil }
                made = [("kind", .string("field")), ("target", target(field.target)), ("label", .string(field.label)), ("description", field.description.map { .string($0) }), ("value", field.value.json),
                        ("when", when), ("compact", .bool(field.isCompact)), ("bar", bar), ("path", .string(field.target.editPath))]
                let place = node.array("param")?.strings ?? [], declared = try XCTUnwrap(place.reduce(info) { $0?.object?[$1] } as JSON?)
                if field.parameter != (try Parameter(declared)) { return "\(field.target.editPath): the parameter is not that of \(place)" }
                // The address leads back to itself, and the commands take it.
                if let sheet = field.target.sheet, ParameterAddress(path: field.target.editPath, sheet: sheet, page: field.target.page) != field.target { return field.target.editPath }
                let operation = try XCTUnwrap(target(field.target).object?.clone())
                operation["op"] = .string("set_parameter")
                operation["value"] = field.value.json
                XCTAssertNoThrow(try EditOperation(Record(operation)).command())
            }
            let wanted = node.shallowCopy()
            wanted["param"] = nil
            wanted["children"] = nil
            if !JSON.equal(record(made), .object(wanted)) { return "\(shown(record(made)))\nnot \(shown(.object(wanted)))" }
        }
        return nil
    }
    /// As `FieldTarget`.
    private func target(_ address: ParameterAddress) -> JSON {
        let isCover = address.sheet == coverID, sheet: [(String, JSON?)] = isCover ? [("cover", .bool(true))] : [("spread", address.sheet.map(text)), ("page", address.page.map { .string($0.rawValue) })]
        switch address.owner {
        case .layout where address.sheet == nil: return .record([("scope", .string("document")), ("key", text(address.key))])
        case .layout: return record([("scope", .string(isCover ? "cover" : "spread"))] + (isCover ? [] : sheet) + [("key", text(address.key))])
        case .box(let id): return record([("scope", .string("box"))] + sheet + [("owner", text(id)), ("key", text(address.key))])
        case .element(let id): return record([("scope", .string("element"))] + sheet + [("owner", text(id)), ("key", text(address.key))])
        }
    }
}
