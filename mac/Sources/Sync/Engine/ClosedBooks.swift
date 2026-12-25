import Foundation
import ImageFlowBook

/// Syncs books that are not open: one whose window closed before its last version was sent, or that was changed without a window (desktop/sync-closed.ts).
///
/// There is no second way to a book's files: each is opened as a `BookSession` like any other, with its lock, and synced by a `SyncEngine`. So a book that is open anywhere is left to
/// whoever has it. One book at a time, and each for a limited time; what is left then goes on with the next sync, here or when the book is opened.
///
/// **The app calls `stop` before it opens a book**, which then finds the lock free, and `release` once the window has closed or the book could not be opened. In between no sync of it begins here.
public actor ClosedBookSyncs {
    /// A book that was opened to sync it.
    public struct Opened: Sendable {
        public let session: BookSession, engine: SyncEngine
        public init(session: BookSession, engine: SyncEngine) { (self.session, self.engine) = (session, engine) }
    }
    public enum State: Sendable {
        case waiting, syncing
        /// Conflicts, for one, wait here until the user opens the book. `off` for one that does not sync on this Mac.
        case ended(SyncOutcome)
        case failed(any Error)
    }
    public enum Failure: Error, LocalizedError {
        case tookTooLong
        public var errorDescription: String? { "The book was not sent in time. Its sync goes on when it is opened." }
    }

    /// Keeps a book from being synced here until it is given back to `release`.
    public struct Reservation: Sendable {
        fileprivate let key: String, id = UUID()
    }

    private let open: @Sendable (URL) async throws -> Opened, limit: Duration, changed: @Sendable (URL, State?) -> Void
    private let turns = Turns()
    private var tasks: [String: (id: UUID, task: Task<Void, Never>)] = [:], states: [String: State] = [:]
    private var reserved: [String: Set<UUID>] = [:]
    private var isShut = false

    /// `open` opens a book for editing, with the rules, the pictures and the remote that it has with a window. `limit` is for one book, its originals included.
    /// `changed` is told each new `state(of:)`, one after the other, with the folder that `sync` or `stop` was given.
    public init(limit: Duration = .seconds(600), changed: @escaping @Sendable (URL, State?) -> Void = { _, _ in }, open: @escaping @Sendable (URL) async throws -> Opened) {
        (self.limit, self.changed, self.open) = (limit, changed, open)
    }
    private func set(_ state: State?, _ key: String, _ folder: URL) {
        states[key] = state
        changed(folder, state)
    }

    /// The folder itself, which keeps it when it gets another name or place. The path for one that is not there.
    private static func key(_ folder: URL) -> String {
        var info = stat()
        guard stat(folder.path, &info) == 0 else { return folder.resolvingSymlinksInPath().standardizedFileURL.path }
        return "\(info.st_dev) \(info.st_ino) \(info.st_birthtimespec.tv_sec) \(info.st_birthtimespec.tv_nsec)"
    }

    /// Syncs a book when its turn comes. Nothing happens for one that waits or syncs already, does not sync on this Mac, or is open or reserved.
    public func sync(_ folder: URL) {
        let key = Self.key(folder), id = UUID()
        guard !isShut, tasks[key] == nil, reserved[key] == nil else { return }
        set(.waiting, key, folder)
        tasks[key] = (id, Task {
            let end = await self.run(folder, key)
            guard self.tasks[key]?.id == id else { return }
            self.tasks[key] = nil
            self.set(end, key, folder)
        })
    }
    /// What a book's sync is doing, or what came of the last one; nil when there is nothing to say.
    public func state(of folder: URL) -> State? { states[Self.key(folder)] }
    /// Returns when no sync of this book is waiting or running.
    public func finished(_ folder: URL) async { await tasks[Self.key(folder)]?.task.value }

    /// Ends the sync of a book, forgets what came of it, and returns when the book is let go of. A commit that is just being sent is waited for. No other begins until `release`; when
    /// this was called several times for a book, each has to be released. Without `forgetting` it is still known what came of a sync that had ended.
    public func stop(_ folder: URL, forgetting: Bool = true) async -> Reservation {
        let key = Self.key(folder), running = tasks[key]?.task, reservation = Reservation(key: key)
        reserved[key, default: []].insert(reservation.id)
        running?.cancel()
        await running?.value
        if forgetting { set(nil, key, folder) }
        return reservation
    }
    /// The app does not have the book any more. It may call `sync` next.
    public func release(_ reservation: Reservation) {
        reserved[reservation.key]?.remove(reservation.id)
        if reserved[reservation.key]?.isEmpty == true { reserved[reservation.key] = nil }
    }
    /// Ends those that wait or run, as when the remote is another one now, and returns when their books are let go of. Others may begin.
    public func stopAll() async {
        let running = tasks.values.map(\.task)
        for task in running { task.cancel() }
        for task in running { await task.value }
    }
    /// When the app quits: ends them all, and none begins after. A commit that is being sent is waited for, so whoever quits waits for this only so long.
    public func shutDown() async {
        isShut = true
        await stopAll()
    }

    private func run(_ folder: URL, _ key: String) async -> State? {
        do {
            try await turns.wait(for: "")
            defer { turns.end("") }
            try Task.checkCancellation()
            set(.syncing, key, folder)
            // Opening and closing are not cut short by `stop`: a session gives its lock back only when it has come to its end.
            let opened = try await Task { [open] in try await open(folder) }.value
            let outcome: Result<SyncOutcome, any Error>
            do {
                try Task.checkCancellation()
                outcome = .success(try await bounded { try await opened.engine.sync() })
            } catch { outcome = .failure(error) }
            // Nobody has edited it here, so nothing is lost when it cannot be closed in the usual way.
            await Task { if await opened.session.close() != .closed { await opened.session.abandon() } }.value
            let ended = try outcome.get()
            return Task.isCancelled ? nil : .ended(ended)
        } catch {
            // Whoever has it open syncs it.
            if Task.isCancelled || error as? BookError == .alreadyOpen { return nil }
            return .failed(error)
        }
    }
    /// A sync that is cancelled comes to an end by itself, and is waited for.
    private func bounded(_ sync: @escaping @Sendable () async throws -> SyncOutcome) async throws -> SyncOutcome {
        let limit = limit, task = Task { try await sync() }
        let isLate = Late(), alarm = Task {
            try await Task.sleep(for: limit)
            isLate.set()
            task.cancel()
        }
        defer { alarm.cancel() }
        do {
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch is CancellationError where isLate.isSet { throw Failure.tookTooLong }
    }
    private final class Late: @unchecked Sendable {
        private let lock = NSLock()
        private var held = false
        var isSet: Bool { lock.withLock { held } }
        func set() { lock.withLock { held = true } }
    }
}
