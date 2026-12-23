import Foundation
import ImageFlowBook

/// How the app is launched with the Swift book session:
///   ImageFlow --swift-document --user-data DIR [--state DIR] [--copies DIR] [--book PATH]…
/// Each book is opened where it is; whoever wants a copy makes it first (mac/run.mjs).
public struct DocumentLaunch: Equatable, Sendable {
    public static let flag = "--swift-document"

    /// ImageFlow's folder in Application Support, for the books that are opened in place: their state, and what 1.0 keeps of them, by which a book that is open there
    /// is refused. There is no default: a trial must not end up in the real one unasked.
    public let userData: URL
    /// Keeps the state of those books here instead, for checks.
    public let state: URL?
    /// The books in this folder are disposable copies. Their state is in it, too, and nothing of 1.0 is looked at.
    public let copies: URL?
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
        guard let userData = try values("--user-data").last else { throw Problem(errorDescription: "\(Self.flag) needs --user-data DIR, ImageFlow’s folder in Application Support.") }
        (self.userData, state, copies, books) = (userData, try values("--state").last, try values("--copies").last, try values("--book"))
    }

    /// `folder` is as `BookPlace.canonical` has it.
    public func locations(for folder: URL) -> BookLocations {
        if let copies, folder.path.hasPrefix(BookPlace.canonical(copies).path + "/") { return BookLocations(books: copies.appendingPathComponent("state", isDirectory: true)) }
        func place(_ name: String) -> URL { userData.appendingPathComponent(name, isDirectory: true) }
        return BookLocations(books: state ?? place("books"), electronState: place("persistence"), electronApprovals: place("source-access"), electronSources: place("source-cache/books"))
    }
}
