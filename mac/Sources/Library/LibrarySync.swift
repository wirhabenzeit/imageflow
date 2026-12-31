import Foundation
import ImageFlowBookCore
import ImageFlowSync
import ImageFlowSyncSchedule

/// How the library syncs, for the Templates window and the settings.
public struct LibrarySyncStatus: Equatable, Sendable {
    /// What only the user can go on from; until then nothing is synced by itself.
    public enum Pause: Equatable, Sendable {
        /// `syncHere` goes on.
        case otherRemote
        /// An update does.
        case newerFormat
    }
    /// There is a storage.
    public var isOn = false
    public var isSyncing = false
    /// The last whole pass over this storage since the app started.
    public var lastSynced: Date?
    public var pause: Pause?
    /// Why nothing syncs now, for the user.
    public var problem: String?
    /// What the last pass did, also one that failed after it.
    public var last = LibrarySyncOutcome()
    /// Templates that are left as they are, and tried again.
    public var failed: [LibrarySyncOutcome.Failure] { last.failed }
    /// Templates of which another version was here before that of another Mac came, or a change before they were removed there, since the user was last told. What was here is in the Trash.
    public var lost: [String] = []
    public init() {}
}

/// When the library syncs: `TemplateLibrarySyncController` of desktop/template-library-sync-controller.ts. It needs no open book.
///
/// One pass runs at a time. Whatever comes while one does leads to one more after it, as that may have looked before.
public actor LibrarySync {
    private let library: TemplateLibrary, record: URL, timing: SyncTiming, clock: SyncClock
    private let changed: @Sendable (LibrarySyncStatus) -> Void
    /// Several changes of the library within this time are one.
    private static let saved: TimeInterval = 0.5

    private var storage: SyncStorage = .none(reason: ""), isAutomatic = true, isOnline = true, isOver = false
    private var status = LibrarySyncStatus() { didSet { if status != oldValue { changed(status) } } }
    private var memory = LibrarySyncMemory(), answers: [LibrarySyncQuestion: Bool] = [:]
    /// The user has chosen a storage that is not there yet; and wants this one, until a pass over it was whole.
    private var isChosen = false, adopts = false

    private var run: Task<Void, Never>?, timer: (at: TimeInterval, task: Task<Void, Never>)?
    /// Passes, and those who wait for one.
    private var begun = 0, ended = 0, waiting: [CheckedContinuation<Void, Never>] = []
    /// One more pass once this one has ended, and this long after it; at once if the user has asked for it.
    private var again: TimeInterval?, isAsked = false
    /// Failures in a row, of passes and of single templates. Nothing goes by itself before `rests`, which the user and a change of the library end if the storage was only full.
    private var failures = 0, failuresOfTemplates = 0, rests: TimeInterval = 0, isFull = false
    private var lastFocus: TimeInterval?

    /// `record`: `template-library-sync.json`. `changed` is called on any thread, in order.
    public init(_ library: TemplateLibrary, record: URL, timing: SyncTiming = SyncTiming(), clock: SyncClock = .system, changed: @escaping @Sendable (LibrarySyncStatus) -> Void) {
        (self.library, self.record, self.timing, self.clock, self.changed) = (library, record, timing, clock, changed)
    }

    // MARK: What happens

    /// The user has chosen where to sync: the next storage there is gets the library, whatever that synced with before.
    public func chosen() { isChosen = true }
    /// A pass over another one ends where it is.
    public func use(_ next: SyncStorage) {
        guard !isOver else { return }
        let isSame = next.id == storage.id
        storage = next
        guard !isSame else { return }
        run?.cancel()
        dropTimer()
        (memory, again, isAsked, answers) = (LibrarySyncMemory(), nil, false, [:])
        var status = LibrarySyncStatus()
        (status.isOn, status.isSyncing, status.lost) = (next.id != nil, run != nil, self.status.lost)
        self.status = status
        calm()
        guard next.id != nil else { return }
        (adopts, isChosen) = (isChosen, false)
        soon(0)
    }
    public func syncsAutomatically(_ automatic: Bool) {
        guard automatic != isAutomatic else { return }
        isAutomatic = automatic
        if automatic { resume() } else { dropTimer() }
    }
    public func networkIs(_ online: Bool) {
        guard online != isOnline else { return }
        isOnline = online
        if online { resume() } else { dropTimer() }
    }
    /// The Mac woke or was unlocked.
    public func woke() { resume() }
    /// The library is another one, also by a pass: one more then finds nothing to do.
    public func saved() {
        if isFull { calm() }
        soon(Self.saved)
    }
    public func remoteChanged() { soon(0) }
    /// The app came to the front.
    public func focused() {
        let now = clock.now()
        if let lastFocus, now - lastFocus < timing.activeAgain { return }
        lastFocus = now
        soon(0)
    }
    /// The user was told of `LibrarySyncStatus.lost`.
    public func told() { status.lost = [] }

    /// A pass of its own, also when nothing syncs by itself. Returns when it has ended; `status` says how.
    @discardableResult
    public func syncNow() async -> LibrarySyncStatus {
        guard !isOver, let asked = storage.id else { return status }
        calm()
        memory.refused = [:]
        let mine = begun + 1
        (again, isAsked) = (0, true)
        next()
        while ended < mine, !isOver, storage.id == asked { await withCheckedContinuation { waiting.append($0) } }
        return status
    }
    /// Sync Templates Here: the library and this storage become one, whatever that synced with before. `asked`: the storage that the user saw.
    @discardableResult
    public func syncHere(_ asked: SyncStorageID? = nil) async -> LibrarySyncStatus {
        guard asked == nil || asked == storage.id else { return status }
        adopts = true
        return await syncNow()
    }

    /// The user has chosen which of two templates holds: that of this Mac, or the other one.
    @discardableResult
    public func answer(_ question: LibrarySyncQuestion, keepsMine: Bool) async -> LibrarySyncStatus {
        guard status.last.questions.contains(question) else { return status }
        answers[question] = keepsMine
        return await syncNow()
    }

    /// Before the app ends. What a pass has not done by then the next launch does.
    public func shutDown() async {
        isOver = true
        dropTimer()
        run?.cancel()
        guard run != nil else { return wake() }
        let limit = Task { [timing] in
            try? await Task.sleep(for: .seconds(timing.quitting))
            wake()
        }
        await withCheckedContinuation { waiting.append($0) }
        limit.cancel()
    }

    // MARK: One pass after the other

    private func calm() { (failures, failuresOfTemplates, rests, isFull) = (0, 0, 0, false) }
    private func resume() {
        calm()
        soon(0)
    }
    private func soon(_ delay: TimeInterval) {
        guard !isOver, storage.id != nil, isAutomatic, isOnline, status.pause == nil else { return }
        if run != nil {
            again = min(again ?? delay, delay)
            return
        }
        let at = max(clock.now() + delay, rests)
        if let timer, timer.at <= at { return }
        dropTimer()
        timer = (at, Task { [clock] in
            do { try await clock.sleep(at) } catch { return }
            self.due(at)
        })
    }
    private func due(_ at: TimeInterval) {
        guard timer?.at == at else { return }
        timer = nil
        begin()
    }
    private func dropTimer() {
        timer?.task.cancel()
        timer = nil
    }
    private func next() {
        guard run == nil, !isOver, let delay = again else { return }
        if isAsked { begin() } else {
            again = nil
            soon(delay)
        }
    }
    private func begin() {
        guard run == nil, !isOver, case .ready(let remote, _) = storage, let asked = storage.id else { return }
        dropTimer()
        (again, isAsked) = (nil, false)
        begun += 1
        status.isSyncing = true
        let pass = LibraryPass(library: library, remote: remote, record: record, adopts: adopts, answers: answers), known = memory
        run = Task {
            // Of this pass alone: what an earlier one joined may be another remote by now, in the same place.
            var memory = known
            memory.hasJoined = false
            var outcome = LibrarySyncOutcome(), problem: Error?
            do { try await pass.run(&memory, &outcome) } catch { problem = error }
            self.end(outcome, problem, memory, asked)
        }
    }
    private func end(_ outcome: LibrarySyncOutcome, _ error: Error?, _ memory: LibrarySyncMemory, _ asked: SyncStorageID) {
        run = nil
        ended = begun
        defer { wake() }
        var status = status
        status.isSyncing = false
        // Also of a pass that failed after it.
        status.lost += outcome.lost.filter { !status.lost.contains($0) }
        // Of another storage than there is now.
        guard asked == storage.id else {
            self.status = status
            if again == nil { again = 0 }
            return next()
        }
        self.memory = memory
        // The next one that is there needs a wish of its own. One that came while this pass ran, and that it knew nothing of, stays.
        if memory.hasJoined { adopts = false }
        if error is CancellationError || Task.isCancelled {
            self.status = status
            return next()
        }
        let now = clock.now(), wait: TimeInterval, open = status.last.questions
        status.last = outcome
        if let error {
            // What was asked before is still open.
            (status.problem, status.last.failed, status.last.questions) = (TemplateLibrary.problem(error).message, [], open)
            switch error as? LibrarySyncError {
            case .otherRemote: status.pause = .otherRemote
            case .newerFormat: status.pause = .newerFormat
            case .unreadableRecord, nil: status.pause = nil
            }
            failures += 1
            rests = now + max(timing.backOff(failures), (error as? SyncStoreError)?.retryAfter ?? 0)
            wait = 0
        } else {
            // One that could not be carried out yet stays.
            answers = answers.filter { answer in outcome.failed.contains { $0.template == answer.key.template } }
            (status.pause, status.problem, status.lastSynced) = (nil, nil, clock.date())
            failures = 0
            failuresOfTemplates = outcome.failed.isEmpty ? 0 : failuresOfTemplates + 1
            isFull = outcome.hasNoRoom
            rests = isFull ? now + timing.full : 0
            wait = outcome.failed.isEmpty ? timing.poll : max(timing.poll, timing.backOff(failuresOfTemplates))
        }
        self.status = status
        if again == nil { soon(wait) } else { next() }
    }
    /// Somebody who asked for a pass waits for its end. For the tests.
    var isAwaited: Bool { !waiting.isEmpty }
    private func wake() {
        let all = waiting
        waiting = []
        for one in all { one.resume() }
    }
}
