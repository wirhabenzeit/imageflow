import Foundation
import Synchronization

/// What an open book hears of its pictures.
enum PictureEvent: Equatable, Sendable {
    case status(PictureProviderKind, PictureProviderStatus)
    case changed(PictureChanges)
    /// The previews on their way, over all libraries and files; nil once there are none.
    case progress(PictureProgress?)
    /// Linked texts and parameter files that hold something else now, or cannot be read any more, or can again: by key, as `markdown:<id>`.
    case linked(Set<String>)
    /// Small pictures that were not there before (`BookThumbnails`).
    case thumbnails
    case renamed([FoundOriginal])
}
public struct PictureProgress: Equatable, Sendable { public var done: Int; public var total: Int }

/// The pictures to look at again, by their ID in the book. Several changes are told as one.
struct PictureChanges: Equatable, Sendable {
    /// Anything shown of these differs: state, problem, titles, marks, size or pixels.
    var pictures: Set<String> = []
    /// Of these the preview is another one, perhaps under the same digest: what was drawn from it is stale, and a new
    /// `PictureRenditions.Source` finds it.
    var redrawn: Set<String> = []
    /// Of these the proportions moved too (over 1%), so pages may be laid out anew.
    var reshaped: Set<String> = []
    var isEmpty: Bool { pictures.isEmpty }
    mutating func add(_ other: PictureChanges) { pictures.formUnion(other.pictures); redrawn.formUnion(other.redrawn); reshaped.formUnion(other.reshaped) }

    static func of(_ id: String, from before: PictureState?, to after: PictureState, provider: PictureProviderKind) -> PictureChanges {
        var changes = PictureChanges()
        let old = before?.fact, new = after.fact
        let content = old != nil && new != nil && old!.digest != new!.digest || (old == nil) != (new == nil)
        let shown = old.flatMap { old in new.map { $0.showsDifferently(from: old, provider: provider) } } ?? (old != new)
        guard content || shown || before.map({ $0.isAvailable != after.isAvailable || $0.isOutOfDate != after.isOutOfDate || $0.problem != after.problem }) ?? true else { return changes }
        changes.pictures = [id]
        if content { changes.redrawn = [id] }
        if let old, let new {
            let was = Double(old.facts.width) / Double(old.facts.height), now = Double(new.facts.width) / Double(new.facts.height)
            if abs(now / was - 1) > 0.01 { changes.reshaped = [id] }
        }
        return changes
    }
}

/// Holds what was not taken yet, merged: a consumer that is busy gets one event for many.
final class PictureMailbox: Sendable {
    enum Source { case libraries, files }
    private struct State {
        var statuses: [(PictureProviderKind, PictureProviderStatus)] = []
        var changes = PictureChanges()
        var linked: Set<String> = []
        var hasThumbnails = false
        var renamed: [String: FoundOriginal] = [:]
        var progress: PictureProgress??
        /// Of the libraries and of the files.
        var parts: [Source: PictureProgress] = [:]
        var isClosed = false
        var waiter: CheckedContinuation<PictureEvent?, Never>?

        /// What it returns is called when the state is not locked any more.
        mutating func give() -> (@Sendable () -> Void)? {
            guard let waiter else { return nil }
            let event: PictureEvent
            if !statuses.isEmpty { let (kind, status) = statuses.removeFirst(); event = .status(kind, status) }
            else if !changes.isEmpty { event = .changed(changes); changes = PictureChanges() }
            else if !linked.isEmpty { event = .linked(linked); linked = [] }
            else if !renamed.isEmpty { event = .renamed(renamed.values.sorted { $0.key < $1.key }); renamed = [:] }
            else if hasThumbnails { event = .thumbnails; hasThumbnails = false }
            else if let now = progress { event = .progress(now); progress = nil }
            else if isClosed { self.waiter = nil; return { waiter.resume(returning: nil) } }
            else { return nil }
            self.waiter = nil
            return { waiter.resume(returning: event) }
        }
    }
    private let state = Mutex(State())

    func put(_ event: PictureEvent, from source: Source = .libraries) {
        state.withLock { state -> (@Sendable () -> Void)? in
            guard !state.isClosed else { return nil }
            switch event {
            case .status(let kind, let status): state.statuses.removeAll { $0.0 == kind }; state.statuses.append((kind, status))
            case .changed(let more): state.changes.add(more)
            case .linked(let more): state.linked.formUnion(more)
            case .thumbnails: state.hasThumbnails = true
            case .renamed(let found): for own in found { state.renamed[own.key] = own }
            case .progress(let now):
                state.parts[source] = now
                state.progress = .some(state.parts.isEmpty ? nil : state.parts.values.reduce(PictureProgress(done: 0, total: 0)) { PictureProgress(done: $0.done + $1.done, total: $0.total + $1.total) })
            }
            return state.give()
        }?()
    }
    func close() { state.withLock { $0.isClosed = true; return $0.give() }?() }

    /// The next event, or nil once closed.
    func next() async -> PictureEvent? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let (old, give) = state.withLock { state in
                    let old = state.waiter
                    state.waiter = continuation
                    return (old, state.give())
                }
                old?.resume(returning: nil)
                give?()
                if Task.isCancelled { stop() }
            }
        } onCancel: { stop() }
    }
    private func stop() { state.withLock { state in defer { state.waiter = nil }; return state.waiter }?.resume(returning: nil) }
}

/// The time a book's pauses are measured with; a test has its own.
struct PictureClock: Sendable {
    var now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    var sleep: @Sendable (_ until: ContinuousClock.Instant) async throws -> Void = { try await Task.sleep(until: $0, clock: .continuous) }
}

/// The pictures the libraries reported and nobody looked at yet. A report is here before the library's call returns.
private final class PictureReports: Sendable {
    private struct Waiting { var ids: Set<String>; let since: ContinuousClock.Instant; var last: ContinuousClock.Instant }
    private let waiting = Mutex<[PictureProviderKind: Waiting]>([:])

    func add(_ ids: Set<String>, of kind: PictureProviderKind, at time: ContinuousClock.Instant) {
        waiting.withLock { waiting in
            var own = waiting[kind] ?? Waiting(ids: [], since: time, last: time)
            own.ids.formUnion(ids)
            own.last = max(own.last, time)
            waiting[kind] = own
        }
    }
    /// When to look at those of a library, or nil without any.
    func due(_ kind: PictureProviderKind, _ pace: BookPictures.Pace) -> ContinuousClock.Instant? {
        waiting.withLock { waiting in waiting[kind].map { min($0.last + pace.quiet, $0.since + pace.most) } }
    }
    func take(_ kind: PictureProviderKind) -> Set<String> { waiting.withLock { $0.removeValue(forKey: kind)?.ids ?? [] } }
}

/// The provider pictures of one open book: their states, the previews on their way, and what changes in their libraries.
/// The book's session makes one, gives it the pictures of photos.json with `open`, and follows `events`. Loading never
/// waits for a preview: what is stored is shown at once and the rest comes in the background.
actor BookPictures {
    struct Pace: Sendable {
        /// Changes are looked at once their library was quiet for this time, or after `most`: Photos reports one edit in
        /// several steps, and a sync of the library reports hundreds.
        var quiet: Duration = .milliseconds(300)
        var most: Duration = .seconds(2)
        /// Between two `changed` events, and between two `progress` ones.
        var events: Duration = .milliseconds(250)
    }

    private let providers: [PictureProviderKind: any PictureProvider]
    private let facts: PictureFactStore
    private let fetch: PictureFetch
    private let pace: Pace
    private let clock: PictureClock
    nonisolated let mailbox = PictureMailbox()

    private var pictures: [String: PictureReference] = [:]
    private(set) var states: [String: PictureState] = [:]
    private var watches: [PictureProviderKind: (pictures: Set<PictureReference>, watch: PictureWatch)] = [:]
    private var isClosed = false

    /// The previews asked for, by content: one that could not be had is not asked for again until its content moves, its
    /// library reports it or the user retries. One whose library was out of reach is, with the next look.
    private struct Asked { var key: String; var problem: PictureProblem? }
    private var asked: [String: Asked] = [:]
    private var queued: [PictureProviderKind: [String: PictureFetch.Wanted]] = [:]
    private var workers: [PictureProviderKind: Task<Void, Never>] = [:]
    private var progress: [PictureProviderKind: PictureProgress] = [:]
    /// What looks found of pictures since the fetch under way took them. The fetch records what was known when they were
    /// queued, so its answer is brought up to date with this.
    private var seen: [String: PictureObserved] = [:]

    /// Looks overlap while they wait for a library. Each has a number, and what a later one answered is not answered again.
    private var lastLook = 0
    private var answeredBy: [String: Int] = [:]
    private var looksUnderWay = 0
    private var waitingForLooks: [CheckedContinuation<Void, Never>] = []

    private let reports = PictureReports()
    private var looks: [PictureProviderKind: Task<Void, Never>] = [:]

    /// The file of each picture's preview when it was last told as redrawn: a look may find a new one before the fetch that
    /// stored it is heard, and it is told once. A file is known by its inode, which APFS never uses again.
    private var redrawn: [String: UInt64] = [:]
    private var changes = PictureChanges()
    private var isEditing = false
    private var flush: Task<Void, Never>?
    private var lastFlush: ContinuousClock.Instant?
    private var progressFlush: Task<Void, Never>?

    init(providers: [any PictureProvider], store: PicturePreviewStore, facts: PictureFactStore, staging: URL, pace: Pace = Pace(), clock: PictureClock = PictureClock()) {
        self.providers = Dictionary(providers.map { ($0.kind, $0) }, uniquingKeysWith: { $1 })
        self.facts = facts
        self.fetch = PictureFetch(store: store, facts: facts, staging: staging)
        self.pace = pace
        self.clock = clock
    }

    /// What happens, coalesced. For one consumer.
    nonisolated var events: AsyncStream<PictureEvent> { AsyncStream { [mailbox] in await mailbox.next() } }

    // MARK: The book

    /// The provider pictures of the book, all of them, on opening and whenever its photos change. Returns how each is
    /// shown now; missing previews then come in the background.
    @discardableResult
    func open(_ all: [PictureReference]) async -> [String: PictureState] {
        guard !isClosed else { return [:] }
        pictures = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        states = states.filter { pictures[$0.key] != nil }
        asked = asked.filter { pictures[$0.key] != nil }
        redrawn = redrawn.filter { pictures[$0.key] != nil }
        seen = seen.filter { pictures[$0.key] != nil }
        answeredBy = answeredBy.filter { pictures[$0.key] != nil }
        for kind in queued.keys { queued[kind] = queued[kind]?.filter { pictures[$0.key] != nil } }
        // Watched before it is looked at: a change in between is reported.
        watch()
        await look(Set(pictures.keys), tell: false)
        return states
    }

    /// Asks again for previews that could not be had: all, or these.
    func retry(_ ids: Set<String>? = nil) async {
        for id in ids ?? Set(asked.keys) where asked[id]?.problem != nil { asked[id] = nil }
        await look(ids ?? Set(pictures.keys))
    }

    /// Fetches these anew, whatever is stored: the user's Refresh.
    func refresh(_ ids: Set<String>) async {
        await look(ids, again: true)
    }

    /// While the user drags or types, pages stay as they are: changes are told when they are done.
    func setEditing(_ editing: Bool) {
        isEditing = editing
        if !editing { scheduleFlush() }
    }

    func close() async {
        isClosed = true
        for (_, own) in watches { own.watch.cancel() }
        watches = [:]
        let running = Array(workers.values) + Array(looks.values)
        for task in running + [flush, progressFlush].compactMap({ $0 }) { task.cancel() }
        mailbox.close()
        for task in running { await task.value }
    }

    /// Returns when no preview is on its way and no look is under way or due: neither one that `open`, `retry` or `refresh`
    /// began, nor one for a change that a library reported before this call. `states` and the facts hold what the libraries
    /// answered last; a picture that cannot be had keeps the fact recorded before. `events` may still come: what changed
    /// last is told up to `Pace.events` later, or once the user is done editing.
    func settle() async {
        while true {
            for kind in providers.keys { startLook(kind) }
            if let task = looks.values.first ?? workers.values.first { await task.value }
            else if looksUnderWay > 0 { await withCheckedContinuation { waitingForLooks.append($0) } }
            else { return }
        }
    }

    // MARK: Looking

    private func look(_ ids: Set<String>, again: Bool = false, tell: Bool = true) async {
        looksUnderWay += 1
        defer {
            looksUnderWay -= 1
            if looksUnderWay == 0 {
                for own in waitingForLooks { own.resume() }
                waitingForLooks = []
            }
        }
        var overtaken: Set<String> = []
        for kind in PictureProviderKind.allCases {
            let own = ids.compactMap { pictures[$0] }.filter { $0.locator.provider == kind }.sorted { $0.id < $1.id }.map { picture in
                var picture = picture
                picture.known = facts.fact(picture.id)?.revisions
                return picture
            }
            guard !own.isEmpty else { continue }
            guard let provider = providers[kind] else {
                for picture in own { set(picture.id, .unavailable(PictureProblem(state: .unreadable, text: "This picture’s library is not supported here."), fact: facts.fact(picture.id)), kind, tell: tell) }
                continue
            }
            lastLook += 1
            let number = lastLook
            let observed = await provider.observe(own)
            guard !isClosed else { return }
            // The book may have changed meanwhile.
            let present = zip(own, observed).filter { pictures[$0.0.id]?.locator == $0.0.locator }
            let still = present.filter { answeredBy[$0.0.id, default: 0] < number }
            overtaken.formUnion(present.map(\.0.id).filter { answeredBy[$0, default: 0] > number })
            for (picture, result) in still {
                guard case .success(let found) = result, found.facts.isUsable else {
                    // One that could not be read just now, as by a job that timed out, says nothing against an earlier look
                    // that read it and answers later. One that is gone or out of reach does.
                    if case .failure(let problem) = result, problem.state != .unreadable { answeredBy[picture.id] = number }
                    continue
                }
                answeredBy[picture.id] = number
                if workers[kind] != nil { seen[picture.id] = found }
                // One that waits for its turn has the latest, too. Of other content it is replaced below.
                if let want = queued[kind]?[picture.id], want.contentKey == found.revisions.contentKey { queued[kind]?[picture.id] = want.observed(found) }
            }
            let result = fetch.look(still.map(\.0), still.map(\.1), again: again)
            let wanted = Dictionary(result.wanted.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            for (id, state) in result.states {
                // Only the user takes back what the user asked for.
                let refresh = queued[kind]?[id].map(\.isRefresh) ?? false
                guard var want = wanted[id] else {
                    if !refresh { asked[id] = nil; queued[kind]?[id] = nil }
                    set(id, state, kind, tell: tell)
                    continue
                }
                if refresh { want = want.refreshed }
                if !again, let earlier = asked[id], earlier.key == want.contentKey {
                    set(id, earlier.problem.map { failed(id, state, $0) } ?? state, kind, tell: tell)
                } else {
                    asked[id] = Asked(key: want.contentKey)
                    queued[kind, default: [:]][id] = want
                    set(id, state, kind, tell: tell)
                }
            }
            startWorker(kind)
        }
        // What the user asked for is not lost to a look that asked for less.
        if again, !overtaken.isEmpty { await look(overtaken, again: true, tell: tell) }
    }

    /// The state of a picture whose preview was asked for in vain: not on its way any more.
    private func failed(_ id: String, _ state: PictureState, _ problem: PictureProblem) -> PictureState {
        switch state {
        case .shown(var shown): shown.problem = problem.text; return .shown(shown)
        case .pending: return .unavailable(problem, fact: facts.fact(id))
        case .unavailable: return state
        }
    }

    private func set(_ id: String, _ state: PictureState, _ kind: PictureProviderKind, tell: Bool = true) {
        guard pictures[id] != nil else { return }
        let before = states[id]
        var state = state
        if case .shown(var shown) = state { shown.isRedrawn = false; state = .shown(shown) }
        states[id] = state
        guard tell else { return }
        let change = PictureChanges.of(id, from: before, to: state, provider: kind)
        if !change.redrawn.isEmpty { redrawn[id] = previewFile(id) }
        if !change.isEmpty { changes.add(change); scheduleFlush() }
    }

    /// The file of the preview recorded now. Every preview stored is a file of its own, also under a digest it had.
    private func previewFile(_ id: String) -> UInt64? { facts.fact(id).flatMap { fetch.store.path($0.digest) }.flatMap { FileStamp($0)?.inode } }

    // MARK: Previews

    /// One fetch at a time for each library, which bounds what it is asked for at once itself.
    private func startWorker(_ kind: PictureProviderKind) {
        guard workers[kind] == nil, !isClosed, queued[kind]?.isEmpty == false, let provider = providers[kind] else { return }
        workers[kind] = Task(priority: .utility) {
            while let wanted = self.take(kind) { await self.work(wanted, provider, kind) }
        }
    }

    private func take(_ kind: PictureProviderKind) -> [PictureFetch.Wanted]? {
        guard !isClosed, let next = queued[kind], !next.isEmpty else { workers[kind] = nil; return nil }
        queued[kind] = nil
        for id in next.keys { seen[id] = nil }
        return next.values.sorted { $0.id < $1.id }
    }

    private func work(_ wanted: [PictureFetch.Wanted], _ provider: any PictureProvider, _ kind: PictureProviderKind) async {
        progress[kind] = PictureProgress(done: 0, total: wanted.count)
        tellProgress(now: true)
        let keys = Dictionary(wanted.map { ($0.id, $0.contentKey) }, uniquingKeysWith: { $1 })
        let (settled, continuation) = AsyncStream.makeStream(of: (String, PictureState, Int).self)
        let fetching = Task(priority: .utility) { [fetch] in
            defer { continuation.finish() }
            _ = await fetch.fetch(wanted, from: provider) { id, state, done, _ in continuation.yield((id, state, done)) }
        }
        await withTaskCancellationHandler {
            for await (id, state, done) in settled {
                finished(id, state, key: keys[id], kind)
                progress[kind]?.done = done
                tellProgress(now: false)
            }
            await fetching.value
        } onCancel: { fetching.cancel() }
        progress[kind] = nil
        tellProgress(now: true)
    }

    private func finished(_ id: String, _ state: PictureState, key: String?, _ kind: PictureProviderKind) {
        guard !isClosed else { return }
        // Its file is another one now, whatever becomes of the state below.
        if case .shown(let shown) = state, shown.isRedrawn, pictures[id] != nil {
            let file = previewFile(id)
            if file == nil || redrawn[id] != file {
                redrawn[id] = file
                changes.add(PictureChanges(pictures: [id], redrawn: [id]))
                scheduleFlush()
            }
        }
        // Before anything returns: this corrects what the fetch recorded, also where another fetch answers for the state.
        let current = updated(id, state, key: key)
        guard queued[kind]?[id] == nil else { return }
        if let own = asked[id] {
            // Asked for again meanwhile, for other content: that one's answer counts.
            guard own.key == key else { return }
        } else {
            // A look found this fetch's first preview already; a larger one that replaced it counts still.
            guard case .shown(let shown) = current, shown.fact == facts.fact(id) else { return }
        }
        if let problem = current.problem, problem.state != .offline { asked[id]?.problem = problem } else { asked[id] = nil }
        set(id, current, kind)
    }

    /// What a fetch made of a picture, with the facts a look found meanwhile: such a look did not ask for the preview again,
    /// as its content is the same, and the fetch recorded older facts after it. Facts recorded since the fetch's stay. The
    /// `previous` and `change` of the result tell of this correction, not of the fetch.
    private func updated(_ id: String, _ state: PictureState, key: String?) -> PictureState {
        guard case .shown(let shown) = state, shown.fact == facts.fact(id), let found = seen[id], let picture = pictures[id],
              found.revisions.contentKey == (shown.isOutOfDate ? key : shown.fact.revisions?.contentKey) else { return state }
        let result = fetch.look([picture], [.success(found)])
        guard let next = result.states[id] else { return state }
        if let problem = state.problem { return failed(id, next, problem) }
        return result.wanted.isEmpty ? next : state
    }

    /// The revisions the libraries have of these pictures now, of those that can be read.
    nonisolated func revisions(of all: [PictureReference]) async -> [String: PictureRevisions] {
        await withTaskGroup(of: [String: PictureRevisions].self) { group in
            for (kind, own) in Dictionary(grouping: all, by: \.locator.provider) {
                guard let provider = providers[kind] else { continue }
                group.addTask {
                    Dictionary(zip(own, await provider.observe(own)).compactMap { picture, found in (try? found.get()).map { (picture.id, $0.revisions) } }, uniquingKeysWith: { first, _ in first })
                }
            }
            return await group.reduce(into: [:]) { $0.merge($1) { first, _ in first } }
        }
    }
    /// Full-resolution originals, made by each picture's library into `staging`. Nothing is kept of them here.
    nonisolated func originals(of all: [PictureReference], staging: URL, deliver: @escaping @Sendable (String, PictureMade) async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            for (kind, own) in Dictionary(grouping: all, by: \.locator.provider) {
                guard let provider = providers[kind] else { continue }
                group.addTask { await provider.originals(of: own, staging: staging, deliver: deliver) }
            }
        }
    }

    // MARK: Changes

    private func watch() {
        for (kind, provider) in providers {
            let own = Set(pictures.values.filter { $0.locator.provider == kind })
            if watches[kind]?.pictures == own { continue }
            watches[kind]?.watch.cancel()
            watches[kind] = own.isEmpty ? nil : (own, provider.watch(own.sorted { $0.id < $1.id }) { [weak self, reports, clock] event in
                if case .changed(let ids) = event { reports.add(ids, of: kind, at: clock.now()) }
                Task { await self?.heard(event, kind) }
            })
        }
    }

    private func heard(_ event: PictureProviderEvent, _ kind: PictureProviderKind) {
        guard !isClosed else { return }
        switch event {
        case .status: mailbox.put(.status(kind, providers[kind]!.status))
        case .changed: startLook(kind)
        }
    }

    private func startLook(_ kind: PictureProviderKind) {
        guard !isClosed, looks[kind] == nil, reports.due(kind, pace) != nil else { return }
        looks[kind] = Task { await self.lookWhenQuiet(kind) }
    }

    private func lookWhenQuiet(_ kind: PictureProviderKind) async {
        while !isClosed, let until = reports.due(kind, pace) {
            if until > clock.now() { try? await clock.sleep(until); if Task.isCancelled { break }; continue }
            let ids = reports.take(kind)
            for id in ids where asked[id]?.problem != nil { asked[id] = nil }
            await look(ids)
        }
        looks[kind] = nil
    }

    private func scheduleFlush() {
        guard flush == nil, !isEditing, !isClosed, !changes.isEmpty else { return }
        flush = Task {
            if let last = self.lastFlush, last + self.pace.events > self.clock.now() { try? await self.clock.sleep(last + self.pace.events) }
            self.flush = nil
            guard !Task.isCancelled, !self.isEditing, !self.changes.isEmpty else { return }
            self.lastFlush = self.clock.now()
            let told = self.changes
            self.changes = PictureChanges()
            self.mailbox.put(.changed(told))
        }
    }

    private func tellProgress(now: Bool) {
        if !now {
            guard progressFlush == nil else { return }
            progressFlush = Task {
                try? await self.clock.sleep(self.clock.now() + self.pace.events)
                if !Task.isCancelled { self.progressFlush = nil; self.tellProgress(now: true) }
            }
            return
        }
        progressFlush?.cancel()
        progressFlush = nil
        let all = progress.values.reduce(PictureProgress(done: 0, total: 0)) { PictureProgress(done: $0.done + $1.done, total: $0.total + $1.total) }
        mailbox.put(.progress(all.total == 0 ? nil : all))
    }
}
