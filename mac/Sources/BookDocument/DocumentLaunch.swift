import Foundation
import ImageFlowBook

/// How the app is launched:
///   ImageFlow [--user-data DIR] [--settings DIR] [--state DIR] [--copies DIR] [--book PATH]…
/// Each book is opened where it is; whoever wants a copy makes it first (mac/run.mjs).
public struct DocumentLaunch: Equatable, Sendable {
    /// The app as it was before it owned its books: one window, whose book the document service has.
    public static let serviceFlag = "--document-service"
    /// Flags without a value. `--swift-document` asked for what is the default now.
    public static let flags: Set<String> = [serviceFlag, "--swift-document"]

    /// ImageFlow's folder in Application Support, for the books that are opened in place: their state, and what 1.0 keeps of them, by which a book that is open there
    /// is refused.
    public let userData: URL
    /// The app's own settings, and what goes with them (the agents' connection, unfinished downloads). The same folder, unless a run is to leave the user's settings alone but
    /// still see which books 1.0 has open (mac/run.mjs).
    public let settings: URL
    /// Keeps the state of those books here instead, for checks.
    public let state: URL?
    /// The books in this folder are disposable copies. Their state is in it, too, and nothing of 1.0 is looked at.
    public let copies: URL?
    public let books: [URL]

    public struct Problem: LocalizedError, Equatable {
        public let errorDescription: String?
    }

    /// nil for the app with the document service.
    /// `support`: the user's Application Support, where the system says it is.
    public init?(_ arguments: [String], support: () throws -> URL = Self.applicationSupport) throws {
        guard !arguments.contains(Self.serviceFlag) else { return nil }
        func values(_ name: String) throws -> [URL] {
            try arguments.indices.filter { arguments[$0] == name }.map { index in
                guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") else { throw Problem(errorDescription: "\(name) needs a path.") }
                return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
            }
        }
        let userData = try values("--user-data").last ?? support().appendingPathComponent("ImageFlow", isDirectory: true)
        (self.userData, settings, state, copies, books) = (userData, try values("--settings").last ?? userData, try values("--state").last, try values("--copies").last, try values("--book"))
    }

    public static func applicationSupport() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }

    /// `folder` is as `BookPlace.canonical` has it.
    public func locations(for folder: URL) -> BookLocations {
        if let copies, folder.path.hasPrefix(BookPlace.canonical(copies).path + "/") { return BookLocations(books: copies.appendingPathComponent("state", isDirectory: true)) }
        func place(_ name: String) -> URL { userData.appendingPathComponent(name, isDirectory: true) }
        return BookLocations(books: state ?? place("books"), electronState: place("persistence"), electronApprovals: place("source-access"), electronSources: place("source-cache/books"))
    }
}
