import Foundation

/// The time that syncs are scheduled by. A test has its own.
public struct SyncClock: Sendable {
    /// Seconds from any moment on. They go on while the Mac sleeps.
    public var now: @Sendable () -> TimeInterval
    public var date: @Sendable () -> Date
    /// Returns once `now` is this, or throws when the task is cancelled.
    public var sleep: @Sendable (_ until: TimeInterval) async throws -> Void
    public init(now: @escaping @Sendable () -> TimeInterval, date: @escaping @Sendable () -> Date, sleep: @escaping @Sendable (_ until: TimeInterval) async throws -> Void) {
        (self.now, self.date, self.sleep) = (now, date, sleep)
    }
    public static let system: SyncClock = {
        let start = ContinuousClock.now
        return SyncClock(now: { (ContinuousClock.now - start) / .seconds(1) }, date: { Date() }, sleep: { try await Task.sleep(until: start + .seconds($0), clock: .continuous) })
    }()
}

/// When books are synced (`autoSyncTiming` of desktop/sync-auto.ts), in seconds.
public struct SyncTiming: Sendable {
    /// How long a book rests after a save before it is sent, and how long that is put off at most while saves follow each other.
    public var idle: TimeInterval = 8, longestIdle: TimeInterval = 60
    /// The same after an agent has changed it: nobody goes on typing.
    public var agent: TimeInterval = 1.5
    /// Several notifications of the remote within this time are one.
    public var notified: TimeInterval = 1
    /// How long after a sync the remote is looked at again by itself, for the book in front and for the others.
    public var activePoll: TimeInterval = 15, poll: TimeInterval = 60
    /// A book that comes to the front this soon after a sync is not synced again.
    public var activeAgain: TimeInterval = 5
    /// How long a full remote is left alone, unless the book is saved or comes to the front.
    public var full: TimeInterval = 15 * 60
    /// What the last push of a book that closes, and the end of the app, may take.
    public var closing: TimeInterval = 5, quitting: TimeInterval = 5
    /// How long a version of another Mac waits for what the user has open, before the sync ends without it.
    public var heldBack: TimeInterval = 10
    /// How soon after a download of originals the ones are looked for again that had not arrived.
    public var originals: TimeInterval = 5 * 60
    /// How long to wait after so many failures in a row.
    public var backOff: @Sendable (_ failures: Int) -> TimeInterval = { min(15 * 60, 30 * pow(2, Double(max(0, $0 - 1)))) }
    public init() {}
}

/// When one open book is to be synced next: what has happened goes in, and `next` comes out. It has no timer and starts nothing.
///
/// Whatever comes together is one sync. What comes while one runs leads to one more after it, as that may have looked before.
struct SyncPlan {
    struct Next: Equatable {
        let at: TimeInterval
        /// Only a save asks for it: nothing is asked of the remote if the book is still what was synced last, as after a save by a pull.
        let isForSave: Bool
    }
    private let timing: SyncTiming

    var isActive = false, isOnline = true
    /// There is nothing to do for the user or this book just now that would be worth looking more often for.
    var isSlow = false
    /// Whether anything happens that the user has not asked for.
    var isAutomatic = true
    private(set) var isStopped = false
    private var isWanted = false, isAsked = false
    private var saves: (first: TimeInterval, last: TimeInterval, isAgent: Bool)?
    private var notifiedAt: TimeInterval?
    private var syncedAt: TimeInterval?
    private var failures = 0, waitsUntil: TimeInterval?, isFull = false
    private var originalsFailures = 0, originalsAt: TimeInterval?, haveOriginalsNoRoom = false

    init(_ timing: SyncTiming) { self.timing = timing }

    /// The last sync went well, or none ended yet.
    var isWell: Bool { !isStopped && isOnline && failures == 0 && !isFull }
    /// The save that waits to be sent.
    var lastSave: TimeInterval? { saves?.last }
    /// Until when nothing is tried, after a failure.
    var retriesAt: TimeInterval? { isStopped || !isAutomatic ? nil : waitsUntil }

    // MARK: What happens

    mutating func opened() { isWanted = true }
    mutating func saved(_ now: TimeInterval) {
        saves = (saves?.first ?? now, now, false)
        if isFull { (isFull, waitsUntil) = (false, nil) }
    }
    mutating func agentFinished(_ now: TimeInterval) { saves = (saves?.first ?? now, now, true) }
    mutating func becameActive(_ now: TimeInterval) {
        isActive = true
        if isFull { (isFull, waitsUntil) = (false, nil) }
        if syncedAt.map({ now - $0 >= timing.activeAgain }) ?? true { isWanted = true }
    }
    mutating func remoteChanged(_ now: TimeInterval) { notifiedAt = notifiedAt ?? now + timing.notified }
    /// The Mac woke, or has another network: what failed may go now.
    mutating func resumed() {
        (failures, waitsUntil, isFull, originalsFailures, originalsAt) = (0, nil, false, 0, nil)
        isWanted = true
    }
    /// The user wants it: also when it was stopped, or there seems to be no network.
    mutating func asked() {
        resumed()
        (isStopped, isAsked, haveOriginalsNoRoom) = (false, true, false)
    }
    /// A sync has just been done otherwise.
    mutating func wasDone() { (isWanted, isAsked) = (false, false) }
    /// Nothing more until the user asks.
    mutating func stop() { (isStopped, isWanted, isAsked, saves, notifiedAt, waitsUntil, originalsAt) = (true, false, false, nil, nil, nil, nil) }
    /// A sync that was cancelled for something else is made up for.
    mutating func wasCutOff() { isWanted = true }

    // MARK: What comes of it

    /// nil while there is nothing to wait for.
    var next: Next? {
        guard !isStopped, isOnline || isAsked, isAutomatic || isAsked else { return nil }
        // A save that waits for the book to rest puts off the poll, too, which would send each few words.
        let poll = saves == nil ? syncedAt.map { $0 + (isActive && !isSlow ? timing.activePoll : timing.poll) } : nil
        let look = [isWanted ? -TimeInterval.infinity : nil, notifiedAt, originalsAt, poll].compactMap { $0 }.min()
        let save = saves.map { $0.isAgent ? $0.last + timing.agent : min($0.last + timing.idle, $0.first + timing.longestIdle) }
        guard let first = [look, save].compactMap({ $0 }).min() else { return nil }
        let at = max(first, waitsUntil ?? first)
        return Next(at: at, isForSave: look.map { $0 > at } ?? true)
    }

    mutating func began(_ next: Next, _ now: TimeInterval) {
        saves = nil
        if next.isForSave { return }
        (isWanted, isAsked, notifiedAt) = (false, false, nil)
        if let at = originalsAt, at <= now { originalsAt = nil }
    }
    mutating func succeeded(_ now: TimeInterval) { (failures, waitsUntil, isFull, syncedAt) = (0, nil, false, now) }
    mutating func failed(_ now: TimeInterval, retryAfter: TimeInterval? = nil) {
        failures += 1
        (syncedAt, isWanted, waitsUntil) = (now, true, now + max(timing.backOff(failures), retryAfter ?? 0))
    }
    /// The remote has no room. No failure that waiting would end.
    mutating func hasNoRoom(_ now: TimeInterval) { (failures, isFull, syncedAt, waitsUntil) = (0, true, now, now + timing.full) }

    /// Whether the originals may be moved after this sync, or wait for something.
    var mayMoveOriginals: Bool { !haveOriginalsNoRoom && originalsAt == nil }
    mutating func originalsMoved() { (originalsFailures, originalsAt) = (0, nil) }
    /// Those without room wait until the user asks, or opens the book again.
    mutating func originalsFailed(_ now: TimeInterval, isFull: Bool, retryAfter: TimeInterval? = nil) {
        if isFull { haveOriginalsNoRoom = true; return }
        originalsFailures += 1
        originalsAt = now + max(timing.backOff(originalsFailures), retryAfter ?? 0)
    }
}
