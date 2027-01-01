import Foundation
import ImageFlowAgents
import ImageFlowBookCheck
import ImageFlowBookCore

/// What a fixture fills a layout with.
enum FixtureCase: String, CaseIterable {
    case typical, longText = "long-text", empty, portraitPhotos = "portrait-photos", malformedFiles = "malformed-files", alternateFiles = "alternate-files"

    var label: String {
        switch self {
        case .typical: return "Typical"
        case .longText: return "Long text"
        case .empty: return "Empty"
        case .portraitPhotos: return "Portrait photos"
        case .malformedFiles: return "Malformed files"
        case .alternateFiles: return "Alternate files"
        }
    }
    /// Why it says nothing new about a layout; nil when it does.
    func reasonAgainst(_ layout: FixtureLayout) -> String? {
        let photos = layout.boxTypes.filter { $0 == "photo" || $0 == "photoSet" }.count, texts = layout.boxTypes.filter { $0 == "markdown" }.count
        func count(_ type: String) -> Int { layout.fields.filter { $0.string("type") == type }.count }
        switch self {
        case .typical: return nil
        case .longText: return count("string") + texts > 0 ? nil : "The layout has no string parameters or Markdown boxes."
        case .empty: return photos + texts + count("string") + count("file") > 0 ? nil : "The layout has no boxes, string or file parameters."
        case .portraitPhotos: return photos > 0 ? nil : "The layout has no photo boxes."
        case .malformedFiles: return count("file") > 0 ? nil : "The layout has no file parameters."
        case .alternateFiles:
            return layout.fields.contains { $0.string("type") == "file" && FixtureFiles.sampleExtension($0) != nil } ? nil
                : "The layout has no file parameters accepting a type with synthetic samples (" + FixtureFiles.extensions.joined(separator: ", ") + ")."
        }
    }
}

enum FixtureLimits {
    static let layouts = ContractLimits.fixtureLayouts, formats = ContractLimits.fixtureFormats, cellsPerFormat = 48, previewCells = ContractLimits.fixturePreviews, diagnostics = 100
    /// More drawings in one check, to find which fixtures make a fixture book fail.
    static let isolationRenders = 12
}

/// `fixtures` of a call, which the contract has looked at.
struct FixtureRequest {
    enum Formats { case all, some([ExactString]) }
    struct Cover { let layout: ExactString, pages: Value, format: ExactString? }
    let layouts: [ExactString]?, formats: Formats?, cases: [FixtureCase]?, cover: Cover?, preview: Record?
    let values: FixtureValues

    init(_ asked: Record) {
        layouts = asked["layouts"]?.list?.compactMap(\.text)
        formats = asked["formats"].flatMap { $0 == .text("all") ? .all : $0.list.map { .some($0.compactMap(\.text)) } }
        cases = asked["cases"]?.list?.compactMap { $0.text.flatMap { FixtureCase(rawValue: $0.text) } }
        cover = asked["cover"]?.record.flatMap { cover in cover["layout"]?.text.map { Cover(layout: $0, pages: cover["pages"] ?? .number(0), format: cover["format"]?.text) } }
        preview = asked["preview"]?.record
        values = FixtureValues(params: asked.record("params"), document: asked.record("document"))
    }
}

/// Settings that are tested at other values than their defaults: `params` of layouts, their boxes and elements, by name, and the book's `document` settings.
struct FixtureValues {
    let params: Record, document: Record
    /// `{ params, document }`, without what is empty.
    var record: Record { Record(["params": params.isEmpty ? nil : .record(params), "document": document.isEmpty ? nil : .record(document)]) }
    /// As the banner of a sheet shows them.
    var label: String { (document.entries + params.entries).map { $0.key.text + " " + Value.written($0.value) }.joined(separator: ", ") }

    /// `fixtureValues`: throws for one that no layout has, or does not take.
    func check(_ template: Record, _ tested: Record) throws {
        let layouts = tested.entries.map { ($0.key, FixtureLayout($0.value.record ?? Record())) }, declared = template.record("parameters")
        func suggestion(_ name: ExactString, _ known: [ExactString]) -> String {
            let likely = closestIDs(to: name.text, among: known.map(\.text), limit: 3)
            return likely.isEmpty ? "" : " Did you mean " + likely.joined(separator: ", ") + "?"
        }
        for (name, value) in params.entries.map({ ($0.key, $0.value) }) {
            let found = layouts.flatMap { id, layout in layout.groups.compactMap { group in group[name]?.record.map { (id, $0) } } }
            if found.isEmpty {
                throw AgentFailure("PARAMETER_NOT_FOUND", "No tested layout has a setting \(name)." + suggestion(name, layouts.flatMap { $0.1.groups.flatMap(\.keys) }.unique)
                    + (declared[name] == nil ? "" : " It is a document setting: pass it in document."))
            }
            for (layout, parameter) in found {
                let type = parameter.string("type") ?? ""
                if ["string", "file", "list"].contains(type) {
                    throw AgentFailure("INVALID_PARAMETER_VALUE", "\(layout) · \(name) is a \(type): the fixture cases fill it, typical, long and empty.")
                }
                try Self.check(value, parameter, "\(layout) · \(name)")
            }
        }
        for (name, value) in document.entries.map({ ($0.key, $0.value) }) {
            guard let parameter = declared[name]?.record else { throw AgentFailure("PARAMETER_NOT_FOUND", "The template has no document setting \(name)." + suggestion(name, declared.keys)) }
            let type = parameter.string("type") ?? ""
            if type == "file" || type == "list" { throw AgentFailure("INVALID_PARAMETER_VALUE", "Document · \(name) is a \(type), which fixtures cannot set.") }
            try Self.check(value, parameter, "Document · \(name)")
        }
    }
    private static func check(_ value: Value, _ parameter: Record, _ name: String) throws {
        if (try? Parameter(.object(parameter.object)))?.allows(value) == true { return }
        throw AgentFailure("INVALID_PARAMETER_VALUE", name + " cannot be " + String(decoding: value.data, as: UTF8.self) + "; it takes " + taken(by: parameter) + ".")
    }
    /// `describeValue`.
    private static func taken(by parameter: Record) -> String {
        let type = parameter.string("type") ?? ""
        switch type {
        case "enum": return "one of " + parameter.list("options").map(Value.written).joined(separator: ", ")
        case "boolean": return "true or false"
        case "integer", "number":
            return (type == "integer" ? "a whole number" : "a number") + (parameter["min"].map { " from " + Value.written($0) } ?? "") + (parameter["max"].map { " up to " + Value.written($0) } ?? "")
        default: return "a " + type
        }
    }
}

/// A layout of a template, or of its cover, as the page declares it.
struct FixtureLayout {
    let declared: Record
    init(_ declared: Record) { self.declared = declared }

    var label: String { declared.string("label") ?? "" }
    var isPage: Bool { declared.string("span") == "page" }
    var boxes: [(id: ExactString, declared: Record)] { Self.parts(declared.record("boxes")) }
    var elements: [(id: ExactString, declared: Record)] { Self.parts(declared.record("elements")) }
    private static func parts(_ record: Record) -> [(id: ExactString, declared: Record)] { record.entries.map { ($0.key, $0.value.record ?? Record()) } }

    /// The parameters of the layout itself, of its boxes and of its elements.
    var groups: [Record] { [declared.record("parameters")] + (boxes + elements).map { $0.declared.record("parameters") } }
    func hasAny(of params: Record) -> Bool { groups.contains { group in params.keys.contains { group[$0] != nil } } }
    var boxTypes: [String] { boxes.compactMap { $0.declared.string("type") } }
    /// Each parameter; of a list, the fields of its items, since fixtures fill one.
    var fields: [Record] {
        groups.flatMap(\.entries).compactMap(\.value.record).flatMap { $0.string("type") == "list" ? $0.record("item").entries.compactMap(\.value.record) : [$0] }
    }
}

struct FixtureCell {
    let layout: ExactString, fixture: FixtureCase
    /// The ID of its spread in the synthetic book.
    let spread: ExactString
    let label: String
    init(_ layout: ExactString, _ fixture: FixtureCase, spread: String, of declared: FixtureLayout) {
        (self.layout, self.fixture, self.spread, label) = (layout, fixture, ExactString(spread), declared.label + " · " + fixture.label)
    }
}

/// What a check of fixtures draws, and what it leaves out and why (`FixturePlan`).
struct FixturePlan {
    struct Preview { let options: Record, format: ExactString, cells: [FixtureCell] }
    var layouts: [ExactString], formats: [ExactString] = [], cases: [FixtureCase]
    /// Every format tests the same.
    var cells: [FixtureCell] = []
    /// `FixtureSkip`.
    var skipped: [Value] = []
    var preview: Preview?

    static func skip(layout: ExactString? = nil, format: ExactString? = nil, fixture: FixtureCase? = nil, _ reason: String) -> Value {
        .record(Record(["layout": layout.map(Value.text), "format": format.map(Value.text), "case": fixture.map { .string($0.rawValue) }, "reason": .string(reason)]))
    }

    // MARK: Formats

    /// Page layouts fit every format, those for facing pages only one that has them.
    static func fits(_ layout: FixtureLayout, _ format: ExactString, in template: Record) -> Bool { layout.isPage || hasFacingPages(format, in: template) }
    static func hasFacingPages(_ format: ExactString, in template: Record) -> Bool {
        let structure = template.record("structures")[format]?.record ?? template.record("printFormats").record(format)["structure"]?.record ?? template.record("format").record("structure")
        return structure["facingPages"] != .bool(false)
    }
    private static func formats(of template: Record) -> [ExactString] {
        let declared = template.record("formats").keys
        return declared.isEmpty ? [template["formatId"]?.text ?? "default"] : declared
    }
    /// Names formats that were not tested in batches that fit one check each.
    private static func advice(_ formats: [ExactString]) -> String {
        let batches = stride(from: 0, to: formats.count, by: FixtureLimits.formats).map { formats[$0..<min($0 + FixtureLimits.formats, formats.count)] }
        return "test the remaining formats with " + batches.map { "formats: " + String(decoding: Value.list($0.map(Value.text)).data, as: UTF8.self) }.joined(separator: ", then ") + "."
    }
    private static func listed(_ ids: [ExactString]) -> String { ids.map(\.text).joined(separator: ", ") }

    // MARK: Plans

    /// `coverFixturePlan`.
    init(cover: FixtureRequest.Cover, _ request: FixtureRequest, of template: Record) throws {
        let format = cover.format ?? template["formatId"]?.text ?? "default", declared = template.record("coverLayouts")[cover.layout]?.record.map(FixtureLayout.init)
        guard template.record("coverFormats")[format] != nil else { throw AgentFailure("FORMAT_NOT_FOUND", "Format \(format) has no exterior cover.") }
        guard let layout = declared, layout.declared["formats"]?.list.map({ $0.contains(.text(format)) }) ?? true else {
            throw AgentFailure("LAYOUT_NOT_FOUND", "Cover layout \(cover.layout) is unavailable for \(format).")
        }
        try request.values.check(template, Record.of([(cover.layout, .record(layout.declared))]))
        (layouts, formats, cases) = ([cover.layout], [format], request.cases ?? FixtureCase.allCases)
        for fixture in cases.unique {
            if let reason = fixture.reasonAgainst(layout) { skipped.append(Self.skip(layout: cover.layout, format: format, fixture: fixture, reason)) } else {
                cells.append(FixtureCell(cover.layout, fixture, spread: "fixture-cover-" + fixture.rawValue, of: layout))
            }
        }
    }

    /// `planFixtures`.
    init(_ request: FixtureRequest, of template: Record) throws {
        let declared = template.record("spreads"), params = request.values.params
        let byID = Dictionary(uniqueKeysWithValues: declared.entries.map { ($0.key, FixtureLayout($0.value.record ?? Record())) })
        for layout in request.layouts ?? [] where byID[layout] == nil {
            throw AgentFailure("LAYOUT_NOT_FOUND", "The template declares no layout \(layout). Declared layouts: " + Self.listed(declared.keys) + ".")
        }
        func has(_ layout: ExactString) -> Bool { byID[layout]?.hasAny(of: params) == true }
        // Settings to test choose the layouts that have them, unless layouts are named.
        layouts = (request.layouts ?? declared.keys.filter { params.isEmpty || has($0) }).unique
        cases = request.cases?.unique ?? FixtureCase.allCases
        // None has them: the error names settings of every layout.
        try request.values.check(template, layouts.isEmpty ? declared : Record.of(layouts.compactMap { id in declared[id].map { (id, $0) } }))
        if !params.isEmpty, request.values.document.isEmpty {
            // A named layout without any of them would only repeat a check at its defaults.
            skipped += layouts.filter { !has($0) }.map { Self.skip(layout: $0, "It has none of the settings in params.") }
            layouts = layouts.filter(has)
        }
        if layouts.count > FixtureLimits.layouts {
            skipped += layouts.dropFirst(FixtureLimits.layouts).map { Self.skip(layout: $0, "Only \(FixtureLimits.layouts) layouts are tested per check; request the remaining layouts explicitly.") }
            layouts = Array(layouts.prefix(FixtureLimits.layouts))
        }
        try chooseFormats(request.formats, of: template)

        // A layout no tested format fits is not drawn; one that fits only some of them is left out of the others.
        func fits(_ layout: ExactString, _ format: ExactString) -> Bool { byID[layout].map { Self.fits($0, format, in: template) } ?? false }
        let unfit = layouts.filter { layout in !formats.contains { fits(layout, $0) } }
        skipped += unfit.map { Self.skip(layout: $0, byID[$0]?.isPage == true ? "No tested format accepts this page layout."
            : "A layout for facing pages needs a format with facing pages, and no tested format has them.") }
        layouts.removeAll(where: unfit.contains)
        for layout in layouts {
            skipped += formats.filter { !fits(layout, $0) }.map { Self.skip(layout: layout, format: $0, "The layout does not fit this format: it is for facing pages, and the format has none.") }
        }
        for (id, layout) in layouts.compactMap({ id in byID[id].map { (id, $0) } }) {
            for fixture in cases {
                if let reason = fixture.reasonAgainst(layout) { skipped.append(Self.skip(layout: id, fixture: fixture, reason)); continue }
                if cells.count >= FixtureLimits.cellsPerFormat {
                    skipped.append(Self.skip(layout: id, fixture: fixture, "Only \(FixtureLimits.cellsPerFormat) fixtures are rendered per format; request fewer layouts or cases."))
                    continue
                }
                cells.append(FixtureCell(id, fixture, spread: "fixture-" + fixture.rawValue + "-" + id.text, of: layout))
            }
        }
        if let asked = request.preview { try choosePreview(asked) { fits($0.layout, $1) } }
    }

    private mutating func chooseFormats(_ asked: FixtureRequest.Formats?, of template: Record) throws {
        let declared = Self.formats(of: template)
        var told: [ExactString] = []
        switch asked {
        case .all?:
            formats = Array(declared.prefix(FixtureLimits.formats))
            told = Array(declared.dropFirst(FixtureLimits.formats))
            let reason = "\"all\" tests the first \(FixtureLimits.formats) formats per check; " + Self.advice(told)
            skipped += told.map { Self.skip(format: $0, reason) }
        case .some(let wanted)?:
            if let unknown = wanted.first(where: { !declared.contains($0) }) {
                throw AgentFailure("FORMAT_NOT_FOUND", "The template declares no format \(unknown). Declared formats: " + Self.listed(declared) + ".")
            }
            formats = wanted.unique
        case nil: formats = [template["formatId"]?.text ?? "default"]
        }
        let untested = declared.filter { !formats.contains($0) && !told.contains($0) }
        // "all" covers every format only while the template declares no more than one check may test.
        let advice = declared.count <= FixtureLimits.formats ? "Not requested. Pass formats: \"all\" to test every format."
            : "Not requested. One check tests at most \(FixtureLimits.formats) formats; " + Self.advice(untested)
        skipped += untested.map { Self.skip(format: $0, advice) }
    }

    private mutating func choosePreview(_ asked: Record, _ fits: (FixtureCell, ExactString) -> Bool) throws {
        let format = asked["printFormat"]?.text ?? formats[0], shown: [FixtureCell]
        guard formats.contains(format) else { throw AgentFailure("FIXTURE_NOT_FOUND", "Preview format \(format) is not among the tested formats: " + Self.listed(formats) + ".") }
        if let wanted = asked["cells"]?.list {
            shown = try wanted.compactMap(\.record).map { wanted in
                guard let cell = cells.first(where: { wanted["layout"] == .text($0.layout) && wanted.string("case") == $0.fixture.rawValue }) else {
                    throw AgentFailure("FIXTURE_NOT_FOUND", "Fixture " + Value.written(wanted["layout"]) + "/" + Value.written(wanted["case"])
                        + " is not tested by this check. Check the skipped list or request that layout and case.")
                }
                return cell
            }
        } else { shown = Array(cells.filter { fits($0, format) }.prefix(FixtureLimits.previewCells)) }
        if !shown.isEmpty { preview = Preview(options: asked.without("printFormat", "cells"), format: format, cells: shown) }
    }
}
