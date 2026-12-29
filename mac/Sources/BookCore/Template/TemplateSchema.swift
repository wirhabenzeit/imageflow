/// `infoSchema` (mac/Tests/BookCoreTests/Generator/declarations.ts): checks the declarations a page reports before anything reads them:
/// code of the template's author can have written them. What is accepted here is accepted there (the `checks` of the template
/// cases), and unknown keys pass where they pass there. The error names the same place (of controls, the control), not always in zod's words.
enum TemplateSchema {
    static func check(_ json: JSON) throws {
        try checkNames(json)
        try info(json)
    }
    /// `__proto__` would reach into JavaScript's own objects, at any depth.
    private static func checkNames(_ json: JSON) throws {
        for (key, value) in json.object?.entries ?? [] {
            if sameBytes(key, "__proto__") { throw TemplateError(problem: "The template reported an invalid name.") }
            try checkNames(value)
        }
        for item in json.array?.items ?? [] { try checkNames(item) }
    }
}

/// Throws when a value is not as it has to be.
private typealias Rule = @Sendable (JSON) throws -> Void

private func inside(_ path: String..., body: () throws -> Void) throws {
    do { try body() } catch var error as TemplateError { error.path = path + error.path; throw error }
}
private func refuse(_ problem: String, at path: String...) -> TemplateError { TemplateError(problem: problem, path: path) }

// MARK: Rules for any value

private struct Field: Sendable {
    let key: String, rule: Rule, isOptional: Bool
    init(_ key: String, _ rule: @escaping Rule) { self.key = key; self.rule = rule; isOptional = false }
    private init(optional key: String, _ rule: @escaping Rule) { self.key = key; self.rule = rule; isOptional = true }
    static func optional(_ key: String, _ rule: @escaping Rule) -> Field { Field(optional: key, rule) }
}
/// With `isStrict` it has no other keys. `also` is checked last.
private func object(_ fields: [Field], isStrict: Bool = false, also: (@Sendable (JObject) throws -> Void)? = nil) -> Rule {
    { value in
        guard let object = value.object else { throw refuse("Invalid input: expected object") }
        for field in fields {
            if let value = object[field.key] { try inside(field.key) { try field.rule(value) } }
            else if !field.isOptional { throw refuse("It is missing.", at: field.key) }
        }
        if isStrict, let key = object.keys.first(where: { key in !fields.contains { sameBytes($0.key, key) } }) { throw refuse("Unrecognized key: \"\(key)\"") }
        try also?(object)
    }
}
private func record(_ item: @escaping Rule, isKey: @escaping @Sendable (String) -> Bool = BookSchema.isIdentifier) -> Rule {
    { value in
        guard let object = value.object else { throw refuse("Invalid input: expected record") }
        for (key, value) in object.entries {
            if !isKey(key) { throw refuse("Invalid key in record", at: key) }
            try inside(key) { try item(value) }
        }
    }
}
private func list(_ item: @escaping Rule, min: Int = 0, max: Int = .max) -> Rule {
    { value in
        guard let items = value.array?.items else { throw refuse("Invalid input: expected array") }
        for (n, value) in items.enumerated() { try inside(String(n)) { try item(value) } }
        if items.count < min { throw refuse("It needs at least \(min).") }
        if items.count > max { throw refuse("It has more than \(max).") }
    }
}
private func only(_ expected: String, _ test: @escaping @Sendable (JSON) -> Bool) -> Rule {
    { value in if !test(value) { throw refuse(expected) } }
}
private func text(_ expected: String, _ test: @escaping @Sendable (String) -> Bool) -> Rule { only(expected) { $0.string.map(test) ?? false } }
private func oneOf(_ options: String...) -> Rule { text("Invalid option: expected " + options.joined(separator: " or ")) { text in options.contains { sameBytes($0, text) } } }
/// A text without white space around it, of at least one character. zod counts code points.
private func words(max: Int = .max) -> Rule {
    text(max == .max ? "It is no text, or empty." : "It is no text of 1 to \(max) characters.") { (1...max).contains(trimmed($0).unicodeScalars.count) }
}
private func number(_ expected: String, _ test: @escaping @Sendable (Double) -> Bool) -> Rule { only("Invalid input: expected " + expected) { $0.number.map { $0.isFinite && test($0) } ?? false } }
/// A whole number that JavaScript holds exactly.
private func whole(from least: Double) -> Rule { number("a whole number from \(JSONText.number(least))") { $0 == $0.rounded() && $0 >= least && $0 <= 9_007_199_254_740_991 } }

private let anyText = text("Invalid input: expected string") { _ in true }
private let flag = only("Invalid input: expected boolean") { $0.bool != nil }
private let anyNumber = number("number") { _ in true }
private let positive = number("a number greater than zero") { $0 > 0 }
private let identifier = text("Use letters, digits, underscores, or hyphens.", BookSchema.isIdentifier)
private func isScalar(_ value: JSON) -> Bool {
    switch value { case .string, .bool: return true; case .number(let n): return n.isFinite; default: return false }
}
private let scalar = only("Invalid input", isScalar)

// MARK: Parameters and controls

private let parameterFields: [Field] = [Field("label", words()), .optional("description", words(max: 1000))]
private let date = text("Invalid ISO date", isDate)
private let numberFields: [Field] = [.optional("min", anyNumber), .optional("max", anyNumber), .optional("step", positive), .optional("unit", anyText)]
private let scalarFields: [ExactString: [Field]] = [
    "boolean": [Field("default", flag), .optional("shows", oneOf("caption"))],
    "string": [Field("default", anyText), .optional("multiline", flag), .optional("maxLength", whole(from: 0)), .optional("placeholder", anyText), .optional("markdown", oneOf("inline"))],
    "integer": numberFields + [Field("default", whole(from: -9_007_199_254_740_991))],
    "number": numberFields + [Field("default", anyNumber)],
    "enum": [Field("default", anyText), Field("options", list(anyText, min: 1)), .optional("labels", record(anyText) { _ in true })],
    "color": [Field("default", text("Invalid color", isColor))],
    "date": [Field("default", date), .optional("min", date), .optional("max", date), .optional("precision", oneOf("day", "month"))],
    "file": [Field("default", oneOf("")), Field("accept", list(text("Use lowercase file extensions such as .gpx.") { extensionText in
        let rest = extensionText.utf8.dropFirst()
        return extensionText.utf8.first == UInt8(ascii: ".") && (1...10).contains(rest.count) && rest.allSatisfy(isLowercaseOrDigit)
    }, min: 1))],
]
private let listFields: [Field] = [
    Field("item", { value in
        try record(parameter(scalarFields)) { BookSchema.isIdentifier($0) && !sameBytes($0, "id") }(value)
        if value.object?.isEmpty == true { throw refuse("A list item needs at least one field.") }
    }),
    .optional("min", whole(from: 0)), .optional("max", whole(from: 1)), Field("default", list(record(scalar) { _ in true })),
]
/// One of the types, with a default it accepts itself.
private func parameter(_ types: [ExactString: [Field]]) -> Rule {
    { value in
        guard let declared = value.object else { throw refuse("Invalid input: expected object") }
        guard let fields = declared.string("type").flatMap({ types[ExactString($0)] }) else { throw refuse("Invalid input", at: "type") }
        try object(parameterFields + fields)(value)
        if let min = declared.number("min"), let max = declared.number("max"), declared.string("type") == "list", min > max { throw refuse("A list's min cannot be more than its max.") }
        if try !Parameter(value).accepts(declared["default"] ?? .null) { throw refuse("Default must satisfy the parameter constraints.") }
    }
}
private let parameters = record(parameter(scalarFields.merging(["list": listFields]) { $1 }))

private let condition = record { value in
    if value.array != nil { try list(scalar, min: 1)(value) } else { try scalar(value) }
}
private func control(_ value: JSON) throws {
    // A text, or one of two objects. What is wrong inside an object that is neither is not told.
    if value.string != nil { return try identifier(value) }
    let described: [Field] = [.optional("description", words(max: 1000)), .optional("when", condition)]
    let shapes = [object([Field("parameter", identifier), .optional("label", words(max: 200))] + described, isStrict: true),
                  object([Field("group", words(max: 200)), Field("controls", list(control, min: 1))] + described, isStrict: true)]
    for shape in shapes { do { return try shape(value) } catch is TemplateError {} }
    throw refuse("It is neither a parameter nor a group of controls.")
}
private let controls: Field = .optional("controls", list(control)), bar: Field = .optional("bar", list(identifier))

// MARK: Layouts

private let presentation = oneOf("dialog", "inline")
private let element = object([Field("label", anyText), Field("parameters", parameters), controls, bar, .optional("editor", object([
    .optional("label", anyText), Field("parameters", list(identifier)), .optional("spread", list(identifier)), Field("presentation", presentation)]))])
private let box = object([Field("type", oneOf("photo", "markdown", "photoSet")), Field("label", anyText), Field("parameters", parameters), controls, bar,
    .optional("flowOrder", anyNumber), .optional("composition", identifier), .optional("min", anyNumber), .optional("max", anyNumber)])
private let layoutFields: [Field] = [Field("label", anyText), Field("parameters", parameters), controls, Field("boxes", record(box)), Field("elements", record(element))]
private let layout = object(layoutFields + [Field("span", oneOf("spread", "page")), .optional("sides", list(oneOf("left", "right"))),
    .optional("declaresAnchors", flag), .optional("declaresCredits", flag), .optional("family", identifier), .optional("variant", record(scalar))])

private let options = record(anyText) { _ in true }
private let family = object([Field("label", anyText), .optional("picker", object([.optional("label", anyText), .optional("component", only("Invalid input: expected true") { $0.bool == true }),
    .optional("choice", object([Field("tag", identifier), Field("options", options)])),
    .optional("choices", list(object([Field("tag", identifier), Field("label", anyText), Field("options", options)])))]))])

// MARK: Formats

private let length = object([Field("value", number("a length of at least zero") { $0 >= 0 }), Field("unit", oneOf("mm", "pt", "in"))])
private let positiveLength: Rule = { value in
    try length(value)
    if value.object?.number("value") == 0 { throw refuse("Use a length greater than zero.") }
}
private func lengths(_ keys: String..., isStrict: Bool = false) -> Rule { object(keys.map { Field($0, length) }, isStrict: isStrict) }
private func output(isStrict: Bool) -> Rule {
    object([Field("container", oneOf("pdf")), Field("colorSpace", oneOf("sRGB")), Field("transparency", oneOf("allow", "forbid")),
        .optional("resolution", object([Field("min", positive), Field("target", positive), Field("max", positive)]) { limits in
            guard let min = limits.number("min"), let target = limits.number("target"), let max = limits.number("max"), min <= target, target <= max else {
                throw refuse("Resolution must satisfy min ≤ target ≤ max.")
            }
        }),
        .optional("minTextSize", positiveLength), .optional("maxFileSize", whole(from: 1))], isStrict: isStrict)
}
private func pageCount(steps: [Double]) -> Field {
    Field("pageCount", object([Field("min", whole(from: 1)), Field("max", whole(from: 1)), Field("step", only("Invalid input") { $0.number.map(steps.contains) ?? false })]) { rule in
        if let min = rule.number("min"), let max = rule.number("max"), max < min { throw refuse("Maximum page count must be at least the minimum.") }
    })
}
private let commonFields: [Field] = [Field("label", words()), Field("trim", object([Field("width", positiveLength), Field("height", positiveLength)])), Field("output", output(isStrict: false))]
private let facingInsets = lengths("top", "bottom", "outside", "binding"), pageInsets = lengths("top", "bottom", "left", "right")
private let facingFormat = object(commonFields + [Field("bleed", facingInsets), Field("safe", facingInsets), Field("structure", object([
    .optional("facingPages", only("Invalid input: expected true") { $0.bool == true }), Field("delivery", oneOf("pages", "spreads")),
    Field("ends", oneOf("single-pages", "inside-covers")), pageCount(steps: [2, 4])]) { structure in
        if structure.string("delivery") == "spreads" && structure.string("ends") == "single-pages" {
            throw refuse("delivery: 'spreads' cannot have ends: 'single-pages': a PDF of whole spreads cannot open on a single right page.", at: "ends")
        }
    })])
private let singlePageFormat = object(commonFields + [Field("bleed", pageInsets), Field("safe", pageInsets),
    Field("structure", object([Field("facingPages", only("Invalid input: expected false") { $0.bool == false }), pageCount(steps: [1, 2, 4])], isStrict: true))])
/// `formatSchema`
private let format: Rule = { value in
    let isFacing = value.object?.object("structure")?["facingPages"]?.bool != false
    // Sides named as in the other kind of format come first.
    for key in ["bleed", "safe"] {
        guard let insets = value.object?.object(key), (isFacing ? ["left", "right"] : ["outside", "binding"]).contains(where: insets.has) else { continue }
        throw refuse(isFacing ? "Formats with facing pages use outside and binding instead of left and right." : "Formats without facing pages use left and right instead of outside and binding.", at: key)
    }
    try (isFacing ? facingFormat : singlePageFormat)(value)
    if let problem = try PrintFormat(value).measured?.problem { throw refuse(problem) }
}

private let edges = lengths("top", "right", "bottom", "left", isStrict: true)
private func pair(_ rule: @escaping Rule) -> Rule { object([Field("back", rule), Field("front", rule)], isStrict: true) }
private let widths = object([Field("spine", positiveLength), .optional("flaps", pair(positiveLength))], isStrict: true)
private let band = object([Field("from", whole(from: 1)), Field("to", whole(from: 1)), Field("value", widths)], isStrict: true) { band in
    if let from = band.number("from"), let to = band.number("to"), from > to { throw refuse("The end of a page-count band must be at least its start.") }
}
/// `coverFormatSchema`
private let coverFormat = object([
    Field("kind", oneOf("wrap")), Field("height", positiveLength), Field("panels", pair(positiveLength)),
    Field("widths", { value in
        guard let kind = value.object?.string("kind") else { throw value.object == nil ? refuse("Invalid input: expected object") : refuse("Invalid input", at: "kind") }
        switch kind {
        case "fixed": try object([Field("kind", anyText), Field("value", widths)], isStrict: true)(value)
        case "page-bands": try object([Field("kind", anyText), Field("bands", list(band, min: 1))], isStrict: true)(value)
        default: throw refuse("Invalid input", at: "kind")
        }
    }),
    Field("outer", object([Field("kind", oneOf("bleed", "wrap")), Field("insets", edges)], isStrict: true)),
    Field("safe", object([Field("back", edges), Field("spine", edges), Field("front", edges)], isStrict: true)),
    .optional("flaps", object([Field("safe", pair(edges))], isStrict: true)),
    .optional("foldAvoidance", object([Field("back", length), Field("front", length)], isStrict: true)),
    Field("output", output(isStrict: true)),
], isStrict: true)

// MARK: The template

private func isLowercaseOrDigit(_ byte: UInt8) -> Bool { isDigit(byte) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) }
/// `https://` and a host of two or more names, the first of which may be `*.`, and a port. It becomes part of a security policy.
private func isOrigin(_ text: String) -> Bool {
    guard text.begins(with: "https://") else { return false }
    var host = text.utf8.dropFirst("https://".utf8.count)
    if host.starts(with: "*.".utf8) { host = host.dropFirst(2) }
    let parts = host.split(separator: UInt8(ascii: ":"), maxSplits: 1, omittingEmptySubsequences: false)
    if parts.count == 2, !(1...5).contains(parts[1].count) || !parts[1].allSatisfy(isDigit) { return false }
    let names = (parts.first ?? host).split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
    return names.count >= 2 && names.allSatisfy { !$0.isEmpty && $0.allSatisfy { isLowercaseOrDigit($0) || $0 == UInt8(ascii: "-") } }
}
private let info = object([
    Field("id", identifier), Field("version", anyText), .optional("label", anyText), .optional("description", anyText), .optional("preview", anyText),
    .optional("basedOn", object([Field("id", identifier), Field("version", anyText)])),
    Field("parameters", parameters), controls,
    Field("spreads", record(layout)),
    .optional("coverLayouts", record(object(layoutFields + [.optional("formats", list(identifier))]))),
    .optional("coverFormats", record(coverFormat)),
    .optional("editors", record(object([.optional("label", anyText), Field("parameters", list(identifier)), .optional("presentation", presentation)]))),
    .optional("layoutFamilies", record(family)),
    .optional("openingSpreads", list(object([]))),
    .optional("network", list(text("It is no HTTPS origin.", isOrigin), max: 20)),
    Field("format", format), Field("formatId", identifier), Field("formats", record(anyText)),
    .optional("structures", record(object([]))), .optional("printFormats", record(format)),
])
