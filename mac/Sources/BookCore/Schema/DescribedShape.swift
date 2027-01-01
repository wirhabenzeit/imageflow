/// Reads a value: throws when it is invalid, else returns what the parse makes of it. It also says what it takes, in the words of JSON Schema where there are any, so that a change of what the
/// app reads and writes shows as one in `saved-formats.json` (`SavedFormats`). What it says is no second check: nothing is read by it.
struct DescribedShape<Source>: Sendable {
    let says: Value
    private let read: @Sendable (Source) throws -> Source
    init(_ says: Value, _ read: @escaping @Sendable (Source) throws -> Source) { (self.says, self.read) = (says, read) }
    func callAsFunction(_ value: Source) throws -> Source { try read(value) }
}

/// The words of a `DescribedShape`.
enum Says {
    static func only(_ type: String, _ more: [(String, Value)] = []) -> Value { .record([("type", .string(type))] + more) }
    /// A text with a rule of its own, by name.
    static func text(_ rule: String) -> Value { only("string", [("is", .string(rule))]) }
    static func constant(_ value: Value) -> Value { .record([("const", value)]) }
    static func oneOf(_ names: [String]) -> Value { only("string", [("enum", .list(names.map(Value.string)))]) }
    static func list(_ item: Value) -> Value { only("array", [("items", item)]) }
    static func record(keys: String? = nil, _ item: Value) -> Value { only("object", (keys.map { [("keys", .string($0))] } ?? []) + [("values", item)]) }
    static func either(_ shapes: [Value]) -> Value { .record([("anyOf", .list(shapes))]) }
    /// `missing`: what comes of a field that is not there. `rules`: names of what has to be true of several fields at once.
    static func object(_ fields: [(key: String, says: Value, missing: String)], unknown: String, rules: [String] = []) -> Value {
        only("object", [("fields", .record(fields.map { ($0.key, .record([("value", $0.says), ("missing", .string($0.missing))])) })), ("unknownFields", .string(unknown))]
            + (rules.isEmpty ? [] : [("rules", .list(rules.map(Value.string)))]))
    }
}

/// What the app saves: the book in its own format and in those it still reads, and what sync stores. `tests/compat/api-surface.ts` compares it with what was released.
enum SavedFormats {
    static var described: Value {
        func stored(_ fields: [SyncField]) -> Value { SyncSchema.object(.refused, fields).says }
        func sync(_ version: SyncVersion) -> Value {
            .record([("commit", stored(SyncSchema.commitHeader(version))), ("state", stored(SyncSchema.stateBlob(version)))])
        }
        return .record([
            ("bookFormat", .record([("newest", .number(Double(BookSchema.newestFormat))), ("\(BookSchema.newestFormat)", BookSchema.described), ("1-\(LegacySchema.newestFormat)", LegacySchema.described)])),
            ("syncFormat", .record([
                ("newest", .number(Double(SyncVersion(ofBook: Record([("schemaVersion", .number(Double(BookSchema.newestFormat)))])).rawValue))),
                ("3", sync(.three)), ("2", sync(.two)),
                ("remote.json", stored(SyncSchema.remoteIdentity)), ("deleted.json", stored(SyncSchema.tombstone)), ("templateOperation", stored(SyncSchema.templateOperation)),
            ])),
        ])
    }
}
