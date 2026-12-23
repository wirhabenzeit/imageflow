import Foundation

/// How the app is launched with the Swift book session:
///   ImageFlow --swift-document --state DIR [--book PATH]…
/// Each book is opened where it is; whoever wants a copy makes it first (mac/run.mjs).
public struct DocumentLaunch: Equatable, Sendable {
    public static let flag = "--swift-document"

    /// Where the state of books is kept, one folder for each `bookId`. There is no default: a trial must not end up beside the real state unasked.
    public let state: URL
    public let books: [URL]

    public struct Problem: LocalizedError, Equatable {
        public let errorDescription: String?
    }

    /// nil without the flag.
    public init?(_ arguments: [String]) throws {
        guard arguments.contains(Self.flag) else { return nil }
        func values(_ name: String) throws -> [URL] {
            try arguments.indices.filter { arguments[$0] == name }.map { index in
                guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") else { throw Problem(errorDescription: "\(name) needs a path.") }
                return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
            }
        }
        guard let state = try values("--state").last else { throw Problem(errorDescription: "\(Self.flag) needs --state DIR, where the state of books is kept.") }
        (self.state, books) = (state, try values("--book"))
    }
}
