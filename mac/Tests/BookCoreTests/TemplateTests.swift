import XCTest
@testable import ImageFlowBookCore

/// What a template declares and what follows from it, for every template of the repository and one that declares everything
/// (Generator/template.ts): as the TypeScript helpers of src/ have it.
final class TemplateTests: XCTestCase {
    private static let files = Result { try read() }
    private func goldens() throws -> [Golden] { try Self.files.get() }
    private static func read() throws -> [Golden] {
        let files = try FileManager.default.contentsOfDirectory(atPath: Golden.fixtures.appendingPathComponent("template").path).filter { $0.hasSuffix(".json") }.sorted()
        XCTAssertGreaterThanOrEqual(files.count, 9)
        return try files.map { try Golden.named("template/" + $0.dropLast(5)) }
    }
    private func template(_ golden: Golden) throws -> Template { try Template(XCTUnwrap(golden.content["info"])) }
    /// Runs the cases of one kind in each template that has some; `complete` has some of each kind.
    private func replay(_ kind: String, run: (Template, JObject) throws -> String?) throws {
        for golden in try goldens() where golden.name == "complete" || !golden.items(kind).isEmpty {
            let template = try template(golden)
            golden.replay(kind, golden.items(kind), of: "template") { try run(template, XCTUnwrap($0.object)) }
        }
    }
    private func differ(_ made: JSON, _ expected: JSON?, _ what: String) -> String? {
        JSON.equal(made, expected) ? nil : "\(what): \(shown(made))\nnot \(expected.map(shown) ?? "nothing")"
    }

    /// Everything a template declares is kept: written back, the model gives the declarations, in their order.
    func testNothingIsDropped() throws {
        for golden in try goldens() {
            let info = try XCTUnwrap(golden.content["info"]), template = try template(golden), written = Declared.template(template, like: info)
            XCTAssertNil(Declared.difference(written, info), golden.name)
            XCTAssertEqual(template.editorOwnedParameters, golden.content.array("editorOwned")?.strings, golden.name)
        }
    }
    /// Single changes of the declarations: refused as the document service refuses them, at the same place, or read.
    /// Without the full run, the first change of each kind: the last name on its way, whether it is accepted, and the message.
    func testChecksAsTypeScript() throws {
        var sample = CaseSample()
        for golden in try goldens() {
            let info = try XCTUnwrap(golden.content["info"]), cases = sample.of(golden, "checks") { item in
                let name = item.array("path")?.items.last { $0.string != nil }?.string ?? ""
                return ["\(name): \(item.string("refused")?.components(separatedBy: ": ").last ?? "accepted")"]
            }
            if cases.isEmpty { continue }
            golden.replay("checks", cases, of: "template") { item in
                let item = try XCTUnwrap(item.object), changed = info.clone(), path = item.array("path")?.items ?? []
                var target = changed
                for key in path.dropLast() { target = try XCTUnwrap(key.string.map { target.object?[$0] } ?? target.array?.items[Int(key.number ?? 0)]) }
                if let array = target.array, let index = path.last?.number.map({ Int($0) }) {
                    if let value = item["value"] { if index < array.items.count { array.items[index] = value } else { array.items.append(value) } } else { array.items.remove(at: index) }
                } else { target.object?[try XCTUnwrap(path.last?.string)] = item["value"] }

                let what = "\(shown(item["path"] ?? .null)) = \(item["value"].map(shown) ?? "nothing")", refused = item.string("refused")
                do {
                    _ = try Template(reported: JSONText.compact(Value(changed)))
                    return refused.map { "\(what): accepted, not refused with \($0)" }
                } catch let error as TemplateError {
                    guard let refused else { return "\(what): refused, \(error.localizedDescription)" }
                    // Inside a list of controls, zod names in some cases what is wrong with a control, and here it is the control.
                    let place = (["Template"] + error.path).joined(separator: " → ") + (error.path.contains("controls") ? "" : ":")
                    return refused.begins(with: place) || refused == "The template reported an invalid name." ? nil : "\(what): refused at \(place), not with \(refused)"
                }
            }
        }
    }

    func testSizesAsTypeScript() throws {
        try replay("sizes") { template, item in
            let id = item.string("format") ?? "", format = template.choosing(format: id).format, geometry = try XCTUnwrap(format.geometry), expected = try XCTUnwrap(item.object("resolved"))
            XCTAssertEqual(format.label, item.string("label"))
            let sheet = expected.number("spreadWidth") ?? 0, height = expected.number("height") ?? 1
            XCTAssertEqual(geometry.sheetAspectRatio, sheet / height)
            XCTAssertEqual(geometry.pageAspectRatio, (expected.number("pageWidth") ?? 0) / height)
            let isFacing = format.hasFacingPages
            let resolution = format.output?.resolution.map { JSON.record([("min", .number($0.min)), ("target", .number($0.target)), ("max", .number($0.max))]) }
            let made = JObject([("trim", .record([("width", .number(geometry.trimWidth)), ("height", .number(geometry.trimHeight))])), ("facingPages", .bool(isFacing)),
                ("bleed", Declared.edges(geometry.bleed, isFacing) { .number($0) }), ("safe", Declared.edges(geometry.safe, isFacing) { .number($0) }),
                ("pageWidth", .number(geometry.pageWidth)), ("spreadWidth", .number(geometry.sheetWidth)), ("outputWidth", .number(geometry.outputWidth)), ("height", .number(geometry.height))])
            made["resolution"] = resolution
            return differ(.object(made), .object(expected), id)
        }
    }
    func testCoversAsTypeScript() throws {
        func area(_ r: Rectangle) -> JSON { .record([("x", .number(r.x)), ("y", .number(r.y)), ("width", .number(r.width)), ("height", .number(r.height))]) }
        try replay("covers") { template, item in
            let id = item.string("format") ?? "", pages = Int(item.number("pages") ?? 0), template = template.choosing(format: id), what = "\(id) with \(pages) pages"
            guard let cover = template.resolvedCover(interiorPages: pages) else { return item.has("geometry") ? what + ": no cover" : nil }
            if cover.isProvisional != item["provisional"]?.bool || Double(cover.pages) != item.number("madeFor") { return what + ": \(cover.pages), \(cover.isProvisional)" }
            let g = cover.geometry, expected = item["geometry"]
            if g.regions.map(\.region.rawValue) != expected?.object?.object("regions")?.keys.sorted(by: { a, b in order(a) < order(b) }) { return what + ": the regions" }
            return differ(.record([("outerKind", .string(template.coverFormats[id]?.outer.rawValue ?? "")), ("sheet", area(g.sheet)), ("trim", area(g.trim)), ("regions", .record(g.regions.map { ($0.region.rawValue, area($0.area)) })),
                ("safe", .record(g.regions.map { ($0.region.rawValue, $0.safe.map(area) ?? .null) })), ("folds", .list(g.folds.map { .number($0) })), ("avoid", .list(g.avoid.map(area)))]), expected, what)
        }
    }
    private func order(_ region: String) -> Int { CoverGeometry.Region.allCases.firstIndex { $0.rawValue == region } ?? -1 }

    /// The cover a book has that saved none, or one in a layout its format does not offer.
    func testDefaultCoversAsTypeScript() throws {
        try replay("defaultCovers") { template, item in
            let context = LiveContext(template: template, format: item.string("format")), offered = template.choosing(format: item.string("format") ?? "").coverLayouts(chosen: item.string("format")).keys
            if offered != item.array("offered")?.strings { return "offers \(offered), not \(shown(item["offered"] ?? .null))" }
            let made = context.completed(item.object("cover").map { Sheet(cover: Record($0)) })?.record.object
            return JSON.equal(made.map { .object($0) }, item["result"]) ? nil : "\(made.map { shown(.object($0)) } ?? "none")\nnot \(shown(item["result"] ?? .null))"
        }
    }
    func testPageSequencesAsTypeScript() throws {
        try replay("sequences") { template, item in
            let footprints = (item.array("runs")?.items ?? []).compactMap { $0.array?.items }.flatMap { run in
                Array(repeating: Sheet.Footprint(span: Span(rawValue: run[0].string ?? "") ?? .spread, sides: run[1].array?.strings.compactMap(PageSide.init)), count: Int(run[2].number ?? 0))
            }
            let made = template.choosing(format: item.string("format") ?? "").format.pageSequence(footprints), shortfall = made.shortfall.map { missing in
                JSON.record([("add", missing.add), ("remove", missing.remove)].compactMap { key, pages in pages.map { (key, .number(Double($0))) } })
            }
            let result = JObject([("shown", .string(made.entries.map(\.shown.name).joined(separator: " "))), ("pages", .string(made.entries.map(\.label).joined(separator: " "))), ("count", .number(Double(made.count))),
                ("issues", .list(made.issues.map { .record([("text", .string($0.text)), ("kind", .string($0.kind.rawValue))]) }))])
            result["shortfall"] = shortfall
            let expected = item.clone(), what = "\(item.string("format") ?? "") \(shown(item["runs"] ?? .null))"
            expected["format"] = nil
            expected["runs"] = nil
            return differ(.object(result), .object(expected), what)
        }
    }
    func testVariantsAsTypeScript() throws {
        try replay("families") { template, item in
            let id = item.string("family") ?? "", family = try XCTUnwrap(template.families[id]), variants = template.variants(of: id)
            return differ(.record([("family", .string(id)), ("axes", .list(family.axes.map(Declared.axis))), ("layouts", Declared.list(variants)),
                ("picked", Declared.list(variants.filter { template.pickerFamily(of: $0).map { sameBytes($0, id) } ?? false }))]), .object(item), id)
        }
        try replay("variants") { template, item in
            let id = item.string("family") ?? "", tag = item.string("tag") ?? "", value = item.string("value") ?? "", tags = template.families[id]?.axes.map(\.tag)
            let any = template.variant(of: id, from: item.string("current"), choosing: value, for: tag), among = template.variant(of: id, from: item.string("current"), choosing: value, for: tag, among: tags)
            return any == item.string("any") && among == item.string("axes") ? nil : "\(any ?? "none"), \(among ?? "none"), not \(shown(.object(item)))"
        }
    }
    func testResolvedValuesAsTypeScript() throws {
        for golden in try goldens() where !golden.items("values").isEmpty {
            golden.replay("values", golden.items("values"), of: "template") { item in
                let item = try XCTUnwrap(item.object), path = item.array("path")?.strings ?? []
                let scope = path.reduce(golden.content["info"]) { $0?.object?[$1] }, parameters = try Parameter.all(scope)
                // As they would be written, so the order counts.
                let made = shown(.object(parameters.resolved(item.object("saved").map(Record.init)).object)), expected = shown(item["resolved"] ?? .null)
                return sameBytes(made, expected) ? nil : "\(path) \(shown(item["saved"] ?? .null)): \(made)\nnot \(expected)"
            }
        }
    }
    func testItemsOfSetsAsTypeScript() throws {
        try replay("items") { template, item in
            let layout = template.layouts[item.string("layout") ?? ""], set = item.string("set") ?? "", expected = try XCTUnwrap(item.object("box")?.clone())
            let state = JObject([("sets", .record([(set, .list([.string("item")]))]))]), box = try XCTUnwrap(PhotoSets(of: state).declaration(of: "item", in: layout))
            // Which item of which set it is, the caller knows.
            expected["set"] = nil
            expected["index"] = nil
            return Declared.difference(Declared.box(box), .object(expected))
        }
    }

    /// The rules' own templates of the tests hold less than a page reports; they are read all the same.
    func testDeclarationsWithoutMeasuresAreRead() throws {
        let bytes = Array(#"{"parameters":{},"format":{"structure":{"facingPages":true}},"spreads":{}}"#.utf8), template = try Template(json: bytes)
        XCTAssertNil(template.format.geometry)
        XCTAssertNil(template.resolvedCover(interiorPages: 20))
        XCTAssertNil(template.format.pageSequence([]).shortfall)
        XCTAssertThrowsError(try Template(reported: bytes))
    }
}

/// The model of a template as the declarations it was read from.
private enum Declared {
    static func list(_ texts: [String]) -> JSON { .list(texts.map { .string($0) }) }
    private static func object(_ pairs: [(String, JSON?)]) -> JSON { .record(pairs.compactMap { key, value in value.map { (key, $0) } }) }
    private static func map<T>(_ values: OrderedMap<T>, _ write: (T) -> JSON) -> JSON { .record(values.entries.map { ($0.key, write($0.value)) }) }
    private static func text(_ value: String?) -> JSON? { value.map { .string($0) } }
    private static func number(_ value: Double?) -> JSON? { value.map { .number($0) } }
    private static func number(_ value: Int?) -> JSON? { value.map { .number(Double($0)) } }
    /// Declared only where it is true.
    private static func flag(_ value: Bool) -> JSON? { value ? .bool(true) : nil }

    static func parameter(_ p: Parameter) -> JSON {
        var type: [(String, JSON?)]
        switch p.kind {
        case .boolean: type = [("type", .string("boolean")), ("shows", p.showsCaption ? .string("caption") : nil)]
        case .color: type = [("type", .string("color"))]
        case .string(let maxLength, let isMarkdown): type = [("type", .string("string")), ("maxLength", number(maxLength)), ("markdown", isMarkdown ? .string("inline") : nil), ("multiline", flag(p.isMultiline)), ("placeholder", text(p.placeholder))]
        case .number(let min, let max, let isInteger): type = [("type", .string(isInteger ? "integer" : "number")), ("min", number(min)), ("max", number(max)), ("step", number(p.step)), ("unit", text(p.unit))]
        case .options(let options): type = [("type", .string("enum")), ("options", list(options)), ("labels", p.optionLabels.isEmpty ? nil : map(p.optionLabels) { .string($0) })]
        case .date(let min, let max): type = [("type", .string("date")), ("min", text(min)), ("max", text(max)), ("precision", text(p.precision?.rawValue))]
        case .file(let accepts): type = [("type", .string("file")), ("accept", list(accepts))]
        case .list(let item, let min, let max): type = [("type", .string("list")), ("item", map(item, parameter)), ("min", number(min)), ("max", number(max))]
        }
        type += [("label", .string(p.label)), ("description", text(p.description)), ("default", p.defaultValue.json)]
        return object(type)
    }
    private static func condition(_ when: ControlCondition?) -> JSON? { when.map { map($0) { .list($0.map(\.json)) } } }
    private static func control(_ item: ControlItem) -> JSON {
        switch item {
        case .parameter(let id, let label, let description, let when): return object([("parameter", .string(id)), ("label", text(label)), ("description", text(description)), ("when", condition(when))])
        case .group(let label, let description, let controls, let when): return object([("group", .string(label)), ("description", text(description)), ("controls", .list(controls.map(control))), ("when", condition(when))])
        }
    }
    private static func arrangement(_ controls: [ControlItem]?, _ bar: [String]? = nil) -> [(String, JSON?)] { [("controls", controls.map { .list($0.map(control)) }), ("bar", bar.map(list))] }
    static func box(_ b: Box) -> JSON {
        object([("type", .string(b.kind.rawValue)), ("label", .string(b.label)), ("parameters", map(b.parameters, parameter)), ("min", number(b.min)), ("max", number(b.max)), ("flowOrder", number(b.flowOrder)), ("composition", text(b.composition))] + arrangement(b.controls, b.bar))
    }
    private static func editor(_ e: ParameterEditor) -> JSON {
        object([("label", text(e.label)), ("parameters", list(e.parameters)), ("spread", e.layoutParameters.isEmpty ? nil : list(e.layoutParameters)), ("presentation", .string(e.presentation.rawValue))])
    }
    private static func element(_ e: Element) -> JSON { object([("label", .string(e.label)), ("parameters", map(e.parameters, parameter)), ("editor", e.editor.map(editor))] + arrangement(e.controls, e.bar)) }
    private static func layout(_ l: Layout, isCover: Bool) -> JSON {
        var fields = arrangement(l.controls) + [("label", .string(l.label)), ("parameters", map(l.parameters, parameter)), ("boxes", map(l.boxes, box)), ("elements", map(l.elements, element))]
        if isCover { fields += [("formats", l.formats.map(list))] } else {
            fields += [("span", .string(l.span.rawValue)), ("sides", l.sides.map { list($0.map(\.rawValue)) }), ("family", text(l.family)), ("variant", l.variant.isEmpty ? nil : map(l.variant, \.json)),
                ("declaresAnchors", .bool(l.declaresAnchors)), ("declaresCredits", .bool(l.declaresCredits))]
        }
        return object(fields)
    }
    static func axis(_ a: LayoutFamily.Axis) -> JSON { object([("tag", .string(a.tag)), ("label", .string(a.label)), ("options", map(a.options) { .string($0) })]) }
    private static func family(_ f: LayoutFamily) -> JSON {
        object([("label", .string(f.label)), ("picker", f.picker.map { p in
            object([("label", text(p.label)), ("component", flag(p.hasComponent)), ("choices", p.choices.map { .list($0.map(axis)) }),
                ("choice", p.choice.map { object([("tag", .string($0.tag)), ("options", map($0.options) { .string($0) })]) })])
        })])
    }

    private static func length(_ l: Length) -> JSON { object([("value", .number(l.value)), ("unit", .string(l.unit.rawValue))]) }
    static func edges<T>(_ e: Edges<T>, _ isFacing: Bool, _ write: (T) -> JSON) -> JSON {
        object([("top", write(e.top)), ("bottom", write(e.bottom)), (isFacing ? "outside" : "left", write(e.left)), (isFacing ? "binding" : "right", write(e.right))])
    }
    private static func edges(_ e: Edges<Length>) -> JSON { edges(e, false, length) }
    private static func output(_ o: PrintOutput) -> JSON {
        object([("container", .string(o.container)), ("colorSpace", .string(o.colorSpace)), ("transparency", .string(o.allowsTransparency ? "allow" : "forbid")), ("minTextSize", o.minTextSize.map(length)), ("maxFileSize", number(o.maxFileSize)),
            ("resolution", o.resolution.map { object([("min", .number($0.min)), ("target", .number($0.target)), ("max", .number($0.max))]) })])
    }
    /// `facingPages: true` may be left out, so it is compared where the declarations have it.
    private static func structure(_ s: PrintFormat.Structure, like declared: JSON?) -> JSON {
        object([("facingPages", s.hasFacingPages && declared?.object?.has("facingPages") != true ? nil : .bool(s.hasFacingPages)), ("delivery", text(s.delivery?.rawValue)), ("ends", text(s.ends?.rawValue)),
            ("pageCount", s.pageCount.map { object([("min", number($0.min)), ("max", number($0.max)), ("step", number($0.step))]) })])
    }
    private static func format(_ f: PrintFormat, like declared: JSON?) -> JSON {
        object([("label", .string(f.label)), ("structure", structure(f.structure, like: declared?.object?["structure"])), ("output", f.output.map(output)), ("trim", f.measures.map { object([("width", length($0.width)), ("height", length($0.height))]) }),
            ("bleed", f.measures.map { edges($0.bleed, f.hasFacingPages, length) }), ("safe", f.measures.map { edges($0.safe, f.hasFacingPages, length) })])
    }
    private static func cover(_ c: CoverFormat) -> JSON {
        func pair<T>(_ p: CoverFormat.Pair<T>, _ write: (T) -> JSON) -> JSON { object([("back", write(p.back)), ("front", write(p.front))]) }
        func widths(_ w: CoverFormat.Widths) -> JSON { object([("spine", length(w.spine)), ("flaps", w.flaps.map { pair($0, length) })]) }
        let schedule: JSON
        switch c.widths {
        case .fixed(let value): schedule = object([("kind", .string("fixed")), ("value", widths(value))])
        case .pageBands(let bands): schedule = object([("kind", .string("page-bands")), ("bands", .list(bands.map { object([("from", number($0.from)), ("to", number($0.to)), ("value", widths($0.widths))]) }))])
        }
        return object([("kind", .string("wrap")), ("height", length(c.height)), ("panels", pair(c.panels, length)), ("widths", schedule), ("outer", object([("kind", .string(c.outer.rawValue)), ("insets", edges(c.outerInsets))])),
            ("safe", object([("back", edges(c.safe.back)), ("spine", edges(c.spineSafe)), ("front", edges(c.safe.front))])), ("flaps", c.flapSafe.map { object([("safe", pair($0, edges))]) }), ("foldAvoidance", c.foldAvoidance.map { pair($0, length) }), ("output", output(c.output))])
    }

    static func template(_ t: Template, like info: JSON) -> JSON {
        let declared = info.object, formats = declared?.object("printFormats"), structures = declared?.object("structures")
        return object(arrangement(t.controls) + [("id", .string(t.id)), ("version", .string(t.version)), ("label", text(t.label)), ("description", text(t.description)), ("preview", text(t.preview)), ("network", t.network.isEmpty ? nil : list(t.network)),
            ("basedOn", t.basedOn.map { object([("id", .string($0.id)), ("version", .string($0.version))]) }), ("parameters", map(t.parameters, parameter)), ("editors", t.editors.isEmpty ? nil : map(t.editors, editor)),
            ("spreads", map(t.layouts) { layout($0, isCover: false) }), ("layoutFamilies", map(t.families, family)), ("format", format(t.format, like: declared?["format"])), ("formatId", .string(t.formatID)), ("formats", map(t.formats) { .string($0) }),
            ("printFormats", .record(t.printFormats.entries.map { ($0.key, format($0.value, like: formats?[$0.key])) })), ("structures", .record(t.structures.entries.map { ($0.key, structure($0.value, like: structures?[$0.key])) })),
            ("coverFormats", t.coverFormats.isEmpty ? nil : map(t.coverFormats, cover)), ("coverLayouts", t.coverLayouts.isEmpty ? nil : map(t.coverLayouts) { layout($0, isCover: true) }),
            // Operations made of the declared spreads, which the cases of `new_spread` compare.
            ("openingSpreads", declared?["openingSpreads"])])
    }

    /// Where the order of the keys is the template's own.
    private static let maps: Set<String> = ["parameters", "boxes", "elements", "spreads", "coverLayouts", "coverFormats", "layoutFamilies", "editors", "formats", "printFormats", "structures", "item", "labels", "when", "variant", "options"]
    /// The first place where two declarations part.
    static func difference(_ made: JSON?, _ declared: JSON?, at path: [String] = []) -> String? {
        let place = path.joined(separator: " → ")
        // Two spellings of the same control or condition.
        if path.contains("controls") || path.contains("when") {
            if let id = declared?.string, let control = made?.object, control.count == 1, control.string("parameter") == id { return nil }
            if declared?.array == nil, declared?.object == nil, let only = made?.array?.items, only.count == 1 { return JSON.equal(only[0], declared) ? nil : place }
        }
        if let a = made?.object, let b = declared?.object {
            if maps.contains(path.last ?? ""), a.keys != b.keys { return place + ": \(a.keys), not \(b.keys)" }
            for key in b.keys + a.keys { if let found = difference(a[key], b[key], at: path + [key]) { return found } }
            return nil
        }
        if let a = made?.array?.items, let b = declared?.array?.items, a.count == b.count {
            return a.indices.lazy.compactMap { difference(a[$0], b[$0], at: path + [String($0)]) }.first
        }
        return JSON.equal(made, declared) ? nil : place + ": \(made.map(shown) ?? "nothing"), not \(declared.map(shown) ?? "nothing")"
    }
}
