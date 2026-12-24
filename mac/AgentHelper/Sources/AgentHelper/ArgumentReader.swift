import Foundation
import ImageFlowAgentLink
import ImageFlowBookCore
import MCP
import Synchronization

/// Takes the arguments out of each `tools/call` before the SDK reads the message, and hands them to its handler (see `ToolCallMessage`).
actor ArgumentReader: TransportWrapper {
    typealias Arguments = Result<ImageFlowBookCore.Value, LinkError>
    nonisolated let wrapped: any Transport
    private nonisolated let held = Mutex((count: 0, arguments: [String: Arguments]()))
    private static let key = "imageflow-call"
    /// Calls that the SDK dropped before its handler leave their arguments here: only the latest are kept.
    private static let longest = 64
    private var stream: AsyncThrowingStream<Data, any Swift.Error>?

    init(_ wrapped: any Transport) { self.wrapped = wrapped }

    func receive() async -> AsyncThrowingStream<Data, any Swift.Error> {
        if let stream { return stream }
        let messages = await wrapped.receive()
        // Another call may have come in between.
        if let stream { return stream }
        let (read, source) = AsyncThrowingStream<Data, any Swift.Error>.makeStream()
        stream = read
        Task {
            do {
                for try await message in messages { source.yield(self.keepArguments(of: message)) }
                source.finish()
            } catch { source.finish(throwing: error) }
        }
        return read
    }
    private nonisolated func keepArguments(of message: Data) -> Data {
        guard let call = ToolCallMessage(Array(message)) else { return message }
        let mark = held.withLock { held in
            held.count += 1
            held.arguments[String(held.count)] = call.arguments
            held.arguments[String(held.count - Self.longest)] = nil
            return String(held.count)
        }
        return Data(call.marked(Self.key, mark))
    }

    /// The arguments of a call that the SDK gives to its handler, once.
    nonisolated func arguments(of call: CallTool.Parameters) throws -> ImageFlowBookCore.Value {
        if let mark = call.arguments?[Self.key]?.stringValue, let kept = held.withLock({ $0.arguments.removeValue(forKey: mark) }) { return try kept.get() }
        // One of a batch, which only the protocol of 2025-03-26 has.
        let bytes = try JSONEncoder().encode(call.arguments ?? [:])
        return ImageFlowBookCore.Value(try JSONParser.parse(bytes))
    }
}
