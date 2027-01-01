import Foundation
#if os(macOS)
import Security
#endif

/// A file or folder outside the book that the user chose: bookmark data, which follows it when it is renamed or moved on its volume, and the path it had last.
///
/// The only place in the app that makes and resolves bookmarks and that starts and stops access to what a sandbox keeps from it. Without a sandbox bookmarks have no security scope, and there is
/// nothing to start: whether there is one is asked of the process, so that the same build works in either.
public struct FileBookmark: Equatable, Sendable {
    /// nil where none could be made, as of a file on a disk that is away: the path is then all that is known.
    public let data: Data?
    public let path: String

    public init(data: Data?, path: String) { (self.data, self.path) = (data, path) }
    /// Of what the user chose in a panel or a drop.
    public init(_ url: URL, readOnly: Bool = true) { self.init(url, readOnly: readOnly, .ofProcess) }
    init(_ url: URL, readOnly: Bool, _ scope: SecurityScope) {
        let access = scope.isNeeded && scope.start(url)
        defer { if access { scope.stop(url) } }
        self.init(data: try? url.bookmarkData(options: scope.isNeeded ? SecurityScope.making(readOnly) : [], includingResourceValuesForKeys: nil, relativeTo: nil), path: url.path)
    }

    public struct Resolved: Equatable, Sendable {
        public let url: URL
        /// Another file is at the path now, or this one has another path: a new bookmark is due, or the next move is not followed.
        public let isStale: Bool
    }
    /// Where it is now; nil if it is nowhere, on a disk that is not connected, or thrown away. What is at the old path counts first, also when it is another file: programs save by putting a new file in
    /// the place of the old one. Never asks the user for a disk or a password. Blocks.
    public func resolve() -> Resolved? { resolve(.ofProcess) }
    func resolve(_ scope: SecurityScope) -> Resolved? {
        var isStale = false
        guard let data, let url = try? URL(resolvingBookmarkData: data, options: scope.isNeeded ? SecurityScope.resolving : SecurityScope.quiet, relativeTo: nil, bookmarkDataIsStale: &isStale),
              !url.pathComponents.contains(where: { [".Trash", ".Trashes"].contains($0) }) else { return nil }
        return Resolved(url: url, isStale: isStale || !url.path.utf8.elementsEqual(path.utf8))
    }

    /// Runs `body` with the file at hand; nil if it does not resolve.
    public func access<T>(_ body: (URL) throws -> T) rethrows -> T? { try access(.ofProcess, body) }
    func access<T>(_ scope: SecurityScope, _ body: (URL) throws -> T) rethrows -> T? {
        guard let access = open(scope) else { return nil }
        return try withExtendedLifetime(access) { try body(access.url) }
    }
    /// Access for as long as the token lives: a folder that is watched, an export that reads many files. nil if it does not resolve.
    public func open() -> FileAccess? { open(.ofProcess) }
    func open(_ scope: SecurityScope) -> FileAccess? { resolve(scope).map { FileAccess($0, scope) } }
}

/// Holds the access to a file outside the book, or to the folder of a book, until it is let go of.
public final class FileAccess: Sendable {
    public let url: URL
    public let isStale: Bool
    private let scope: SecurityScope?
    /// Of a file or folder that the system has just handed to the app: what the user picked, or opened from Files or iCloud Drive. It has to be that very URL. One that is made of its path has no scope.
    public convenience init(_ url: URL) { self.init(url, .ofProcess) }
    convenience init(_ url: URL, _ scope: SecurityScope) { self.init(FileBookmark.Resolved(url: url, isStale: false), scope) }
    init(_ found: FileBookmark.Resolved, _ scope: SecurityScope) {
        (url, isStale) = (found.url, found.isStale)
        self.scope = scope.isNeeded && scope.start(found.url) ? scope : nil
    }
    deinit { scope?.stop(url) }
}

/// What a sandbox asks for before a file outside is read.
struct SecurityScope: Sendable {
    let isNeeded: Bool
    var start: @Sendable (URL) -> Bool = { $0.startAccessingSecurityScopedResource() }
    var stop: @Sendable (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }

    static let ofProcess = SecurityScope(isNeeded: isSandboxed)
    #if os(macOS)
    private static let isSandboxed: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil) as? Bool == true
    }()
    static func making(_ readOnly: Bool) -> URL.BookmarkCreationOptions { readOnly ? [.withSecurityScope, .securityScopeAllowOnlyReadAccess] : .withSecurityScope }
    static let quiet: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting], resolving: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting, .withSecurityScope]
    #else
    // Every app there is in one, and a bookmark of what the user picked has its scope without being asked for it. What is to be passed exactly is for the iPad app (#816).
    private static let isSandboxed = true
    static func making(_ readOnly: Bool) -> URL.BookmarkCreationOptions { [] }
    static let quiet: URL.BookmarkResolutionOptions = [.withoutUI], resolving: URL.BookmarkResolutionOptions = [.withoutUI]
    #endif
}
