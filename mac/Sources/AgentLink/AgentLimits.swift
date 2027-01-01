import Foundation
import ImageFlowAgents

/// What a connection between an agent's helper and the app may take. Others are for tests.
public struct AgentLimits: Sendable {
    public var requestBytes = 1 << 20
    public var responseBytes = 8 << 20
    /// Before a client has shown the token. A greeting is a token and a name of at most 120 characters.
    public var greetingBytes = 4096
    public var clients = 8
    public var callsPerClient = AgentContract.callsPerClient
    /// Calls of all clients that have not ended, also cancelled ones: those keep their place until their work has stopped.
    public var runningCalls = 32
    public var handshake: TimeInterval = 5
    /// Longer than a stalled render and the check that gives it up, so that a stalled check answers with its own finding.
    public var call: TimeInterval = 180
    /// How long the other end may take nothing of what is written to it.
    public var stall: TimeInterval = 30
    public init() {}
}

/// Why a call, or the connection itself, failed, in the words agents get. Codes are SCREAMING_SNAKE (docs/mcp.md, Errors).
public struct LinkError: Error, Equatable, LocalizedError, Sendable {
    public let code: String
    public let message: String
    public init(_ code: String, _ message: String) { (self.code, self.message) = (code, message) }
    public var errorDescription: String? { message }

    static let cancelled = LinkError("CANCELLED", "The ImageFlow request was cancelled.")
    static let timedOut = LinkError("REQUEST_TIMEOUT", "The ImageFlow request timed out.")
    static let closed = LinkError("CONNECTION_CLOSED", "The ImageFlow connection closed.")
    static let tooLarge = LinkError("PAYLOAD_TOO_LARGE", "The ImageFlow message exceeds the connection payload limit. Request fewer results or a smaller image.")
}
