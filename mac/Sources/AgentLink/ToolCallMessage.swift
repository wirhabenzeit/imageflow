import ImageFlowBookCore

/// An agent's `tools/call` as it came over stdio, with its arguments read by the document core. The MCP SDK would read them into dictionaries, which lose the
/// order of keys and join keys that differ only in how a character is composed, and it has no answer to a call that Foundation's JSON cannot read.
public struct ToolCallMessage: Sendable {
    /// As the agent wrote them, or why they are not given to the app.
    public let arguments: Result<Value, LinkError>
    private let members: [String: ArraySlice<UInt8>], parameters: [String: ArraySlice<UInt8>]

    /// nil for any other message, and for one that the SDK is to refuse.
    public init?(_ message: [UInt8], limits: AgentLimits = AgentLimits()) {
        guard let members = MessageMembers(message[...]), members.text("method") == "tools/call", members.values["id"] != nil,
              let parameters = members.values["params"].flatMap(MessageMembers.init) else { return nil }
        let written = parameters.values["arguments"]
        if message.count > limits.requestBytes {
            arguments = .failure(LinkError("PAYLOAD_TOO_LARGE", "The call exceeds 1 MiB. Send fewer changes at once."))
        } else if let written {
            guard written.first == UInt8(ascii: "{") else { return nil }
            do { arguments = .success(Value(try JSONParser.parse(Array(written)))) } catch {
                guard let problem = (error as? JSONError).flatMap(LinkRequest.unreadable) else { return nil }
                arguments = .failure(problem)
            }
        } else { arguments = .success(.record(Record())) }
        (self.members, self.parameters) = (members.values, parameters.values)
    }

    /// The same message with a mark in place of its arguments.
    public func marked(_ key: String, _ mark: String) -> [UInt8] {
        var parameters = parameters, members = members
        parameters["arguments"] = LinkText.bytes([(key, LinkText.text(mark))])[...]
        members["params"] = Self.object(parameters)[...]
        return Self.object(members)
    }
    private static func object(_ members: [String: ArraySlice<UInt8>]) -> [UInt8] {
        var bytes = [UInt8(ascii: "{")]
        for (key, value) in members {
            if bytes.count > 1 { bytes.append(UInt8(ascii: ",")) }
            bytes += JSONText.compact(LinkText.text(key))
            bytes.append(UInt8(ascii: ":"))
            bytes += value
        }
        bytes.append(UInt8(ascii: "}"))
        return bytes
    }
}
