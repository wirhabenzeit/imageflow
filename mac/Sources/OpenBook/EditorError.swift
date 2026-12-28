import Foundation

/// Why the app itself cannot answer a request of a page, in words for the user.
public struct EditorError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
