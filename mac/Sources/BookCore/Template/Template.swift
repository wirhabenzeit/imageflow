import Foundation

/// The template's declarations are not of the form `templateInfo` (src/template.tsx) gives them.
public struct TemplateError: Error, Equatable, LocalizedError {
    public let problem: String
    /// Where in the declarations, if that is known: the keys and indices that lead there.
    public internal(set) var path: [String] = []
    public var errorDescription: String? {
        path.isEmpty ? "The template's declarations cannot be read: " + problem : (["Template"] + path).joined(separator: " → ") + ": " + problem
    }
}

public enum Span: String, Sendable { case spread, page }
public enum PageSide: String, CaseIterable, Sendable {
    case left, right
    public var opposite: PageSide { self == .left ? .right : .left }
}

/// One parameter a template declares, with what limits its value and what its control needs.
public struct Parameter: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case boolean, color
        case string(maxLength: Int?, isMarkdown: Bool)
        case number(min: Double?, max: Double?, isInteger: Bool)
        case options([String])
        /// ISO dates.
        case date(min: String?, max: String?)
        /// The extensions a file may have.
        case file(accepts: [String])
        case list(item: OrderedMap<Parameter>, min: Int?, max: Int?)
    }
    public enum Precision: String, Sendable { case day, month }
    public let kind: Kind
    public let label: String
    public let description: String?
    public let defaultValue: Value
    /// Of a string.
    public let isMultiline: Bool, placeholder: String?
    /// Of a number.
    public let step: Double?, unit: String?
    /// What the options of an enum are called; one without a label is called by itself.
    public let optionLabels: OrderedMap<String>
    /// Of a date.
    public let precision: Precision?
    /// Whether this switches on that a box prints the caption of its photo (`shows: 'caption'`).
    public let showsCaption: Bool

    /// One that no template declares: the app's own numbers in the form of a template's, and what tests need.
    public init(_ kind: Kind, label: String, description: String? = nil, defaultValue: Value = .null, isMultiline: Bool = false, placeholder: String? = nil,
                step: Double? = nil, unit: String? = nil, optionLabels: OrderedMap<String> = .init(), precision: Precision? = nil) {
        self.kind = kind; self.label = label; self.description = description; self.defaultValue = defaultValue; self.isMultiline = isMultiline
        self.placeholder = placeholder; self.step = step; self.unit = unit; self.optionLabels = optionLabels; self.precision = precision
        showsCaption = false
    }
    /// As a template declares it, which is also how the page's edit bar names it.
    public init(_ declared: Value) throws { try self.init(declared.json) }
    init(_ json: JSON) throws {
        guard let declared = json.object, let type = declared.string("type") else { throw TemplateError(problem: "a parameter has no type") }
        label = declared.string("label") ?? ""
        description = declared.string("description")
        defaultValue = declared["default"].map(Value.init) ?? .null
        isMultiline = declared["multiline"]?.bool == true
        placeholder = declared.string("placeholder")
        step = declared.number("step")
        unit = declared.string("unit")
        optionLabels = declared.labels("labels")
        precision = declared.string("precision").flatMap(Precision.init)
        showsCaption = type == "boolean" && declared.string("shows") == "caption"
        switch type {
        case "boolean": kind = .boolean
        case "color": kind = .color
        case "string": kind = .string(maxLength: declared.count("maxLength"), isMarkdown: declared.string("markdown") == "inline")
        case "number", "integer": kind = .number(min: declared.number("min"), max: declared.number("max"), isInteger: type == "integer")
        case "enum": kind = .options(declared.array("options")?.strings ?? [])
        case "date": kind = .date(min: declared.string("min"), max: declared.string("max"))
        case "file": kind = .file(accepts: declared.array("accept")?.strings ?? [])
        case "list": kind = .list(item: try Self.all(declared["item"]), min: declared.count("min"), max: declared.count("max"))
        default: throw TemplateError(problem: "a parameter has the unknown type \(type)")
        }
    }
    static func all(_ json: JSON?) throws -> OrderedMap<Parameter> { try declarations(json, Parameter.init) }
}

/// A box of a layout. A photo set stands for any number of photo boxes, its items (`boxDeclaration`).
public struct Box: Sendable {
    public enum Kind: String, Sendable { case photo, markdown, photoSet }
    public let kind: Kind
    public let label: String
    public let parameters: OrderedMap<Parameter>
    /// How many items a photo set shows at most, and how many the Book check asks for.
    public let max: Int?, min: Int?
    /// Where a Markdown box comes in the order the text flows, and the composition that shapes a text starting in it.
    public let flowOrder: Double?, composition: String?
    public let controls: [ControlItem]?
    /// The parameters in the row of the edit bar; nil leaves the choice to the bar.
    public let bar: [String]?

    /// One photo of a set: what the set declares, but for what is about the whole set.
    init(itemOf set: Box, label: String) {
        kind = .photo; self.label = label; parameters = set.parameters; controls = set.controls; bar = set.bar
        max = nil; min = nil; flowOrder = nil; composition = nil
    }
    fileprivate init(_ json: JSON) throws {
        guard let declared = json.object, let kind = declared.string("type").flatMap(Kind.init) else { throw TemplateError(problem: "a box has no known type") }
        self.kind = kind
        label = declared.string("label") ?? ""
        parameters = try Parameter.all(declared["parameters"])
        max = declared.count("max")
        min = declared.count("min")
        flowOrder = declared.number("flowOrder")
        composition = declared.string("composition")
        controls = try ControlItem.all(declared["controls"])
        bar = declared.array("bar")?.strings
    }
}

/// An editor the template brings for parameters, which then have no generated control. Its component stays on the page.
public struct ParameterEditor: Sendable {
    public enum Presentation: String, Sendable { case dialog, inline }
    public let label: String?
    /// The parameters it owns: of its element, or of the document.
    public let parameters: [String]
    /// The parameters of the layout that an element's editor owns with them.
    public let layoutParameters: [String]
    public let presentation: Presentation

    init(_ json: JSON) throws {
        guard let declared = json.object else { throw TemplateError(problem: "an editor is no object") }
        label = declared.string("label")
        parameters = declared.array("parameters")?.strings ?? []
        layoutParameters = declared.array("spread")?.strings ?? []
        presentation = declared.string("presentation").flatMap(Presentation.init) ?? .dialog
    }
}

public struct Element: Sendable {
    public let label: String
    public let parameters: OrderedMap<Parameter>
    public let controls: [ControlItem]?
    public let bar: [String]?
    public let editor: ParameterEditor?

    fileprivate init(_ json: JSON) throws {
        label = json.object?.string("label") ?? ""
        parameters = try Parameter.all(json.object?["parameters"])
        controls = try ControlItem.all(json.object?["controls"])
        bar = json.object?.array("bar")?.strings
        editor = try json.object?["editor"].map(ParameterEditor.init)
    }
}

public struct Layout: Sendable {
    public let label: String
    public let span: Span
    /// The sides a page layout allows; nil for both.
    public let sides: [PageSide]?
    public let parameters: OrderedMap<Parameter>
    public let boxes: OrderedMap<Box>
    public let elements: OrderedMap<Element>
    /// The formats a cover layout fits; nil for all.
    public let formats: [String]?
    /// How the layout's own parameters are arranged; nil for one control each, in their order.
    public let controls: [ControlItem]?
    /// The family this is a variant of, and the tags that tell it from the others: texts, numbers and booleans.
    public let family: String?, variant: OrderedMap<Value>
    /// Whether it gives the book's index anchors and credits; only the page can say which.
    public let declaresAnchors: Bool, declaresCredits: Bool

    fileprivate init(_ json: JSON) throws {
        guard let declared = json.object else { throw TemplateError(problem: "a layout is no object") }
        label = declared.string("label") ?? ""
        span = declared.string("span").flatMap(Span.init) ?? .spread
        sides = declared.array("sides")?.strings.compactMap(PageSide.init)
        parameters = try Parameter.all(declared["parameters"])
        boxes = try declarations(declared["boxes"], Box.init)
        elements = try declarations(declared["elements"], Element.init)
        formats = declared.array("formats")?.strings
        controls = try ControlItem.all(declared["controls"])
        family = declared.string("family")
        variant = try declarations(declared["variant"], Value.init)
        declaresAnchors = declared["declaresAnchors"]?.bool == true
        declaresCredits = declared["declaresCredits"]?.bool == true
    }
    private init(blankPage label: String) {
        self.label = label; span = .page; sides = nil; parameters = .init(); boxes = .init(); elements = .init(); formats = nil
        controls = nil; family = nil; variant = .init(); declaresAnchors = false; declaresCredits = false
    }
    /// ImageFlow's own page without anything on it, which every template has.
    static let blankPage = Layout(blankPage: "Blank page")
}

/// What a template declares, as the page it runs in reports it (`TemplateInfo`, src/template-info.ts). Its functions stay there.
public struct Template: Sendable {
    /// The template it was made from.
    public struct Origin: Equatable, Sendable { public let id: String, version: String }

    public let id: String, version: String
    public let label: String?, description: String?
    public let basedOn: Origin?
    /// The image the template brings of itself, a path in its folder.
    public let preview: String?
    /// The HTTPS origins its pages may reach once the user allows them (ADR 0006).
    public let network: [String]

    /// Those of the document, and how their controls are arranged.
    public let parameters: OrderedMap<Parameter>
    public let controls: [ControlItem]?
    /// The editors of document parameters.
    public let editors: OrderedMap<ParameterEditor>
    public let layouts: OrderedMap<Layout>
    public let families: OrderedMap<LayoutFamily>

    /// The format of the book this was read for.
    public private(set) var format: PrintFormat
    public private(set) var formatID: String
    /// The formats a book can choose from, by their labels; none when the template has only one.
    public let formats: OrderedMap<String>
    /// Every format in full; the one of a template that has only one is called "default".
    public let printFormats: OrderedMap<PrintFormat>
    let structures: OrderedMap<PrintFormat.Structure>
    /// The exterior covers, by the format each belongs to.
    public let coverFormats: OrderedMap<CoverFormat>
    /// Those of all formats.
    public let coverLayouts: OrderedMap<Layout>
    /// The operations that put the template's opening spreads into an empty book, in their order.
    let openingSpreads: [EditOperation]
    /// All of it as it was reported, in the format it was read for.
    private let reported: Record

    /// Reads declarations that were checked before. What they lack or hold in another form is left out where the rules can
    /// do without it.
    public init(_ declared: Value) throws { try self.init(declared.json) }
    init(_ json: JSON) throws {
        guard let info = json.object else { throw TemplateError(problem: "they are no object") }
        reported = Record(info)
        id = info.string("id") ?? ""
        version = info.string("version") ?? ""
        label = info.string("label")
        description = info.string("description")
        basedOn = info.object("basedOn").flatMap { origin in
            guard let id = origin.string("id"), let version = origin.string("version") else { return nil }
            return Origin(id: id, version: version)
        }
        preview = info.string("preview")
        network = info.array("network")?.strings ?? []
        parameters = try Parameter.all(info["parameters"])
        controls = try ControlItem.all(info["controls"])
        editors = try declarations(info["editors"], ParameterEditor.init)
        layouts = try declarations(info["spreads"], Layout.init)
        families = try declarations(info["layoutFamilies"], LayoutFamily.init)
        format = try PrintFormat(info["format"])
        formatID = info.string("formatId") ?? "default"
        formats = try declarations(info["formats"]) { $0.string ?? "" }
        printFormats = try declarations(info["printFormats"], PrintFormat.init)
        structures = try declarations(info["structures"], PrintFormat.Structure.init)
        coverFormats = try declarations(info["coverFormats"], CoverFormat.init)
        coverLayouts = try declarations(info["coverLayouts"], Layout.init)
        openingSpreads = (info.array("openingSpreads")?.items ?? []).compactMap(\.object).map(LiveBook.opening)
    }
    public init(json bytes: [UInt8]) throws { try self.init(Self.parsed(bytes)) }
    /// Reads what the page reported, which code of the template's author can have written: refuses what `readDeclarations`
    /// of the TypeScript app refuses (`TemplateSchema`).
    public init(reported bytes: [UInt8]) throws { try self.init(reported: Self.parsed(bytes)) }
    public init(reported: Value) throws { try self.init(reported: reported.json) }
    init(reported json: JSON) throws {
        try TemplateSchema.check(json)
        try self.init(json)
    }
    private static func parsed(_ bytes: [UInt8]) throws -> JSON {
        do { return try JSONParser.parse(bytes) } catch let error as JSONError { throw TemplateError(problem: error.localizedDescription) }
    }

    /// The document parameters an editor of the template owns, which have no generated control (`editorOwnedDocument`).
    var editorOwnedParameters: [String] { editors.entries.flatMap(\.value.parameters) }

    /// These declarations for a book in another of the template's formats (`chooseFormat`); the same ones for a format the
    /// template does not know.
    func choosing(format id: String) -> Template {
        guard let label = formats[id], !sameBytes(id, formatID) else { return self }
        var template = self
        let chosen = printFormats[id] ?? format
        template.format = PrintFormat(chosen, label: label, structure: structures[id] ?? chosen.structure)
        template.formatID = id
        return template
    }
    func knows(format id: String) -> Bool { formats.has(id) }
    /// The declarations as the page would report them for this format: `templateInfo` of `chooseFormat`.
    var asDeclared: Record {
        let id = ExactString(formatID)
        guard reported["formatId"]?.text != id, var chosen = reported["printFormats"]?.record?[id]?.record else { return reported }
        if let structure = reported["structures"]?.record?[id] { chosen.set("structure", structure) }
        var declarations = reported
        declarations.set("formatId", .text(id))
        declarations.set("format", .record(chosen))
        return declarations
    }

    /// The layouts of the exterior cover in a format; none when the format has no such cover.
    func coverLayouts(in format: String) -> OrderedMap<Layout> {
        coverFormats.has(format) ? coverLayouts(fitting: format) : OrderedMap()
    }
    /// `coverLayoutsFor`: those that fit a format, whether or not it has a cover.
    func coverLayouts(fitting format: String) -> OrderedMap<Layout> {
        coverLayouts.filter { layout in layout.formats?.contains { sameBytes($0, format) } ?? true }
    }
    /// `coverLayoutsOffered`: those of the format a book names; none for a format the template does not know.
    func coverLayouts(chosen format: String?) -> OrderedMap<Layout> {
        guard let format, !formats.isEmpty else { return coverLayouts(in: formatID) }
        return knows(format: format) ? coverLayouts(in: format) : OrderedMap()
    }
}

func declarations<T>(_ json: JSON?, _ read: (JSON) throws -> T) throws -> OrderedMap<T> {
    var map = OrderedMap<T>()
    for (key, value) in json?.object?.entries ?? [] { map[key] = try read(value) }
    return map
}
extension JObject {
    /// A whole number of things; anything else a template may have written is no limit.
    func count(_ key: String) -> Int? { number(key).flatMap(Int.init(exactly:)) }
    /// Texts by ID.
    func labels(_ key: String) -> OrderedMap<String> {
        var labels = OrderedMap<String>()
        for (id, label) in object(key)?.entries ?? [] { labels[id] = label.string }
        return labels
    }
}
