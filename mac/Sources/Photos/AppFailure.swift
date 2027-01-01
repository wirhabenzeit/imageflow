/// Why something failed, for the user.
public struct AppFailure: Error, Equatable, Sendable {
    public let message: String
    /// `<domain>:<code>` of the error behind it where it has one (Apple Photos), and the network error an iCloud download failed with.
    public var code: String? = nil
    public var underlying: String? = nil

    public init(message: String, code: String? = nil, underlying: String? = nil) {
        self.message = message
        self.code = code
        self.underlying = underlying
    }
}
