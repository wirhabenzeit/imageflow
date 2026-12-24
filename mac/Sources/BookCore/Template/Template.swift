import Foundation

/// The template's declarations are not of the form `templateInfo` (src/template.tsx) gives them.
public struct TemplateError: Error, Equatable, LocalizedError {
    public let problem: String
    public var errorDescription: String? { "The template's declarations cannot be read: " + problem }
}

public enum Span: String, Sendable { case spread, page }
public enum PageSide: String, CaseIterable, Sendable {
    case left, right
    var opposite: PageSide { self == .left ? .right : .left }
}

/// One parameter a template declares, with what limits its value.
public struct Parameter: Sendable {
    public enum Kind: Sendable {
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
    public let kind: Kind
    public let label: String
    public let defaultValue: Value

    init(_ json: JSON) throws {
        guard let declared = json.object, let type = declared.string("type") else { throw TemplateError(problem: "a parameter has no type") }
        label = declared.string("label") ?? ""
        defaultValue = declared["default"].map(Value.init) ?? .null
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
    /// How many items a photo set shows at most.
    public let max: Int?

    init(kind: Kind, label: String, parameters: OrderedMap<Parameter>, max: Int? = nil) {
        self.kind = kind; self.label = label; self.parameters = parameters; self.max = max
    }
    fileprivate init(_ json: JSON) throws {
        guard let declared = json.object, let kind = declared.string("type").flatMap(Kind.init) else { throw TemplateError(problem: "a box has no known type") }
        self.init(kind: kind, label: declared.string("label") ?? "", parameters: try Parameter.all(declared["parameters"]), max: declared.count("max"))
    }
}

public struct Element: Sendable {
    public let label: String
    public let parameters: OrderedMap<Parameter>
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

    fileprivate init(_ json: JSON) throws {
        guard let declared = json.object else { throw TemplateError(problem: "a layout is no object") }
        label = declared.string("label") ?? ""
        span = declared.string("span").flatMap(Span.init) ?? .spread
        sides = declared.array("sides")?.strings.compactMap(PageSide.init)
        parameters = try Parameter.all(declared["parameters"])
        boxes = try declarations(declared["boxes"], Box.init)
        elements = try declarations(declared["elements"]) { json in
            Element(label: json.object?.string("label") ?? "", parameters: try Parameter.all(json.object?["parameters"]))
        }
        formats = declared.array("formats")?.strings
    }
    private init(blankPage label: String) {
        self.label = label; span = .page; sides = nil; parameters = .init(); boxes = .init(); elements = .init(); formats = nil
    }
    /// ImageFlow's own page without anything on it, which every template has.
    static let blankPage = Layout(blankPage: "Blank page")
}

/// What the rules read of a template: its declarations, as the document service gives them (`TemplateInfo`, src/desktop.ts).
public struct Template: Sendable {
    public let parameters: OrderedMap<Parameter>
    public let layouts: OrderedMap<Layout>
    /// The format of the book this was read for.
    public private(set) var format: PrintFormat
    public private(set) var formatID: String
    /// The formats a book can choose from, by their labels; none when the template has only one.
    private let formats: OrderedMap<String>
    private let structures: OrderedMap<PrintFormat.Structure>
    private let coverFormats: Set<ExactString>
    /// Those of all formats.
    let coverLayouts: OrderedMap<Layout>
    /// The operations that put the template's opening spreads into an empty book, in their order.
    let openingSpreads: [Record]

    public init(_ json: JSON) throws {
        guard let info = json.object else { throw TemplateError(problem: "they are no object") }
        parameters = try Parameter.all(info["parameters"])
        layouts = try declarations(info["spreads"], Layout.init)
        format = try PrintFormat(info["format"])
        formatID = info.string("formatId") ?? "default"
        formats = try declarations(info["formats"]) { $0.string ?? "" }
        structures = try declarations(info["structures"], PrintFormat.Structure.init)
        coverFormats = Set((info.object("coverFormats")?.keys ?? []).map(ExactString.init))
        coverLayouts = try declarations(info["coverLayouts"], Layout.init)
        // All or none: a book is not started with some of them.
        let opening = info.array("openingSpreads")?.items.map { $0.object.flatMap(LiveBook.opening) } ?? []
        openingSpreads = opening.contains { $0 == nil } ? [] : opening.compactMap { $0 }
    }
    public init(json bytes: [UInt8]) throws {
        do { try self.init(JSONParser.parse(bytes)) } catch let error as JSONError { throw TemplateError(problem: error.localizedDescription) }
    }

    /// These declarations for a book in another of the template's formats (`chooseFormat`); the same ones for a format the
    /// template does not know.
    func choosing(format id: String) -> Template {
        guard let label = formats[id], !sameBytes(id, formatID) else { return self }
        var template = self
        template.format = PrintFormat(label: label, structure: structures[id] ?? format.structure)
        template.formatID = id
        return template
    }
    func knows(format id: String) -> Bool { formats.has(id) }

    /// The layouts of the exterior cover in a format; none when the format has no such cover.
    func coverLayouts(in format: String) -> OrderedMap<Layout> {
        coverFormats.contains(ExactString(format)) ? coverLayouts(fitting: format) : OrderedMap()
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

private func declarations<T>(_ json: JSON?, _ read: (JSON) throws -> T) throws -> OrderedMap<T> {
    var map = OrderedMap<T>()
    for (key, value) in json?.object?.entries ?? [] { map[key] = try read(value) }
    return map
}
private extension JObject {
    /// A whole number of things; anything else a template may have written is no limit.
    func count(_ key: String) -> Int? { number(key).flatMap(Int.init(exactly:)) }
}
