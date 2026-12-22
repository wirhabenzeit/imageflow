import Foundation

/// What a digest in a book means (issue #587).
///
/// **The digest of a picture without a file is the name of its preview, not a checksum.** It is made once, when a preview
/// of new content is first stored, as the SHA-256 of that preview's bytes without metadata, whoever encodes it. From then
/// on it is only compared with other digests and looked up. It is never computed again from a stored file, and a preview
/// that is stored is never encoded again.
///
/// Whether a picture changed is told by its library's content revision, which is stored beside the digest and does not
/// depend on an encoder. So:
///  1. The preview is stored, and the content revision is the recorded one: the digest stays. No matter who made it.
///  2. The content revision is the recorded one but the preview is gone (pruned, or the book came without it): a new one is
///     made and stored *under the recorded digest*. Its bytes need not hash to it, as those of a file photo's proxy never do.
///  3. The content revision moved, or the user asked to refresh: a new preview with a digest of its own bytes.
///
/// It is stored and compared in: `digest` in assets-meta.json; the preview store's file names; a sync snapshot's facts and
/// `proxies` (keyed by the digest, with a separate SHA-256 of the bytes that a pull checks); and the sync record's
/// `photoDigests`. None of them hashes a stored preview to compare it with its digest.
enum PictureDigest {
    /// The name of a preview stored for new content.
    static func minted(for preview: Data) -> String { PictureHash.sha256(preview) }

    /// The digest a remade preview keeps, or nil where it gets one of its own.
    static func kept(from recorded: PictureFact?, at revisions: PictureRevisions) -> String? {
        guard let recorded, let own = recorded.revisions, own.contentKey == revisions.contentKey else { return nil }
        return recorded.digest
    }

    /// For sync: whether two Macs' facts are of the same content, though their digests differ because each made its own
    /// preview of it with its own encoder. The snapshot's is then taken and nothing is pushed.
    static func sameContent(_ mine: PictureFact, _ theirs: PictureFact) -> Bool {
        guard let a = mine.revisions?.contentRevision, let b = theirs.revisions?.contentRevision else { return mine.digest == theirs.digest }
        return a == b
    }
}

/// How the book has a picture after its library was asked.
enum PictureState: Equatable, Sendable {
    enum Change: Sendable {
        /// Its revision did not move; a mark may have, as a favourite does.
        case none
        /// The revision moved, the preview is the one there was.
        case metadata
        /// Another preview.
        case content
    }
    struct Shown: Equatable, Sendable {
        /// The picture is laid out by it, and drawn from the preview its digest names.
        var fact: PictureFact
        var previous: PictureFact?
        var change: Change
        /// The preview and the size are from before its latest edit, as there is no newer preview yet.
        var isOutOfDate = false
        /// Why there is no newer one, where one was asked for.
        var problem: String?
        /// This fetch just stored other bytes for it, perhaps under the digest it had: what was drawn from it is stale.
        /// Told once, by the fetch; the state a book keeps never has it.
        var isRedrawn = false
    }
    case shown(Shown)
    /// A preview is on its way. The fact lays the picture out and is recorded nowhere.
    case pending(PictureFact)
    /// Not to be had now: drawn from its last preview, by its last fact, where there are any.
    case unavailable(PictureProblem, fact: PictureFact?)

    var isAvailable: Bool { if case .shown = self { return true }; return false }
    var isOutOfDate: Bool { if case .shown(let shown) = self { return shown.isOutOfDate }; return false }
    var fact: PictureFact? {
        switch self {
        case .shown(let shown): return shown.fact
        case .pending(let fact): return fact
        case .unavailable(_, let fact): return fact
        }
    }
    var problem: PictureProblem? {
        switch self {
        case .shown(let shown): return shown.problem.map { PictureProblem(state: .unreadable, text: $0) }
        case .pending: return nil
        case .unavailable(let problem, _): return problem
        }
    }
}

/// Brings the facts and previews of pictures up to date with what their library reports: the rules of
/// desktop/provided-photos.ts, with the digest rule above. It holds no state: the facts are the session's, the
/// previews the store's.
struct PictureFetch: Sendable {
    /// Compressing takes some 20 ms of a core; several at once keep up with any library.
    static let compressionsAtOnce = 8
    /// A kept preview shorter than this, of a larger photo, is replaced by one made from the photo.
    static let smallestKept = 1000
    /// A kept preview longer than this may be none: just after Develop, Lightroom may hand out a full-size picture with a
    /// few hundred pixels of detail (F-057). Only a plugin that checks this itself is trusted with one.
    static let largestKept = PicturePreview.edge * 2

    let store: PicturePreviewStore
    let facts: PictureFactStore
    let staging: URL
    let work: PictureWorkQueue

    init(store: PicturePreviewStore, facts: PictureFactStore, staging: URL, work: PictureWorkQueue = PictureWorkQueue(atOnce: compressionsAtOnce)) {
        self.store = store; self.facts = facts; self.staging = staging; self.work = work
    }

    fileprivate struct Reported: Sendable { var picture: PictureReference; var observed: PictureObserved }
    /// A picture whose preview is missing or of older content.
    struct Wanted: Sendable {
        fileprivate var reported: Reported
        /// Its older preview is stored.
        fileprivate(set) var isHeld: Bool
        fileprivate var rendering: PreviewRendering
        /// The recorded digest a new preview of the same content keeps.
        fileprivate var digest: String?
        fileprivate var again: Bool
        /// The fact from before this fetch, once it stored a preview that another one replaces.
        fileprivate var first: PictureFact??
        var id: String { reported.picture.id }
        var contentKey: String { reported.observed.revisions.contentKey }
        /// Asked for by the user, whatever is stored.
        var isRefresh: Bool { again }
        /// This, for content that moved while a refresh waited.
        var refreshed: Wanted {
            var want = self
            want.again = true; want.rendering = .always; want.digest = nil
            return want
        }
        /// This, with what a later look found of the same content.
        func observed(_ own: PictureObserved) -> Wanted {
            var want = self
            want.reported.observed = own
            return want
        }
        /// Lays the picture out until its preview is there. Its digest names nothing.
        var provisional: PictureFact {
            PictureFact(digest: String(repeating: "0", count: 64), facts: reported.observed.facts, revisions: reported.observed.revisions, verified: "1970-01-01T00:00:00.000Z")
        }
    }

    private static let invalid = PictureProblem(state: .unreadable, text: "Original unavailable: The source reported facts ImageFlow cannot use.")

    // MARK: Facts

    /// The capture time and marks to record. A time whose offset was only guessed does not replace the same instant with a
    /// real one: the library forgets what it read when the app quits, and another Mac may not have the original.
    private func recorded(_ reported: PictureFacts, over previous: PictureFact?) -> PictureFacts {
        // Nor does one whose place was not looked up yet lose the offset found before.
        if let own = reported.captured, own.offset == nil, let before = previous?.facts, before.captured?.offset != nil, before.captured?.dateTime == own.dateTime,
           before.latitude == reported.latitude, before.longitude == reported.longitude {
            var facts = reported
            facts.captured = before.captured
            return facts
        }
        guard reported.extra?["offsetGuessed"] == .bool(true), let previous, previous.facts.extra?["offsetGuessed"] != .bool(true),
              let before = previous.facts.captured, let instant = reported.captured?.instant, instant == before.instant else { return reported }
        var facts = reported
        facts.captured = before
        facts.extra?["offsetGuessed"] = nil
        return facts
    }

    /// Records what was reported with this digest. What did not change keeps its time.
    private func record(_ id: String, _ digest: String, _ facts: PictureFacts, _ revisions: PictureRevisions, verified: String? = nil) -> PictureFact {
        let previous = self.facts.fact(id)
        var fact = PictureFact(digest: digest, facts: recorded(facts, over: previous), revisions: revisions, verified: verified ?? PictureFact.now())
        if let previous, previous.digest == digest {
            fact.unknown = previous.unknown
            var same = fact
            same.verified = previous.verified
            if same == previous { return previous }
        }
        self.facts.record(fact, for: id)
        return fact
    }

    /// The older preview and its size with the titles reported now. The revision is recorded without a content revision, for
    /// which no preview is stored: the next look finds that one is wanted. It is no newer an observation than the preview is.
    private func outOfDate(_ previous: PictureFact, _ reported: Reported, problem: String? = nil) -> PictureState? {
        guard reported.observed.revisions.contentRevision != nil else { return nil }
        var facts = reported.observed.facts
        (facts.width, facts.height) = (previous.facts.width, previous.facts.height)
        let fact = record(reported.picture.id, previous.digest, facts, PictureRevisions(revision: reported.observed.revisions.revision), verified: previous.verified)
        return .shown(.init(fact: fact, previous: previous, change: previous.revisions?.revision == reported.observed.revisions.revision ? .none : .metadata, isOutOfDate: true, problem: problem))
    }

    /// The part that needs no preview: records the facts of pictures whose stored preview shows them, and names the
    /// others. One that has an older preview is shown from it meanwhile, out of date. `again` wants every preview anew.
    func look(_ pictures: [PictureReference], _ observed: [PictureObservation], again: Bool = false) -> (states: [String: PictureState], wanted: [Wanted]) {
        var states: [String: PictureState] = [:], wanted: [Wanted] = []
        for (picture, result) in zip(pictures, observed) {
            let id = picture.id, previous = facts.fact(id)
            let own: PictureObserved
            switch result {
            case .failure(let problem): states[id] = .unavailable(problem, fact: previous); continue
            case .success(let observed): own = observed
            }
            guard own.facts.isUsable else { states[id] = .unavailable(Self.invalid, fact: previous); continue }
            let isHeld = previous.map { store.path($0.digest) != nil } ?? false
            let kept = PictureDigest.kept(from: previous, at: own.revisions)
            if !again, isHeld, let previous, kept != nil {
                let fact = record(id, previous.digest, own.facts, own.revisions)
                states[id] = .shown(.init(fact: fact, previous: previous, change: previous.revisions?.revision == own.revisions.revision ? .none : .metadata))
                continue
            }
            let reported = Reported(picture: picture, observed: own)
            let want = Wanted(reported: reported, isHeld: isHeld, rendering: again ? .always : isHeld && own.revisions.contentRevision != nil ? .never : .fallback,
                              digest: again || isHeld ? nil : kept, again: again)
            wanted.append(want)
            // A refresh the user asked for leaves the preview as it is until the new one is there. The titles are recorded now:
            // the new preview may never come.
            if again, isHeld, let previous, kept != nil {
                let fact = record(id, previous.digest, own.facts, own.revisions)
                states[id] = .shown(.init(fact: fact, previous: previous, change: previous.revisions?.revision == own.revisions.revision ? .none : .metadata))
            }
            else { states[id] = isHeld ? previous.flatMap { outOfDate($0, reported) } ?? .pending(want.provisional) : .pending(want.provisional) }
        }
        return (states, wanted)
    }

    // MARK: Previews

    /// Fetches the previews `look` found wanting and records them. `settled` hears of each picture as it is done, and once
    /// more for one whose first preview another replaced. Cancelling the task keeps what has come.
    func fetch(_ wanted: [Wanted], from provider: PictureProvider, settled: @escaping @Sendable (_ id: String, _ state: PictureState, _ done: Int, _ total: Int) -> Void = { _, _, _, _ in }) async -> [String: PictureState] {
        guard !wanted.isEmpty else { return [:] }
        let run = Run(self, total: wanted.count, settled: settled)
        let folder = staging.appendingPathComponent("previews-" + UUID().uuidString)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        catch {
            for want in wanted { await run.keep(want, "Preview unavailable: " + error.localizedDescription) }
            return await run.states
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        var pending = wanted
        while !pending.isEmpty, !Task.isCancelled {
            var next: [Wanted] = []
            for rendering in [PreviewRendering.fallback, .never, .always] {
                let group = pending.filter { $0.rendering == rendering }
                if group.isEmpty { continue }
                if Task.isCancelled { next += group; continue }
                let byID = Dictionary(group.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
                // `known` is what was just observed: what the library makes is compared with that.
                let pictures = group.map { want in
                    var picture = want.reported.picture
                    picture.known = want.reported.observed.revisions
                    return picture
                }
                await run.begin()
                await provider.previews(of: pictures, rendering: rendering, staging: folder) { id, made in
                    guard let want = byID[id] else { return }
                    await run.take(want, made)
                }
                let left = await run.finish()
                if !Task.isCancelled { for want in group where !left.answered.contains(want.id) { await run.keep(want, "Preview unavailable: The source produced no preview.") } }
                else { next += group.filter { !left.answered.contains($0.id) } }
                next += left.next
                // What changed while its preview was made may have another size or title too.
                next += Task.isCancelled ? left.changed : await observedAgain(left.changed, provider, run)
            }
            pending = next
        }
        for want in pending { await run.keep(want, "Preview unavailable: The preview was cancelled.") }
        return await run.states
    }

    private func observedAgain(_ changed: [Wanted], _ provider: PictureProvider, _ run: Run) async -> [Wanted] {
        guard !changed.isEmpty else { return [] }
        var next: [Wanted] = []
        for (want, result) in zip(changed, await provider.observe(changed.map(\.reported.picture))) {
            switch result {
            case .failure(let problem): await run.settle(want.id, .unavailable(problem, fact: facts.fact(want.id)))
            case .success(let own) where !own.facts.isUsable: await run.settle(want.id, .unavailable(Self.invalid, fact: facts.fact(want.id)))
            case .success(let own):
                var want = want
                want.reported.observed = own
                if want.digest != nil { want.digest = PictureDigest.kept(from: facts.fact(want.id), at: own.revisions) }
                next.append(want)
            }
        }
        return next
    }

    /// The state of one fetch.
    private actor Run {
        let fetch: PictureFetch
        let total: Int
        let settled: @Sendable (String, PictureState, Int, Int) -> Void
        private(set) var states: [String: PictureState] = [:]
        private var changedOnce: Set<String> = []
        private var answered: Set<String> = []
        private var next: [Wanted] = []
        private var changed: [Wanted] = []

        init(_ fetch: PictureFetch, total: Int, settled: @escaping @Sendable (String, PictureState, Int, Int) -> Void) { self.fetch = fetch; self.total = total; self.settled = settled }

        func begin() { answered = []; next = []; changed = [] }
        func finish() -> (answered: Set<String>, next: [Wanted], changed: [Wanted]) { (answered, next, changed) }

        func settle(_ id: String, _ state: PictureState) {
            states[id] = state
            settled(id, state, states.count, total)
        }

        /// No newer preview: the picture keeps the one it has, marked out of date where it is.
        func keep(_ want: Wanted, _ problem: String) {
            let previous = fetch.facts.fact(want.id)
            // Stored a moment ago in this very fetch.
            if want.isHeld, case .shown(var stored)? = states[want.id], !stored.isOutOfDate, stored.fact == previous {
                stored.isRedrawn = false
                return settle(want.id, .shown(stored))
            }
            if want.isHeld, let previous {
                if previous.revisions?.contentKey == want.contentKey { return settle(want.id, .shown(.init(fact: previous, previous: previous, change: .none, problem: problem))) }
                if let state = fetch.outOfDate(previous, want.reported, problem: problem) { return settle(want.id, state) }
            }
            settle(want.id, .unavailable(PictureProblem(state: .unreadable, text: problem), fact: previous))
        }

        func take(_ want: Wanted, _ made: PictureMade) async {
            answered.insert(want.id)
            let file: PictureFile
            switch made {
            case .deferred: return keep(want, "Preview unavailable: The source has no preview of this photo now.")
            case .unavailable(let problem):
                // A preview asked for anew only to be sure, or on request, is no reason to lose the one there is.
                if want.rendering == .always, want.isHeld, problem.state == .unreadable { return keep(want, problem.text) }
                return settle(want.id, .unavailable(problem, fact: fetch.facts.fact(want.id)))
            case .file(let own): file = own
            }
            defer { unlink(file.file.path) }
            var want = want
            if file.before != file.after {
                want.reported.observed.revisions = file.after
                // Asked for once more.
                if changedOnce.insert(want.id).inserted { changed.append(want) } else { keep(want, "Preview unavailable: The photo changed while its preview was made.") }
                return
            }
            // What changed is told from before this fetch, not from a preview it stored a moment ago and replaces now.
            let recorded = fetch.facts.fact(want.id), first = want.first ?? recorded
            want.first = .some(first)
            let own = want.reported.observed
            let kept = PictureDigest.kept(from: first, at: file.after) == want.digest ? want.digest : nil
            let moved = recorded?.revisions.map { $0.contentKey != file.after.contentKey } ?? false
            do {
                let store = fetch.store, isHeld = want.isHeld, held = want.isHeld ? recorded?.digest : nil
                enum Read { case provisional, stale, preview(Data, digest: String, isSmall: Bool) }
                let read = try await fetch.work.run(priority: 2) { () -> Read in
                    let input = try Data(contentsOf: file.file)
                    var isSmall = false
                    if file.kept, let size = PicturePreview.pixelSize(input) {
                        let long = max(size.width, size.height)
                        if !file.sized, long > PictureFetch.largestKept { return .provisional }
                        isSmall = long < min(PictureFetch.smallestKept, max(own.facts.width, own.facts.height))
                    }
                    let bytes = try PicturePreview.compact(input), digest = PictureDigest.minted(for: bytes)
                    // Other content and the picture there was: the library may have kept the one from before the edit. Its
                    // stored preview may be another encoder's, so equal digests alone do not tell.
                    if file.kept, moved, let held, digest == held || store.bytes(held).map({ PicturePreview.looksSame($0, bytes) }) == true { return .stale }
                    return .preview(bytes, digest: digest, isSmall: isSmall)
                }
                switch read {
                case .provisional:
                    if want.isHeld { keep(want, "Preview unavailable: The source answered with a provisional picture.") }
                    want.rendering = .always
                    next.append(want)
                case .stale:
                    keep(want, "Preview unavailable: The source still shows the photo before its latest edit.")
                    want.rendering = .always
                    next.append(want)
                case .preview(let bytes, let own, let isSmall):
                    let digest = kept ?? own
                    // One that a sync brought meanwhile is as good, and the others have it.
                    let isRedrawn = try await fetch.work.run(priority: 2) {
                        let stored = store.bytes(digest)
                        if stored == bytes || stored != nil && kept != nil && !isHeld { return false }
                        try store.put(digest, bytes)
                        return true
                    }
                    let fact = fetch.record(want.id, digest, want.reported.observed.facts, file.after)
                    let change: PictureState.Change = first?.digest != digest ? .content : first?.revisions?.revision == file.after.revision ? .none : .metadata
                    settle(want.id, .shown(.init(fact: fact, previous: first, change: change, isRedrawn: isRedrawn)))
                    // Too small to lay out by: shown until one made from the photo replaces it.
                    if isSmall { want.isHeld = true; want.rendering = .always; next.append(want) }
                }
            } catch {
                want.isHeld = false
                keep(want, "Preview unavailable: " + error.localizedDescription)
            }
        }
    }
}
