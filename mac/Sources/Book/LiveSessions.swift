import Foundation
import ImageFlowConcurrency
import Synchronization

/// The sessions of this process that hold a book for editing, also those that nobody else holds any more: such a session keeps itself
/// while something is unsaved (`BookSession.keeper`), and its book locked.
final class LiveSessions: Sendable {
    static let shared = LiveSessions()
    private struct Entry { weak var session: BookSession? }
    private let entries = Mutex<[ObjectIdentifier: Entry]>([:])

    func add(_ session: BookSession) {
        entries.withLock { entries in
            entries = entries.filter { $0.value.session != nil }
            entries[ObjectIdentifier(session)] = Entry(session: session)
        }
    }
    func remove(_ session: BookSession) { entries.withLock { $0[ObjectIdentifier(session)] = nil } }
    var all: [BookSession] { entries.withLock { $0.values.compactMap(\.session) } }
}

extension BookSession {
    /// A session that keeps its book open, and why.
    public struct Unsaved: Sendable {
        public let session: BookSession
        public let reason: BookError
    }

    /// Every session that has a book open for editing, or is still ending.
    public static var live: [BookSession] { LiveSessions.shared.all }

    /// The session that has the book at `folder` open for editing. Ask before `open`, or when that throws `alreadyOpen`: a document that let go
    /// of its session with unsaved edits finds them here, and goes on with it. nil also when another process has the book.
    public static func session(at folder: URL) async -> BookSession? {
        guard let identity = try? await offMain({ try FolderIdentity(try BookFiles.realPath(folder.path)) }) else { return nil }
        for session in live where await session.holds(identity) { return session }
        return nil
    }

    /// Closes every book: for quitting. All save at the same time. If some cannot, or not within `limit` seconds, they are returned and no book is
    /// closed; all go on as before. The app asks the user, and then calls this again or `abandonAll`. Empty when all are closed. It takes at
    /// most twice `limit`. Books that are opened meanwhile are not included.
    ///
    /// Except when a book breaks on the disk, or its disk goes, while others still save: that is found out last. It is returned and goes on, but
    /// the others are closed by then.
    public static func closeAll(within limit: TimeInterval = 10) async -> [Unsaved] {
        let sessions = live
        var unsaved: [Unsaved] = []
        // Not those that somebody else has prepared, who also sees to them.
        var prepared: [ObjectIdentifier: BookSession] = [:]
        await withTaskGroup(of: (BookSession, BookError?, Bool).self) { group in
            for session in sessions {
                group.addTask {
                    let was = await session.isPrepared
                    return (session, await session.prepareToClose(within: limit), was)
                }
            }
            for await (session, problem, was) in group {
                if let problem { unsaved.append(Unsaved(session: session, reason: problem)) } else if !was { prepared[ObjectIdentifier(session)] = session }
            }
        }
        guard unsaved.isEmpty else {
            for session in prepared.values { await session.resume() }
            return unsaved
        }
        unsaved = await withTaskGroup(of: Unsaved?.self) { group in
            for session in sessions {
                group.addTask {
                    guard case .notSaved(let reason) = await session.finish(within: limit) else { return nil }
                    return Unsaved(session: session, reason: reason)
                }
            }
            var left: [Unsaved] = []
            for await one in group { if let one { left.append(one) } }
            return left
        }
        for one in unsaved { await prepared[ObjectIdentifier(one.session)]?.resume() }
        return unsaved
    }

    /// Closes every book without saving, and waits at most `limit` seconds for saves that have begun: when the user quits all the same.
    public static func abandonAll(within limit: TimeInterval = 10) async {
        await withTaskGroup(of: Void.self) { group in
            for session in live { group.addTask { await session.abandon(within: limit) } }
        }
    }
}
