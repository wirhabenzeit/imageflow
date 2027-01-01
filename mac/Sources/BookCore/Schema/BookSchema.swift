import Foundation

/// Reads and checks the two files of a book. What it returns is what is saved, as with the zod schemas of src/project.ts that it was made after: known keys in the schema's order, defaults
/// filled in, keys of a newer app kept after them in the order they came, `title` trimmed.
///
/// A document of formats 1 to 7 is accepted when it is there (the `schema` cases of the tests). The error names the same place, but not always in zod's words.
public enum BookSchema {
    /// The one that is written.
    public static let newestFormat = 8
    /// What a book may say it `requires`: features that a version without them must not edit. There are none yet.
    static let knownFeatures: Set<ExactString> = []

    /// What the app holds after reading the two files, in the shape of the newest format whichever one they have. Formats 1 to 7 are read as `loadProject` of the Electron app does
    /// (`LegacySchema`), and then converted.
    public static func load(project: [UInt8], photos: [UInt8]) throws -> BookManifests {
        let photos = try readFile(photos, "photos.json"), project = Result { try readFile(project, "project.json") }
        if case .success(let written) = project, !isLegacy(written) {
            return BookManifests(project: Record(try parseProject(written)), photos: Record(try parsePhotos(photos)))
        }
        let index = try LegacySchema.parsePhotos(photos)
        return try LegacyConversion.converted(LegacyBook(project: Record(LegacySchema.withFormat(try LegacySchema.parseProject(project.get()), index)), photos: Record(index)))
    }
    /// Whether project.json is of one of the formats 1 to 7, or of none.
    static func isLegacy(_ project: JSON) -> Bool { !(project.object?.number("schemaVersion").map { $0 > Double(LegacySchema.newestFormat) } ?? false) }
    static func readFile(_ bytes: [UInt8], _ file: String) throws -> JSON {
        do { return try JSONParser.parse(bytes) } catch let error as JSONError { throw DocumentError(.unreadable(error.reason), at: [file]) }
    }

    /// Refuses what is not of the newest format.
    static func parseProject(_ value: JSON) throws -> JObject {
        try refuseNewer(value, than: newestFormat)
        return try inside("project.json") {
            try checkReservedKeys(value)
            if let features = value.object?["requires"] {
                guard let names = features.array?.strings, names.count == features.array?.items.count else { throw DocumentError("Invalid input: expected a list of names", at: ["requires"]) }
                if let unknown = names.first(where: { !knownFeatures.contains(ExactString($0)) }) { throw DocumentError(.unknownFeature(unknown)) }
            }
            return try projectShape(value, projectFields)
        }
    }
    static func refuseNewer(_ project: JSON, than newest: Int) throws {
        if let version = project.object?.number("schemaVersion"), isFormat(project.object?["schemaVersion"], newerThan: newest) {
            throw DocumentError(.newerFormat(Int(min(version, 1e9))), at: ["project.json"])
        }
    }
    static func isFormat(_ version: JSON?, newerThan newest: Int) -> Bool { version?.number.map { $0.isFinite && $0 == $0.rounded() && $0 > Double(newest) } ?? false }
    static func parsePhotos(_ value: JSON) throws -> JObject {
        try inside("photos.json") {
            try checkReservedKeys(value)
            return try read(value, as: photosShape)
        }
    }
    /// One spread of a project, for a command that changed only this one. Reserved keys are looked for at the end of its
    /// batch (`CommandRun.finished`).
    static func parseSpread(_ value: JObject) throws -> JObject {
        try inside("project.json", "spreads", value.string("id") ?? "") { try read(.object(value), as: spreadShape) }
    }
    static func parseCover(_ value: JObject) throws -> JObject { try inside("project.json", "cover") { try read(.object(value), as: coverShape) } }
    /// The `texts` and `files` of a project.
    static func parseTexts(_ value: JObject) throws -> JObject { try inside("project.json", "texts") { try read(.object(value), as: textsShape) } }
    static func parseFiles(_ value: JObject) throws -> JObject { try inside("project.json", "files") { try read(.object(value), as: filesShape) } }

    /// A parsed value with the keys of its objects in the order of `written`, of which it was made; what the parse added
    /// comes last. The parse puts the keys it knows first, which the TypeScript commands do only when a batch has ended.
    static func inWrittenOrder(_ parsed: JSON, _ written: JSON?) -> JSON {
        if let object = parsed.object, let source = written?.object {
            let ordered = JObject()
            for key in source.keys { if let value = object[key] { ordered[key] = inWrittenOrder(value, source[key]) } }
            for (key, value) in object.entries where !ordered.has(key) { ordered[key] = value }
            return .object(ordered)
        }
        if let array = parsed.array, let source = written?.array, array.items.count == source.items.count {
            return .list(zip(array.items, source.items).map { inWrittenOrder($0, $1) })
        }
        return parsed
    }

    // MARK: Keys

    /// Names every JavaScript object has.
    private static let inheritedNames: Set<ExactString> = [
        "constructor", "hasOwnProperty", "isPrototypeOf", "propertyIsEnumerable", "toString", "valueOf", "toLocaleString",
        "__proto__", "__defineGetter__", "__defineSetter__", "__lookupGetter__", "__lookupSetter__"]
    static func isInheritedName(_ s: String) -> Bool { inheritedNames.contains(ExactString(s)) }

    /// `identifier`: letters, digits, `_` and `-`, beginning with a letter or digit, and no name every object has.
    static func isIdentifier(_ s: String) -> Bool { hasIdentifierForm(s) && !isInheritedName(s) }
    static func hasIdentifierForm(_ s: String) -> Bool {
        guard let first = s.utf8.first, isLetterOrDigit(first) else { return false }
        return s.utf8.allSatisfy { isLetterOrDigit($0) || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-") }
    }

    private static let reservedKeys: Set<ExactString> = ["__proto__", "constructor", "prototype"]
    /// Refuses a key that would reach into JavaScript's own objects, at any depth. `path` leads to `value`.
    static func checkReservedKeys(_ value: JSON, at path: [String] = []) throws {
        guard let found = reservedKey(in: value), let key = found.first else { return }
        throw reserved(key, path + found.reversed())
    }
    /// The way to the first reserved key, from the key up; nil if there is none. An unknown key can hold values nested as
    /// deeply as the parser reads, so this takes as little stack for each level as it can.
    private static func reservedKey(in value: JSON) -> [String]? {
        if let object = value.object {
            for key in object.keys {
                if reservedKeys.contains(ExactString(key)) { return [key] }
                if let item = object[key], var found = reservedKey(in: item) { found.append(key); return found }
            }
        } else if let array = value.array {
            for n in array.items.indices { if var found = reservedKey(in: array.items[n]) { found.append(String(n)); return found } }
        }
        return nil
    }
    private static func reserved(_ key: String, _ path: [String]) -> DocumentError { DocumentError("The key \(key) is reserved. Remove it.", at: path) }
}

/// The two files of a book in the newest format, parsed.
public struct BookManifests: Sendable {
    public let project: Record, photos: Record
    /// Of a book that was read from an older format: what it said of this Mac.
    public let locations: LegacyLocations
    init(project: Record, photos: Record, locations: LegacyLocations = LegacyLocations()) { (self.project, self.photos, self.locations) = (project, photos, locations) }
}

/// The two files of a book in one of the formats 1 to 7, as they were saved until 1.2.0-beta.1 and as version 2 of the sync format carries them.
public struct LegacyBook: Sendable {
    public let project: Record, photos: Record
}

/// `projectSchema` and `photoIndexSchema` of src/project.ts. They never change again: a book of these formats, and a commit of version 2 of the sync format, is read by them for good.
public enum LegacySchema {
    public static let newestFormat = 7

    /// `loadProject`
    public static func load(project: [UInt8], photos: [UInt8]) throws -> LegacyBook {
        let photos = try parsePhotos(BookSchema.readFile(photos, "photos.json"))
        return LegacyBook(project: Record(withFormat(try parseProject(BookSchema.readFile(project, "project.json")), photos)), photos: Record(photos))
    }
    /// `parseDocument(projectSchema, value)`. The format is that of the project alone (`withFormat`).
    static func parseProject(_ value: JSON) throws -> JObject {
        try BookSchema.refuseNewer(value, than: newestFormat)
        return try inside("project.json") {
            try BookSchema.checkReservedKeys(value)
            let project = try projectShape(value, legacyProjectFields)
            project["schemaVersion"] = .number(Double(format(of: project)))
            return project
        }
    }
    /// `parseDocument(photoIndexSchema, value)`.
    static func parsePhotos(_ value: JSON) throws -> JObject {
        try inside("photos.json") {
            try BookSchema.checkReservedKeys(value)
            return try read(value, as: legacyPhotosShape)
        }
    }
    /// Whether a `schemaVersion` is that of a newer format than these.
    static func isNewerFormat(_ version: JSON?) -> Bool { BookSchema.isFormat(version, newerThan: newestFormat) }

    /// `bookFormatOf`: the oldest format that holds everything in the project, and in the photo index if given.
    static func format(of project: JObject, photos: JObject? = nil) -> Int {
        let spreads = (project.array("spreads")?.items ?? []).compactMap(\.object)
        func states(_ spread: JObject) -> [JObject] { [spread] + PageSide.allCases.compactMap { spread.object("pages")?.object($0.rawValue) } }
        func isTurned(_ box: JObject?) -> Bool { box?.has("rotation") == true || box?.has("mirror") == true }
        func hasTurnedBox(_ state: JObject) -> Bool { state.object("boxes")?.allValues.contains { isTurned($0.object) } ?? false }
        if spreads.contains(where: { states($0).contains { $0.object("sets")?.isEmpty == false } }) { return 7 }
        if project.object("texts")?.allValues.contains(where: { $0.object?.string("dialect")?.isEmpty == false }) == true { return 6 }
        let displaced = spreads.flatMap { $0.array("displaced")?.items ?? [] }.map { $0.object?.object("state") }
        if project.object("cover").map(hasTurnedBox) == true || spreads.contains(where: { states($0).contains(where: hasTurnedBox) })
            || displaced.contains(where: isTurned) { return 5 }
        if photos?.allValues.contains(where: { $0.object?.string("path") == nil }) == true { return 4 }
        if project.has("cover") { return 3 }
        return spreads.contains { $0.has("pages") || $0.has("split") || $0.has("displaced") } ? 2 : 1
    }
    /// `withBookFormat`: the project, marked with the format that it needs together with its photo index.
    static func withFormat(_ project: JObject, _ photos: JObject) -> JObject {
        let marked = project.shallowCopy()
        marked["schemaVersion"] = .number(Double(format(of: project, photos: photos)))
        return marked
    }
}

/// The result of a shape that returns an object.
private func read(_ value: JSON, as shape: Shape) throws -> JObject { try shape(value).object ?? JObject() }

/// Runs `body`; an error it throws is then placed inside `path`. Nothing is built while all goes well.
func inside<T>(_ path: String..., body: () throws -> T) throws -> T {
    do { return try body() } catch var error as DocumentError { error.path = path + error.path; throw error }
}

// MARK: - Shapes

private typealias Shape = DescribedShape<JSON>

private struct Field: Sendable {
    enum Missing: Sendable { case refused, leftOut, becomes(@Sendable () -> JSON) }
    let key: String, shape: Shape, missing: Missing
    init(_ key: String, _ shape: Shape, missing: Missing = .refused) { self.key = key; self.shape = shape; self.missing = missing }
    static func optional(_ key: String, _ shape: Shape) -> Field { Field(key, shape, missing: .leftOut) }
    /// A record that is empty when it is missing.
    static func filled(_ key: String, _ shape: Shape) -> Field { Field(key, shape, missing: .becomes { .record() }) }
    var says: (key: String, says: Value, missing: String) {
        let missing = switch self.missing { case .refused: "refused"; case .leftOut: "left out"; case .becomes(let make): Value(make()).jsonText }
        return (key, shape.says, missing)
    }
}
private func says(_ fields: [Field], _ rules: [String] = []) -> Value { Says.object(fields.map(\.says), unknown: "kept", rules: rules) }

private func readFields(_ value: JSON, _ fields: [Field]) throws -> JObject {
    guard let input = value.object else { throw DocumentError("Invalid input: expected object") }
    let output = JObject()
    for field in fields {
        if let present = input[field.key] { output[field.key] = try inside(field.key) { try field.shape(present) }; continue }
        switch field.missing {
        case .refused: throw DocumentError("It is missing.", at: [field.key])
        case .leftOut: break
        case .becomes(let make): output[field.key] = make()
        }
    }
    for (key, item) in input.entries where !fields.contains(where: { sameBytes($0.key, key) }) { output[key] = item }
    return output
}
private func object(_ fields: [Field]) -> Shape { Shape(says(fields)) { .object(try readFields($0, fields)) } }
private func record(_ item: Shape) -> Shape {
    Shape(Says.record(keys: "identifier", item.says)) { value in
        guard let input = value.object else { throw DocumentError("Invalid input: expected record") }
        return .record(try input.entries.map { key, value in
            guard BookSchema.isIdentifier(key) else { throw DocumentError("Use letters, digits, underscores, or hyphens.", at: [key]) }
            return (key, try inside(key) { try item(value) })
        })
    }
}
private func list(_ item: Shape) -> Shape {
    Shape(Says.list(item.says)) { value in
        guard let input = value.array else { throw DocumentError("Invalid input: expected array") }
        return .list(try input.items.enumerated().map { n, value in try inside(String(n)) { try item(value) } })
    }
}
/// A value that stays as it is when it passes the test.
private func only(_ says: Value, _ expected: String, _ test: @escaping @Sendable (JSON) -> Bool) -> Shape {
    Shape(says) { value in
        guard test(value) else { throw DocumentError(expected) }
        return value
    }
}

private let identifier = only(Says.text("identifier"), "Use letters, digits, underscores, or hyphens.") { $0.string.map(BookSchema.isIdentifier) ?? false }
private let text = only(Says.only("string"), "Invalid input: expected string") { $0.string != nil }
private let flag = only(Says.only("boolean"), "Invalid input: expected boolean") { $0.bool != nil }
private let onlyTrue = only(Says.constant(.bool(true)), "Invalid input: expected true") { $0.bool == true }
private func oneOf(_ options: [String]) -> Shape { only(Says.oneOf(options), "Invalid option") { $0.string.map { option in options.contains { sameBytes($0, option) } } ?? false } }
private func number(_ range: ClosedRange<Double>) -> Shape { only(Says.only("number", [("minimum", .number(range.lowerBound)), ("maximum", .number(range.upperBound))]), "It is not a number from \(JSONText.number(range.lowerBound)) to \(JSONText.number(range.upperBound)).") { $0.number.map(range.contains) ?? false } }
private let label = Shape(Says.text("trimmed, not empty")) { value in
    guard let string = value.string else { throw DocumentError("Invalid input: expected string") }
    let label = trimmed(string)
    if label.isEmpty { throw DocumentError("It is empty.") }
    return .string(label)
}

private func isScalar(_ value: JSON) -> Bool {
    switch value { case .string, .bool: return true; case .number(let n): return n.isFinite; default: return false }
}
/// `values`: a parameter's saved value is a scalar, or the items of a list parameter as flat records.
private let values = record(only(.string("a text, a number, a boolean, or a list of records of these"), "Invalid input") { value in
    isScalar(value) || value.array.map { $0.items.allSatisfy { $0.object.map { $0.allValues.allSatisfy(isScalar) } ?? false } } ?? false
})

// MARK: Layout states

private let centre = [Field("centerX", number(0...1)), Field("centerY", number(0...1))]
private let boxShape = Shape(says(boxFields, ["holds a photo or a text, not both", "crops, focus, rotation and mirror only with a photo"])) { value in
    let box = try readFields(value, boxFields)
    let hasPhoto = box.has("photo")
    if hasPhoto && box.has("text") || !hasPhoto && ["crops", "focus", "rotation", "mirror"].contains(where: box.has) {
        throw DocumentError("A box holds one assignment, and only photos have a crop.")
    }
    return .object(box)
}
private let turns: [Double] = [90, 180, 270]
private let boxFields: [Field] = [
    .optional("photo", identifier), .optional("text", identifier), .optional("crops", record(object(centre + [Field("zoom", number(1...20))]))),
    .optional("focus", object(centre)), .optional("rotation", only(.record([("enum", .list(turns.map(Value.number)))]), "Invalid input") { $0.number.map(turns.contains) ?? false }),
    .optional("mirror", onlyTrue), .filled("params", values)]

private let stateFields: [Field] = [.filled("params", values), .filled("boxes", record(boxShape)), .filled("elements", record(object([.filled("params", values)])))]
private let sets: Field = .optional("sets", record(Shape(Says.only("array", [("items", identifier.says), ("minItems", .number(1))])) { value in
    let items = try list(identifier)(value)
    if items.array?.items.isEmpty == true { throw DocumentError("A photo set without items has no entry in sets.") }
    return items
}))
/// Every item of a photo set has a box with a photo, and is an item of one set only.
private func checkSets(_ state: JObject) throws {
    var seen = Set<ExactString>()
    for key in state.object("sets")?.allValues.flatMap({ $0.array?.strings ?? [] }) ?? [] {
        guard state.object("boxes")?.object(key)?.has("photo") == true else { throw DocumentError("Every item of a photo set needs a box state with a photo.", at: ["sets"]) }
        guard seen.insert(ExactString(key)).inserted else { throw DocumentError("A box key is an item of one photo set at most once.", at: ["sets"]) }
    }
}

private let coverShape = object([Field("definition", identifier)] + stateFields)
private let setsRule = "each item of a set is a box with a photo, of one set"
private let pageShape = Shape(says(pageFields, [setsRule])) { value in
    let page = try readFields(value, pageFields)
    try checkSets(page)
    return .object(page)
}
private let pageFields = [.optional("definition", identifier)] + stateFields + [sets]
private let spreadShape = Shape(says(spreadFields, [setsRule, "split only with the state of a page"])) { value in
    let spread = try readFields(value, spreadFields)
    try checkSets(spread)
    if spread.has("split"), !PageSide.allCases.contains(where: { spread.object("pages")?.has($0.rawValue) == true }) {
        throw DocumentError("A spread shown as pages needs the state of at least one page.", at: ["split"])
    }
    return .object(spread)
}
private let spreadFields: [Field] = [Field("id", identifier), Field("definition", identifier)] + stateFields + [
    sets, .optional("pages", object([.optional("left", pageShape), .optional("right", pageShape)])), .optional("split", onlyTrue),
    .optional("displaced", list(object([Field("from", oneOf(["spread", "left", "right"])), Field("box", identifier), Field("state", Shape(.record([("allOf", .list([boxShape.says, .string("with a photo or a text")]))])) { value in
        let state = try boxShape(value)
        guard state.object?.has("photo") == true || state.object?.has("text") == true else { throw DocumentError("Only content is set aside: a photo or a text.") }
        return state
    })])))]

// MARK: The project

/// zod counts the code points of a string for `max`.
private let dialect = only(Says.only("string", [("minLength", .number(1)), ("maxLength", .number(64))]), "Invalid input") { $0.string.map { (1...64).contains($0.unicodeScalars.count) } ?? false }
/// What an entry has under `linked`. A name that breaks the rule is no reason to refuse a book: nothing is read by it, and it is not shown (`SourceLocator.name`).
private let linked = object([.optional("name", text)])
private let packagePath = Shape(Says.text("path in the book")) { value in
    guard let path = value.string else { throw DocumentError("Invalid input: expected string") }
    if path.begins(with: "/") { throw DocumentError("A path is one in the book's folder.") }
    return value
}
private let linkedText = object([Field("linked", linked), .optional("dialect", dialect)])
private let linkedFile = object([Field("linked", linked)])
private let legacyLinkedText = object([Field("path", text), Field("linked", onlyTrue), .optional("dialect", dialect)])
private let dialectText = object([Field("path", text), Field("dialect", dialect)])
private let legacyLinkedFile = object([Field("path", text), Field("linked", onlyTrue)])
/// A path in the book, or the first of the shapes that fits.
private func reference(_ shapes: Shape...) -> Shape {
    Shape(Says.either([Says.only("string")] + shapes.map(\.says))) { value in
        if value.string != nil { return value }
        for shape in shapes { if let reference = try? shape(value) { return reference } }
        throw DocumentError("Invalid input")
    }
}
private let legacyTextReference = reference(legacyLinkedText, dialectText)
private let legacyTextsShape = record(Shape(legacyTextReference.says) { value in
    do { return try legacyTextReference(value) } catch {
        // Where only the length of the dialect is wrong, zod names that, unless either shape could be meant.
        guard let text = value.object, text["dialect"]?.string != nil, text["linked"]?.bool != true else { throw error }
        let shorter = text.shallowCopy()
        shorter["dialect"] = .string("x")
        guard (try? legacyTextReference(.object(shorter))) != nil else { throw error }
        throw DocumentError("It has to be 1 to 64 characters long.", at: ["dialect"])
    }
})
private let legacyFilesShape = record(reference(legacyLinkedFile))

/// A text or a file is a path in the book, `{ "linked": … }`, or a path with what else is said of a text. Never both.
private func current(_ linked: Shape, _ package: Shape?) -> Shape {
    record(Shape(Says.either([packagePath.says, linked.says] + (package.map { [$0.says] } ?? []))) { value in
        if value.string != nil { return try packagePath(value) }
        guard let entry = value.object else { throw DocumentError("Invalid input") }
        if entry.has("linked") {
            if entry.has("path") { throw DocumentError("A linked source has no path.", at: ["path"]) }
            return try linked(value)
        }
        guard let package else { throw DocumentError("Invalid input") }
        return try package(value)
    })
}
private let textsShape = current(linkedText, object([Field("path", packagePath), Field("dialect", dialect)]))
private let filesShape = current(linkedFile, nil)

/// zod's `z.uuid()`: in either case, but for the one of only f, which is lower case.
func isUUID(_ s: String) -> Bool {
    let bytes = Array(s.utf8)
    guard bytes.count == 36 else { return false }
    for (n, byte) in bytes.enumerated() { guard [8, 13, 18, 23].contains(n) ? byte == UInt8(ascii: "-") : hexDigit(byte) != nil else { return false } }
    if ["00000000-0000-0000-0000-000000000000", "ffffffff-ffff-ffff-ffff-ffffffffffff"].contains(where: { sameBytes($0, s) }) { return true }
    return (UInt8(ascii: "1")...UInt8(ascii: "8")).contains(bytes[14]) && "89abAB".utf8.contains(bytes[19])
}
/// A SHA-256 as the app writes one.
func isHash(_ s: String) -> Bool { s.utf8.count == 64 && s.utf8.allSatisfy { isDigit($0) || ($0 >= 0x61 && $0 <= 0x66) } }

private let projectFields = fieldsOfProject(formats: BookSchema.newestFormat...BookSchema.newestFormat, texts: textsShape, files: filesShape)
private let legacyProjectFields = fieldsOfProject(formats: 1...LegacySchema.newestFormat, texts: legacyTextsShape, files: legacyFilesShape)
private func fieldsOfProject(formats: ClosedRange<Int>, texts: Shape, files: Shape) -> [Field] { [
    Field("schemaVersion", only(.record([("enum", .list(formats.map { .number(Double($0)) }))]), "Invalid input") { value in formats.contains { Double($0) == value.number } }),
    Field("title", label), .optional("bookId", only(Says.text("UUID"), "Invalid UUID") { $0.string.map(isUUID) ?? false }), .optional("importMode", oneOf(["copy", "link"])),
    Field("template", object([Field("id", identifier), Field("version", label), .optional("hash", only(Says.text("SHA-256"), "Invalid string") { $0.string.map(isHash) ?? false })])),
    .optional("format", identifier), .filled("params", values), .filled("texts", texts), .filled("files", files),
    .optional("cover", coverShape), Field("spreads", list(spreadShape))] }

private func says(ofProject fields: [Field], _ rules: [String] = []) -> Value { says(fields, ["the IDs of spreads are unique"] + rules) }
private func projectShape(_ value: JSON, _ fields: [Field]) throws -> JObject {
    let project = try readFields(value, fields)
    var ids = Set<ExactString>()
    for spread in project.array("spreads")?.items ?? [] {
        guard let id = spread.object?.string("id"), ids.insert(ExactString(id)).inserted else { throw DocumentError("Spread IDs must be unique.", at: ["spreads"]) }
    }
    return project
}

private let photoTexts: [Field] = ["caption", "title", "credit", "altText"].map { .optional($0, text) }
    + ["captured", "location", "camera"].map { field in .optional(field, Shape(.string("refused")) { _ in throw DocumentError("\(field) is read from the photo file and is read-only. Remove it from photos.json.") }) }
private let photoFields: [Field] = [.optional("path", packagePath), .optional("linked", linked)] + photoTexts
private let legacyPhotoFields: [Field] = [.optional("path", text), .optional("linked", flag)] + photoTexts
private let unreadableSource = DocumentError("This photo has no path and names no source this version of ImageFlow can read. If a newer version of ImageFlow saved it, update ImageFlow to open it.", at: ["path"])

private let legacyPhotosShape = record(Shape(.record([("allOf", .list([says(legacyPhotoFields), LegacyLocator.says]))])) { value in
    let photo = try readFields(value, legacyPhotoFields)
    if LegacyLocator(photo) == nil { throw unreadableSource }
    return .object(photo)
})
private let photosShape = record(Shape(.record([("allOf", .list([says(photoFields, ["linked without a path", "photos without local"]), SourceLocator.says]))])) { value in
    let photo = try readFields(value, photoFields)
    guard let locator = SourceLocator(photo) else { throw unreadableSource }
    if case .linked = locator, photo.has("path") { throw DocumentError("A linked source has no path.", at: ["path"]) }
    if photo.object("photos")?.has("local") == true { throw DocumentError("What this Mac calls a photo is not kept in the book.", at: ["photos", "local"]) }
    return .object(photo)
})

// MARK: - What is saved

extension BookSchema {
    static var described: Value {
        .record([("project.json", says(ofProject: projectFields, ["requires, if there, names only known features"])), ("knownFeatures", .list(knownFeatures.map(Value.text))), ("photos.json", photosShape.says)])
    }
}
extension LegacySchema {
    static var described: Value { .record([("project.json", says(ofProject: legacyProjectFields)), ("photos.json", legacyPhotosShape.says)]) }
}
