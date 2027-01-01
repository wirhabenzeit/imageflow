import Foundation

/// Which records a remote may hold: for version 2 of the sync format the zod schemas of src/sync-snapshot.ts, src/asset-facts.ts and src/mirror.ts. A
/// `SyncShape` throws where the schema fails, and otherwise returns what the parse makes of the value, which differs from
/// it only by the keys the schema strips.
typealias SyncShape = DescribedShape<Value>

struct SyncField: Sendable {
    let key: String, shape: SyncShape, isOptional: Bool
    init(_ key: String, _ shape: SyncShape) { self.key = key; self.shape = shape; isOptional = false }
    private init(optional key: String, _ shape: SyncShape) { self.key = key; self.shape = shape; isOptional = true }
    static func optional(_ key: String, _ shape: SyncShape) -> SyncField { SyncField(optional: key, shape) }
}

enum SyncSchema {
    /// What an object does with a key it does not know.
    enum Unknown: String { case refused, kept, dropped }

    static func object(_ unknown: Unknown, _ fields: [SyncField]) -> SyncShape {
        SyncShape(Says.object(fields.map { ($0.key, $0.shape.says, $0.isOptional ? "left out" : "refused") }, unknown: unknown.rawValue)) { value in
            guard let input = value.record else { throw DocumentError("Invalid input: expected object") }
            var output = Record()
            for field in fields {
                if let present = input[field.key] { output[field.key] = try inside(field.key) { try field.shape(present) } }
                else if !field.isOptional { throw DocumentError("It is missing.", at: [field.key]) }
            }
            if unknown == .dropped { return .record(output) }
            for (key, item) in input.fields where !fields.contains(where: { sameBytes($0.key, key) }) {
                if unknown == .refused { throw DocumentError("Unrecognized key", at: [key]) }
                if !isPrototype(key) { output[key] = item }
            }
            return .record(output)
        }
    }
    static func record(_ item: SyncShape) -> SyncShape { record(keys: nil, { _ in true }, item) }
    /// `keys`: what a key has to be, by name.
    static func record(keys: String?, _ accepts: @escaping @Sendable (String) -> Bool, _ item: SyncShape) -> SyncShape {
        SyncShape(Says.record(keys: keys, item.says)) { value in
            guard let input = value.record else { throw DocumentError("Invalid input: expected record") }
            var output = Record()
            for (key, value) in input.fields where !isPrototype(key) {
                guard accepts(key) else { throw DocumentError("Invalid key in record", at: [key]) }
                output[key] = try inside(key) { try item(value) }
            }
            return .record(output)
        }
    }
    /// zod leaves `__proto__` out of every object and record it makes, though not out of a value it only passes on.
    private static func isPrototype(_ key: String) -> Bool { sameBytes(key, "__proto__") }

    private static func only(_ says: Value, _ expected: String, _ test: @escaping @Sendable (Value) -> Bool) -> SyncShape {
        SyncShape(says) { value in
            guard test(value) else { throw DocumentError(expected) }
            return value
        }
    }
    /// `rule`: what the text has to be, by name.
    static func text(_ rule: String? = nil, _ test: @escaping @Sendable (String) -> Bool = { _ in true }) -> SyncShape { only(rule.map(Says.text) ?? Says.only("string"), "Invalid input: expected " + (rule ?? "string")) { $0.string.map(test) ?? false } }
    static func version(_ version: Int) -> SyncShape { only(Says.constant(.number(Double(version))), "Invalid input: expected \(version)") { $0.number == Double(version) } }
    static let any = SyncShape(.string("anything")) { $0 }
    static let digest = text("a SHA-256", isHash)
    static let uuid = text("a UUID", isUUID)
    static let instant = text("an ISO instant", isInstant)
    private static let finite = only(Says.only("number"), "Invalid input: expected number") { $0.number?.isFinite ?? false }
    /// `z.number().int().positive()`, which ends where doubles stop counting.
    private static let size = only(Says.only("integer", [("minimum", .number(1))]), "Invalid input: expected a positive integer") { $0.number.map { $0 > 0 && $0 <= 9_007_199_254_740_991 && $0 == $0.rounded() } ?? false }

    // MARK: Records of a remote

    static func commitHeader(_ version: SyncVersion) -> [SyncField] { version == .two ? headerOfVersion2 : headerOfVersion3 }
    private static let headerOfVersion2 = header(2, uuid, instant)
    private static let headerOfVersion3 = header(3, text("a UUID in lower case") { isUUID($0) && !$0.utf8.contains { $0 >= 0x41 && $0 <= 0x5A } },
                                                 text("an ISO instant with milliseconds") { isInstant($0) && $0.utf8.count == 24 })
        + [SyncField("bookFormat", only(Says.only("integer", [("minimum", .number(Double(LegacySchema.newestFormat + 1)))]), "Invalid input: expected the format of a book") { BookSchema.isFormat($0, newerThan: LegacySchema.newestFormat) })]
    private static func header(_ version: Int, _ uuid: SyncShape, _ instant: SyncShape) -> [SyncField] { [
        SyncField("version", self.version(version)), SyncField("commitId", uuid), SyncField("bookId", uuid),
        SyncField("parents", SyncShape(Says.only("array", [("items", uuid.says), ("maxItems", .number(16))])) { value in
            guard let parents = value.list, parents.count <= 16 else { throw DocumentError("Invalid input: expected at most 16 parents") }
            return .list(try parents.map { try uuid($0) })
        }),
        SyncField("bookStateRevision", digest), SyncField("createdAt", instant), SyncField("title", text("at most 400 characters") { $0.unicodeScalars.count <= 400 }),
        SyncField("stateDigest", digest), .optional("coverDigest", digest)] }
    static let remoteIdentity = [SyncField("version", version(1)), SyncField("remoteId", uuid)]
    static let tombstone = [SyncField("version", version(1)), SyncField("bookId", uuid), SyncField("deletedAt", instant)]

    static func stateBlob(_ version: SyncVersion) -> [SyncField] { version == .two ? blobOfVersion1 : blobOfVersion2 }
    private static let blobOfVersion1 = blob(1) { .optional($0, $1) }
    /// What a book may be without is there all the same, and empty.
    private static let blobOfVersion2 = blob(2) { SyncField($0, $1) }
    private static func blob(_ version: Int, _ maybe: (String, SyncShape) -> SyncField) -> [SyncField] { [
        SyncField("version", self.version(version)), SyncField("project", record(any)), SyncField("photos", record(any)), SyncField("assetsMeta", assetsMeta),
        SyncField("content", record(keys: "path in texts, files or template", isContentPath, digest)),
        SyncField("originals", record(object(.refused, [SyncField("digest", digest), SyncField("ext", text("a file extension", isExtension))]))),
        maybe("named", record(object(.refused, [SyncField("digest", digest), SyncField("at", instant), .optional("by", text("at most 100 characters") { $0.unicodeScalars.count <= 100 })]))),
        SyncField("proxies", record(keys: "SHA-256", isHash, object(.refused, [SyncField("sha256", digest), SyncField("ext", text(".jpg or .png") { PreviewType(rawValue: $0) != nil })]))),
        maybe("mirror", record(keys: "markdown or file, and an ID", isMirrorKey, object(.kept, [SyncField("digest", digest), SyncField("ext", text("a file extension, or empty") { $0.isEmpty || isExtension($0) }), SyncField("observed", instant)])))] }

    /// `assetsMetaSchema`: facts keep what a newer version adds to them, but for the time, the place and the camera.
    static let assetsMeta = object(.kept, [SyncField("version", version(1)), SyncField("assets", record(object(.kept, [
        SyncField("digest", digest), SyncField("width", size), SyncField("height", size),
        .optional("captured", object(.dropped, [SyncField("dateTime", text()), SyncField("offset", only(Says.either([Says.only("string"), Says.only("null")]), "Invalid input: expected string or null") { $0.isNull || $0.string != nil })])),
        .optional("location", object(.dropped, [SyncField("latitude", finite), SyncField("longitude", finite)])),
        .optional("camera", object(.dropped, [.optional("make", text()), .optional("model", text())])),
        SyncField("verified", instant),
        .optional("revisions", object(.kept, [SyncField("revision", text()), .optional("contentRevision", text())])),
        .optional("provided", object(.kept, ["title", "caption", "credit", "altText"].map { .optional($0, text()) })),
        .optional("extra", record(any))])))])

    /// `newer`: whether a record that this version refuses was written by a newer one, which has everything this one needs
    /// and more, or says so by its version.
    static func isNewer(_ value: Value, _ fields: [SyncField], than current: Int) -> Bool {
        guard let version = value.record?.number("version") else { return false }
        if version > Double(current) { return true }
        return version == Double(current) && (try? object(.kept, fields)(value)) != nil
    }
    /// A record as it is stored: nil for one that is not whole. Throws for a newer one.
    static func read(_ value: Value, _ fields: [SyncField], version: Int) throws -> Record? {
        if let read = try? object(.refused, fields)(value) { return read.record }
        if isNewer(value, fields, than: version) { throw SyncFormatError.newer }
        return nil
    }

    // MARK: Texts

    /// `.jpg`, `.png`, `.webp`…: lower case, with the dot.
    static func isExtension(_ s: String) -> Bool {
        s.utf8.first == UInt8(ascii: ".") && (2...11).contains(s.utf8.count) && s.utf8.dropFirst().allSatisfy { isDigit($0) || isLowerCase($0) }
    }
    private static func isLowerCase(_ byte: UInt8) -> Bool { byte >= 0x61 && byte <= 0x7A }

    /// `contentPath`: a path that stays inside `texts/`, `files/` or `template/`.
    static func isContentPath(_ path: String) -> Bool {
        guard path.unicodeScalars.count <= 1024, let folder = ["texts/", "files/", "template/"].first(where: { path.begins(with: $0) }) else { return false }
        // The pattern asks for any character after the folder, and `.` in it does not match the end of a line.
        guard let first = path.unicodeScalars.dropFirst(folder.unicodeScalars.count).first, ![0x0A, 0x0D, 0x2028, 0x2029].contains(first.value) else { return false }
        return path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && !part.elementsEqual(".".utf8) && !part.elementsEqual("..".utf8) && !part.contains(UInt8(ascii: "\\"))
        }
    }

    /// `mirrorKey`: `/^(?:markdown|file):[A-Za-z0-9](?:[A-Za-z0-9._-]{0,126}[A-Za-z0-9_-])?$/`
    static func isMirrorKey(_ key: String) -> Bool {
        guard let kind = ["markdown:", "file:"].first(where: { key.begins(with: $0) }) else { return false }
        let id = key.utf8.dropFirst(kind.utf8.count)
        guard let first = id.first, let last = id.last, isLetterOrDigit(first), id.count <= 128, last != UInt8(ascii: ".") else { return false }
        return id.allSatisfy { isLetterOrDigit($0) || "._-".utf8.contains($0) }
    }

    /// `z.iso.datetime()`: a day that exists, a time with seconds and any fraction of them, and `Z`.
    static func isInstant(_ s: String) -> Bool {
        let bytes = Array(s.utf8), form = Array("0000-00-00T00:00:00".utf8)
        guard bytes.count >= 20, bytes.last == UInt8(ascii: "Z") else { return false }
        for (byte, wanted) in zip(bytes, form) { guard wanted == UInt8(ascii: "0") ? isDigit(byte) : byte == wanted else { return false } }
        let fraction = bytes[19..<(bytes.count - 1)]
        guard fraction.isEmpty || fraction.first == UInt8(ascii: ".") && fraction.count > 1 && fraction.dropFirst().allSatisfy(isDigit) else { return false }
        func number(_ range: Range<Int>) -> Int { bytes[range].reduce(0) { $0 * 10 + Int($1 - 0x30) } }
        let year = number(0..<4), month = number(5..<7), day = number(8..<10)
        guard (1...12).contains(month), number(11..<13) < 24, number(14..<16) < 60, number(17..<19) < 60 else { return false }
        let isLeap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        return (1...[31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]).contains(day)
    }
}
