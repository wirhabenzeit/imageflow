import ImageFlowBookCore

/// What a helper sends the app, one JSON object per line: `hello`, `call` and `cancel` as src/mcp-contract.ts has them. Bridges of the Electron app speak the same.
enum LinkRequest {
    case hello(token: String, name: String)
    case call(id: String, name: String, arguments: JSON?)
    case cancel(id: String)
    /// A call whose arguments the document core's JSON does not hold.
    case refused(id: String, LinkError)

    static let invalidJSON = LinkError("INVALID_MESSAGE", "The ImageFlow connection received invalid JSON.")
    static let invalid = LinkError("INVALID_MESSAGE", "The ImageFlow connection received an invalid request.")

    init(_ line: [UInt8]) throws {
        let json: JSON
        do { json = try JSONParser.parse(line) } catch let error as JSONError {
            guard let problem = Self.unreadable(error) else { throw Self.invalidJSON }
            guard let members = MessageMembers(line[...]), members.text("type") == "call", let id = members.text("id"), Self.isID(id) else { throw Self.invalid }
            self = .refused(id: id, problem)
            return
        }
        guard let object = json.object, let type = object.string("type") else { throw Self.invalid }
        func has(_ required: [String], _ optional: [String] = []) -> Bool {
            required.allSatisfy(object.has) && object.keys.allSatisfy { ($0 == "type" || required.contains($0) || optional.contains($0)) }
        }
        switch type {
        case "hello":
            guard has(["token", "name"]), let token = object.string("token"), let name = object.string("name").map(Self.trimmed), (1...120).contains(name.utf16.count) else { throw Self.invalid }
            self = .hello(token: token, name: name)
        case "call":
            guard has(["id", "name"], ["args"]), let id = object.string("id"), Self.isID(id), let name = object.string("name") else { throw Self.invalid }
            self = .call(id: id, name: name, arguments: object["args"])
        case "cancel":
            guard has(["id"]), let id = object.string("id"), Self.isID(id) else { throw Self.invalid }
            self = .cancel(id: id)
        default: throw Self.invalid
        }
    }
    private static func isID(_ id: String) -> Bool { (1...64).contains(id.utf16.count) }
    private static func trimmed(_ name: String) -> String {
        let scalars = name.unicodeScalars.drop { $0.properties.isWhitespace }
        let end = scalars.lastIndex { !$0.properties.isWhitespace }
        return end.map { String(scalars[...$0]) } ?? ""
    }

    /// Valid JSON that the core does not read, in words for the agent that sent it. nil for what is no JSON.
    static func unreadable(_ error: JSONError) -> LinkError? {
        switch error.reason {
        case .halfCharacter:
            return LinkError("INVALID_TOOL_ARGUMENTS", "A text in the arguments holds half a character: an escape from \\ud800 to \\udfff without its other half. Send whole characters.")
        case .tooDeep: return LinkError("INVALID_TOOL_ARGUMENTS", "The arguments are nested too deeply. No ImageFlow tool takes more than a few levels.")
        case .invalid: return nil
        }
    }
}

extension Record {
    /// Of keys that differ.
    init(_ fields: [(String, Value)]) {
        self.init()
        for (key, value) in fields { set(ExactString(key), value) }
    }
}

enum LinkText {
    static func bytes(_ fields: [(String, Value)]) -> [UInt8] { JSONText.compact(.record(Record(fields))) }
    static func text(_ text: String) -> Value { .text(ExactString(text)) }
    static func error(_ error: LinkError) -> Value { .record(Record([("code", text(error.code)), ("message", text(error.message))])) }

    static let ready = bytes([("type", text("ready"))])
    static func result(_ id: String, _ result: Value) -> [UInt8] { bytes([("type", text("result")), ("id", text(id)), ("result", result)]) }
    static func failure(_ id: String?, _ problem: LinkError) -> [UInt8] {
        let named: [(String, Value)] = id.map { [("id", text($0))] } ?? []
        return bytes([("type", text("error"))] + named + [("error", error(problem))])
    }
}

/// The members of a JSON object as the bytes they are written in, without reading what is inside them. For a message that cannot be read, or is too long to
/// be: whom to answer. It does not call itself, whatever the nesting, and checks no more than it needs to find its way.
public struct MessageMembers {
    public private(set) var values: [String: ArraySlice<UInt8>] = [:]

    public init?(_ bytes: ArraySlice<UInt8>) {
        var at = bytes.startIndex
        func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D }
        func skipSpace() { while at < bytes.endIndex, isSpace(bytes[at]) { at += 1 } }
        func take(_ character: Unicode.Scalar) -> Bool {
            guard at < bytes.endIndex, bytes[at] == UInt8(ascii: character) else { return false }
            at += 1
            return true
        }
        func skipText() -> Bool {
            guard take("\"") else { return false }
            while at < bytes.endIndex {
                if bytes[at] == UInt8(ascii: "\"") { at += 1; return true }
                at += bytes[at] == UInt8(ascii: "\\") ? 2 : 1
            }
            return false
        }
        func skipValue() -> Bool {
            var depth = 0
            repeat {
                guard at < bytes.endIndex else { return false }
                switch bytes[at] {
                case UInt8(ascii: "\""): guard skipText() else { return false }
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1; at += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    guard depth > 0 else { return false }
                    depth -= 1; at += 1
                case UInt8(ascii: ","), UInt8(ascii: ":"):
                    guard depth > 0 else { return false }
                    at += 1
                case 0x20, 0x09, 0x0A, 0x0D: at += 1
                default:
                    // A number or a word.
                    while at < bytes.endIndex, !isSpace(bytes[at]) {
                        let byte = bytes[at]
                        if byte == UInt8(ascii: ",") || byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") || byte == UInt8(ascii: ":") || byte == UInt8(ascii: "\"") { break }
                        at += 1
                    }
                }
            } while depth > 0
            return true
        }
        skipSpace()
        guard take("{") else { return nil }
        skipSpace()
        if take("}") { return }
        repeat {
            skipSpace()
            let start = at
            guard skipText(), let key = Self.text(bytes[start..<at]) else { return nil }
            skipSpace()
            guard take(":") else { return nil }
            skipSpace()
            let value = at
            guard skipValue(), at <= bytes.endIndex else { return nil }
            values[key] = bytes[value..<at]
            skipSpace()
        } while take(",")
        guard take("}") else { return nil }
    }

    /// The member if it is a text.
    public func text(_ key: String) -> String? { values[key].flatMap(Self.text) }
    private static func text(_ bytes: ArraySlice<UInt8>) -> String? {
        guard bytes.first == UInt8(ascii: "\"") else { return nil }
        return try? JSONParser.parse(Array(bytes), replacingHalfCharacters: true).string
    }
}
