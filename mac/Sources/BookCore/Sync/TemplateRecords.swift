import Foundation

// The template library of the user in a remote, beside the books (src/template-library-sync.ts, and section 6 of docs/decisions/0012). Nothing there is ever replaced: a change is a record of its own, and a template an archive
// that is named by its digest.

/// One change of a template: another version, or its removal. It is stored once under `key` and never changed.
public struct TemplateOperation: Equatable, Sendable {
    public enum State: Hashable, Sendable {
        /// `hash` is of the files (`TemplateFiles.templateHash`), `archive` the SHA-256 of the `.imageflow-template` file they are in.
        case present(hash: String, archive: String)
        case removed
        public var hash: String? { if case .present(let hash, _) = self { return hash }; return nil }
    }
    public let id: String, template: String
    /// One more than that of the change it was made after. Two Macs that made theirs after the same one have the same.
    public let revision: Int
    public let state: State
    public init(id: String, template: String, revision: Int, state: State) { (self.id, self.template, self.revision, self.state) = (id, template, revision, state) }

    public static let operations = "templates/operations/", archives = "templates/archives/", version = 1
    public var key: String { "\(Self.operations)\(template)/\(revision)-\(id).json" }

    /// What a key says, or nil for that of something else.
    public static func place(of key: String) -> (template: String, revision: Int, id: String)? {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, key.begins(with: operations), isTemplateID(parts[2]), parts[3].ends(with: ".json") else { return nil }
        let name = parts[3].utf8.dropLast(5), digits = name.prefix { $0 != UInt8(ascii: "-") }, id = String(Substring(name.dropFirst(digits.count + 1)))
        guard let first = digits.first, first != UInt8(ascii: "0"), digits.allSatisfy(isDigit), let revision = Int(Substring(digits)), revision <= SyncSchema.largest, isUUID(id) else { return nil }
        return (parts[2], revision, id)
    }

    /// Nil for one that is damaged or not whole. Throws `SyncFormatError.newer` for one of a newer version, which is not this one's to pass over.
    public static func read(stored bytes: Data) throws -> TemplateOperation? {
        let json: Value
        // Only a field this version does not know can hold values nested so deeply.
        do { json = try Value(parsing: bytes) } catch let error as JSONError { if error.reason == .tooDeep { throw SyncFormatError.newer }; return nil }
        guard let record = try SyncSchema.read(json, SyncSchema.templateOperation, version: version), let id = record.string("operationId"), let template = record.string("templateId"),
              let revision = record.number("revision"), let state = record["state"]?.record else { return nil }
        if let hash = state.string("hash"), let archive = state.string("archive") { return TemplateOperation(id: id, template: template, revision: Int(revision), state: .present(hash: hash, archive: archive)) }
        return TemplateOperation(id: id, template: template, revision: Int(revision), state: .removed)
    }
    /// Throws for what is no record, such as one with an ID that no template may have.
    public func stored() throws -> Data {
        let state: Value
        switch self.state {
        case .present(let hash, let archive): state = .record([("hash", .string(hash)), ("archive", .string(archive))])
        case .removed: state = .record([("deleted", .bool(true))])
        }
        let record = Value.record([("version", .number(Double(Self.version))), ("operationId", .string(id)), ("templateId", .string(template)), ("revision", .number(Double(revision))), ("state", state)])
        return Data(try CanonicalJSON.bytes(SyncSchema.object(.refused, SyncSchema.templateOperation)(record)) + [0x0A])
    }

    /// The ID that a template may have here: a part of a key, and the name of a folder.
    public static func isTemplateID(_ id: String) -> Bool {
        let bytes = id.utf8
        func isPlain(_ byte: UInt8) -> Bool { isDigit(byte) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte | 0x20) }
        guard let first = bytes.first, isPlain(first), bytes.count <= 128 else { return false }
        return bytes.allSatisfy { isPlain($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") }
    }
}

/// `template-library-sync.json` in the settings of the app, where the Electron app has it, too: which change of each template this Mac and a remote last had in common. It says what has changed here since; so a Mac that has
/// never synced with a remote takes its templates, instead of telling it that they were removed.
public struct TemplateSyncRecord: Equatable, Sendable {
    /// `hash`: nil for one that was removed.
    public struct Common: Equatable, Sendable {
        public let hash: String?, revision: Int
        public init(hash: String?, revision: Int) { (self.hash, self.revision) = (hash, revision) }
    }
    /// By the identity of the remote and the ID of the template.
    public var remotes: [String: [String: Common]] = [:]
    /// Another one is only synced with if the user wants that.
    public var lastRemote: String?
    public init() {}

    /// Nil for anything but a whole record of this version.
    public static func read(_ bytes: Data) -> TemplateSyncRecord? {
        guard let json = try? Value(parsing: bytes), let record = try? SyncSchema.object(.refused, SyncSchema.templateSync)(json).record else { return nil }
        var read = TemplateSyncRecord()
        read.lastRemote = record.string("lastRemoteId")
        for (remote, templates) in record["remotes"]?.record?.fields ?? [] {
            var common: [String: Common] = [:]
            for (id, state) in templates.record?.fields ?? [] { if let state = state.record, let revision = state.number("revision") { common[id] = Common(hash: state.string("hash"), revision: Int(revision)) } }
            read.remotes[remote] = common
        }
        return read
    }
    public func encoded() throws -> Data {
        let remotes = self.remotes.map { remote, templates in
            (remote, Value.record(templates.map { id, common in
                (id, Value.record([common.hash.map { ("hash", .string($0)) } ?? ("deleted", .bool(true)), ("revision", .number(Double(common.revision)))]))
            }))
        }
        let record = Value.record([("version", .number(1)), ("remotes", .record(remotes))] + (lastRemote.map { [("lastRemoteId", Value.string($0))] } ?? []))
        return Data(try CanonicalJSON.bytes(SyncSchema.object(.refused, SyncSchema.templateSync)(record)) + [0x0A])
    }
}

extension SyncSchema {
    static let largest = 9_007_199_254_740_991
    private static let isTrue = SyncShape(Says.constant(.bool(true))) { value in
        guard value.bool == true else { throw DocumentError("Invalid input: expected true") }
        return value
    }
    private static let revision = SyncField("revision", SyncShape(Says.only("integer", [("minimum", .number(1))])) { value in
        guard let number = value.number, number >= 1, number <= Double(largest), number == number.rounded() else { throw DocumentError("Invalid input: expected a positive integer") }
        return value
    })
    private static func either(_ one: SyncShape, _ other: SyncShape) -> SyncShape { SyncShape(Says.either([one.says, other.says])) { value in try (try? one(value)) ?? other(value) } }
    private static let templateID = text("the ID of a template", TemplateOperation.isTemplateID)

    static let templateOperation: [SyncField] = [
        SyncField("version", version(TemplateOperation.version)), SyncField("operationId", uuid), SyncField("templateId", templateID), revision,
        SyncField("state", either(object(.refused, [SyncField("hash", digest), SyncField("archive", digest)]), object(.refused, [SyncField("deleted", isTrue)])))]
    static let templateSync: [SyncField] = [
        SyncField("version", version(1)),
        SyncField("remotes", record(keys: "a UUID", isUUID, record(keys: "the ID of a template", TemplateOperation.isTemplateID, either(object(.refused, [SyncField("hash", digest), revision]), object(.refused, [SyncField("deleted", isTrue), revision]))))),
        .optional("lastRemoteId", uuid)]
}
