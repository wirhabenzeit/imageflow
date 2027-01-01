import Foundation
import ImageFlowBook

/// How the app is launched:
///   ImageFlow [--user-data DIR] [--settings DIR] [--state DIR] [--copies DIR] [--book PATH]…
/// A release build knows only --user-data and --book: the others are for checks and mac/run.mjs.
/// Each book is opened where it is; whoever wants a copy makes it first (mac/run.mjs).
public struct DocumentLaunch: Equatable, Sendable {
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
    /// Whether --user-data was given.
    public let hasOwnFolder: Bool

    public struct Problem: LocalizedError, Equatable {
        public let errorDescription: String?
    }

    /// `support`: the user's Application Support, where the system says it is.
    public init(_ arguments: [String], isRelease: Bool = false, support: () throws -> URL = Self.applicationSupport) throws {
        func values(_ name: String, onlyForChecks: Bool = false) throws -> [URL] {
            if isRelease && onlyForChecks { return [] }
            return try arguments.indices.filter { arguments[$0] == name }.map { index in
                guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") else { throw Problem(errorDescription: "\(name) needs a path.") }
                return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
            }
        }
        let own = try values("--user-data").last, userData = try own ?? support().appendingPathComponent("ImageFlow", isDirectory: true)
        hasOwnFolder = own != nil
        (self.userData, settings, state, copies, books) = (userData, try values("--settings", onlyForChecks: true).last ?? userData, try values("--state", onlyForChecks: true).last, try values("--copies", onlyForChecks: true).last, try values("--book"))
    }

    /// Throws for a build signed for iCloud's Development environment (docs/development/icloud-sync-test.md) that would work with the user's own folder. It has the ID of the installed
    /// app, so the Finder, the Dock or macOS after a crash can start it without arguments. `iCloud`: the environment in the entitlements of this process, if it has any.
    public func refuseFoldersOfUser(inICloud iCloud: String?, home: String? = Self.home) throws {
        guard iCloud == "Development" else { return }
        let why = "This ImageFlow is signed for testing iCloud. It does not open your own books and settings."
        guard hasOwnFolder else { throw Problem(errorDescription: why + " Start it with a folder of its own: --user-data DIR.") }
        try refuseFoldersOfUser(home: home, why + " Give it another folder than ImageFlow’s own: --user-data DIR.")
    }

    public static func applicationSupport() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }

    /// Throws if anything would be kept in the folder in which the ImageFlow of this user has its settings, templates and state of books. `home`: from the user database, as a check may
    /// have a home folder of its own, whose Application Support is nobody's.
    public func refuseFoldersOfUser(home: String? = Self.home, _ problem: String = "ImageFlow was started as a check (IMAGEFLOW_TEST_CONTROL) with the user’s own folder. Give it another one: --user-data DIR.") throws {
        guard let home else { throw Problem(errorDescription: "The home folder of this user is not known.") }
        let real = BookPlace.canonical(URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("Library/Application Support/ImageFlow", isDirectory: true)).path.lowercased()
        for folder in [userData, settings, state, copies].compactMap({ $0 }).map({ BookPlace.canonical($0).path.lowercased() }) where folder == real || folder.hasPrefix(real + "/") {
            throw Problem(errorDescription: problem)
        }
    }
    public static var home: String? { getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } }

    /// Where the state of the book at `folder` is, which is as `BookPlace.canonical` has it.
    ///
    /// `inPlace`: the locations of the books that are opened where they are, of a folder of state and ImageFlow's folder in Application Support. The app gives them, since there may be state
    /// of an app before this one, which has to be asked for. Disposable copies have none.
    public func locations(for folder: URL, inPlace: (_ books: URL, _ userData: URL) -> BookLocations) -> BookLocations {
        if let copies, folder.path.hasPrefix(BookPlace.canonical(copies).path + "/") { return BookLocations(books: copies.appendingPathComponent("state", isDirectory: true)) }
        return inPlace(state ?? userData.appendingPathComponent("books", isDirectory: true), userData)
    }
}
