import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules
import ImageFlowConcurrency

/// Syncs one open book with a remote (`decideAndSync` of desktop/sync-engine.ts), whenever it is asked to: who asks, and when, is not its business.
///
/// It goes in steps. Each looks at the saved book and at the commits of the remote anew, decides (`SyncDecision`), and does one thing: sends a version, takes one in, or
/// joins two. So whatever happens between two steps, an edit or a push of another Mac, the next one sees it, and a sync that was cut off anywhere is gone on with by
/// the next. What the steps write, and what a crash leaves after each, is in docs/development/native/sync.md.
///
/// - `Push.swift`: a version of this Mac goes to the remote.
/// - `Pull.swift`: a version is downloaded, checked and handed to `BookSession.takeIn`.
/// - `Merge.swift`: versions are joined, or a `SyncDivergence` says what cannot be.
///
/// **Nothing is sent that would leave out what the remote has, and nothing here is written over that is nowhere else.** A commit names as its parents only versions
/// that it has in it, or that were kept as a book of their own. This Mac's version goes under one of the remote's only when that has it in it, or it lies beside the book as a copy.
public actor SyncEngine {
    public struct Options: Sendable {
        /// This Mac, as the user knows it: it is written beside originals that it is the first to send.
        public var mac: String?
        /// Whose remote it is, for the record of a book that begins to sync (`SyncRecord.account`).
        public var account: String?
        public var now: @Sendable () -> Date = { Date() }
        /// Whether `sync` and the others move the originals, too, before they return. Else they return once the book has synced, and `moveOriginals` does the rest, which can take
        /// hours: whoever schedules syncs can have the next edit synced meanwhile.
        public var movesOriginals = true
        /// How long a version waits for what the user has open, before `SyncEngineError.heldBack`; nil for as long as it takes.
        public var patience: Duration?
        public init(mac: String? = nil) { self.mac = mac }
    }
    let session: BookSession, remote: SyncRemote, pictures: (any SyncPictures)?, templates: TemplateTransfer?, options: Options

    let turns = Turns()
    public internal(set) var status = SyncStatus()
    private var listeners: [UUID: AsyncStream<SyncStatus>.Continuation] = [:]

    /// Snapshots that were read or sent, by digest: the last few.
    private var snapshots: [(digest: String, blob: StateBlob)] = []
    /// Copies of this Mac's version, checked, by its state revision.
    var copies: [String: URL] = [:]
    /// The versions that this engine has kept beside the book, also in a sync that failed after that.
    public var conflictCopies: [URL] { copies.values.sorted { $0.path < $1.path } }
    /// What `finished` leaves for when the next sync may begin (`moveOriginals`).
    var originalsDue: (local: LocalBook, blob: StateBlob, tip: CommitHeader)?
    var isMovingOriginals = false, fetching = 0
    /// Whether a sync of this engine got as far as the originals, and none of the version last synced were left. Until then nobody knows: some may be left from an earlier launch.
    public private(set) var hasSentOriginals = false
    /// What the latest version names and the remote lacks, while this Mac has others in their place: previews, by the digest of the picture, and the cover. The next sync names those.
    var lostPreviews: [String: String] = [:], lostCover: String?
    /// The commit after which previews that are stored may be others than the version names (`checkPreviews`): the one last synced when that was looked at last. Previews that this Mac
    /// sent or took since are right, as are those stored at the times in `checkedPreviews`.
    var previewsCheckedAt: String?, rightPreviews: Set<BlobKey> = [], checkedPreviews: [BlobKey: Date] = [:]
    /// While previews are fetched: those that the remote does not have.
    var previewsLacking = 0
    /// What `sync.json` is still to say of this Mac's originals, by photo.
    var unnoted: [String: OriginalNote] = [:]
    /// The originals that versions of the book name, as far as these snapshots say.
    var namedOriginals: Set<String> = [], searched: Set<String> = []
    let originalTurns = Turns()
    /// Done once, before the first originals are sent: what an app that ended has left goes.
    var sweepsClones: (@Sendable (_ book: URL) -> Void)? = { UploadClones.sweep($0) }
    /// How often a long upload makes sure that the book still syncs with this remote.
    var looksEvery = Duration.seconds(30)
    /// During one sync: what versions have in common that are the past of both sides of a merge, by their IDs; and texts that merges have joined, by digest.
    var bases: [[String]: BookVersion] = [:], joinedTexts: [String: Data] = [:]
    /// The divergence found last.
    var lastDivergence: SyncDivergence?
    /// The state of the session that is the version last synced, as far as this engine has compared them.
    var syncedState: BookRevision?
    /// The divergence that was decided last in a run that failed after the book, or the remote, had taken that in: there is nothing left to decide of it, though its outcome was lost.
    public private(set) var decided: SyncDivergence.ID?
    /// Whether a version of the book on the remote is in the newest format, as the step has found it. Then every version that this Mac makes of it is, too: ImageFlow 1.1 cannot go on with it.
    var isConverted = false
    /// Take every file of a version from the remote, also one that seems to be here.
    var stagesAll = false

    public init(_ session: BookSession, _ remote: SyncRemote, pictures: (any SyncPictures)? = nil, templates: (any SyncTemplateBundles)? = nil, options: Options = Options()) {
        (self.session, self.remote, self.pictures, self.templates, self.options) = (session, remote, pictures, templates.map(TemplateTransfer.init), options)
    }

    // MARK: - What the app asks for

    /// The same whether the user asked for it or not.
    @discardableResult
    public func sync() async throws -> SyncOutcome { try await run(.sync) }

    /// From now on the book syncs with this remote, on this Mac. One that synced with another remote does not begin here: its history is there (`off(.otherRemote)`).
    @discardableResult
    public func start() async throws -> SyncOutcome {
        // Not in the middle of a sync, which goes by the record as it found it.
        try await turns.wait(for: "")
        do {
            defer { turns.end("") }
            let record = try await session.syncRecord(), identity = try await remote.identity()
            guard record.remoteID == identity || !record.hasHistory else { return SyncOutcome(.off(.otherRemote)) }
            try await session.change(syncRecord: .start(remoteID: identity, account: options.account))
        }
        return try await run(.sync)
    }
    /// The same for a book whose history is elsewhere, or was deleted: what it synced before is forgotten here, stays where it is, and this Mac's version is the first of a new
    /// history. `asAnotherBook`: with a new `bookId`, as this remote takes nothing more for one that was deleted.
    ///
    /// The record comes first. After a crash in between the book finds that it was deleted, as before, and the user is asked again.
    @discardableResult
    public func startAnew(asAnotherBook: Bool) async throws -> SyncOutcome {
        let identity = try await remote.identity()
        try await turns.wait(for: "")
        do {
            defer { turns.end("") }
            do { try await session.change(syncRecord: .startAnew(remoteID: identity, account: options.account)) } catch BookError.unfinishedSync { throw SyncEngineError.halfUpdated }
            if asAnotherBook { try await session.becomeAnotherBook() }
            (lastDivergence, syncedState, originalsDue, hasSentOriginals) = (nil, nil, nil, false)
            (lostPreviews, lostCover, previewsCheckedAt, rightPreviews, checkedPreviews) = ([:], nil, nil, [], [:])
            (unnoted, namedOriginals, searched) = ([:], [], [])
        }
        return try await run(.sync)
    }
    /// The book no longer syncs on this Mac. It stays as it is, on the remote too, and `start` goes on from here. A sync that is under way is waited for: whoever does not want that
    /// cancels it before (`SyncScheduler.turnOff`).
    public func stop() async throws {
        try await turns.wait(for: "")
        defer { turns.end("") }
        try await session.change(syncRecord: .stop)
    }
    /// Deletes the book from the remote, for every Mac, and stops its sync here. The books on the Macs stay, each with the originals it has: what is only on the remote is gone, so the
    /// app asks before, and offers `fetchOriginals`. After `deletionFailed(started: true)` it is called again to finish; when nothing was deleted, the book syncs as before.
    ///
    /// `after`: what the user was told before. If the remote has more by now that this Mac does not have, nothing is done (`warningOutdated`). A book whose record is of another remote is
    /// only deleted there, as the warning said (`SyncDeletionWarning.isSyncedHere`).
    @discardableResult
    public func deleteFromRemote(after warning: SyncDeletionWarning? = nil) async throws -> BookTombstone {
        try await turns.wait(for: "")
        defer { turns.end("") }
        let record = try await session.syncRecord()
        if let warning {
            guard try await warning.covers(deletionWarning()) else { throw SyncEngineError.warningOutdated }
            if !warning.isSyncedHere, let bookID = await session.bookID { return try await remote.deleteBook(bookID, now: options.now()) }
        }
        guard let remoteID = record.remoteID, record.hasHistory, let bookID = await session.bookID, try await remote.identity() == remoteID else { throw SyncEngineError.notSynced }
        // First, so that no sync after a crash takes what is left on the remote for a version to go on with.
        try await session.change(syncRecord: .stop)
        do { return try await remote.deleteBook(bookID, now: options.now()) } catch SyncRemoteError.deletionFailed(started: false, let reason) {
            if record.isEnabled != false { try await session.change(syncRecord: .start(remoteID: remoteID, account: record.account)) }
            throw SyncRemoteError.deletionFailed(started: false, reason: reason)
        }
    }

    /// Joins the versions of a divergence with the user's choices. `keepingCopy`: this Mac's version is kept beside the book first. If the book or the remote has
    /// changed since, or a conflict has no choice, nothing is done and the outcome has the divergence as it is now.
    @discardableResult
    public func resolve(_ divergence: SyncDivergence.ID, choices: MergeChoices, keepingCopy: Bool = false) async throws -> SyncOutcome {
        try await run(.resolve(divergence, choices, keepingCopy: keepingCopy))
    }
    /// Keeps this Mac's version as a book of its own beside this one, and makes this one the version of the remote: `version`, if there are several. The others of the remote
    /// are joined with that then, or the outcome is a divergence about them. Those that no merge can join with it are kept beside the book like this Mac's.
    @discardableResult
    public func keepBoth(_ divergence: SyncDivergence.ID, goingOnWith version: SyncDivergence.Version.ID? = nil) async throws -> SyncOutcome {
        try await run(.keepBoth(divergence, version))
    }

    /// A pull that was given up when the book was opened, as the user has to be told once.
    public func openNotice() async throws -> SyncRecord.Abandoned? { try await session.syncRecord().abandoned.flatMap { $0.atOpen == true ? $0 : nil } }
    public func openNoticeWasShown() async throws { try await session.change(syncRecord: .toldOfAbandoned) }

    /// Whether the remote has this book, or had it (`BookQuestion.Kind.unseen`).
    public static func isKnown(_ bookID: String, to remote: SyncRemote) async throws -> Bool {
        if try await !remote.commits(bookID).isEmpty { return true }
        return try await remote.deletionMarker(bookID) != nil
    }

    /// The status, now and whenever it changes.
    public func statuses() -> AsyncStream<SyncStatus> {
        let (stream, listener) = AsyncStream<SyncStatus>.makeStream(bufferingPolicy: .bufferingNewest(1)), id = UUID()
        listener.yield(status)
        listeners[id] = listener
        listener.onTermination = { [weak self] _ in Task { await self?.forget(id) } }
        return stream
    }
    private func forget(_ id: UUID) { listeners[id] = nil }
    func tell() { for listener in listeners.values { listener.yield(status) } }

    // MARK: - Steps

    enum Request {
        case sync, resolve(SyncDivergence.ID, MergeChoices, keepingCopy: Bool), keepBoth(SyncDivergence.ID, SyncDivergence.Version.ID?)
        /// The rest of `keepBoth`: the book is this version now, as the user chose, and what else the remote has is to give way.
        case goOn(with: String)
        /// Says what a sync would do (`look`).
        case look
        var isLook: Bool { if case .look = self { return true }; return false }
        /// Nothing was decided yet.
        var asksOnly: Bool { if case .sync = self { return true }; return isLook }
        /// The divergence that a decision is about.
        var decides: SyncDivergence.ID? {
            switch self {
            case .resolve(let id, _, _), .keepBoth(let id, _): return id
            case .sync, .goOn, .look: return nil
            }
        }
        /// The user has just said what is to become of the versions.
        var isDecision: Bool { decides != nil }
    }
    enum Step { case again, done(SyncOutcome.Result) }

    private func run(_ request: Request) async throws -> SyncOutcome {
        var (outcome, due) = try await runInTurn(request)
        guard options.movesOriginals, let due else { return outcome }
        originalsDue = nil
        await moveOriginals(due.local, due.blob, due.tip, &outcome)
        noteOriginals(outcome)
        status.outcome = outcome
        tell()
        return outcome
    }
    /// Without `Options.movesOriginals`: moves the originals of the version last synced, beside any sync. The answer has what is left, and `replacedOriginals`; it is nil when there is
    /// nothing to do since the last call, or the last call is not over.
    public func moveOriginals() async -> SyncOutcome? {
        guard !isMovingOriginals, let due = originalsDue else { return nil }
        originalsDue = nil
        var moved = SyncOutcome()
        await moveOriginals(due.local, due.blob, due.tip, &moved)
        noteOriginals(moved)
        if var outcome = status.outcome {
            (outcome.originalsLeft, outcome.replacedOriginals) = (moved.originalsLeft, moved.replacedOriginals)
            if let error = moved.leftError { outcome.leftError = error }
            status.outcome = outcome
        }
        tell()
        return moved
    }
    private func noteOriginals(_ moved: SyncOutcome) {
        // A later version may have come meanwhile.
        hasSentOriginals = originalsDue == nil && moved.originalsLeft == 0 && moved.leftError == nil && !Task.isCancelled
    }
    /// Whether the book has changed on this Mac since its last sync, or never synced: asks nothing of the remote.
    public func hasEdits() async throws -> Bool {
        try await turns.wait(for: "")
        defer { turns.end("") }
        guard let synced = try await session.syncRecord().lastSynced else { return true }
        let local = try await localBook(), isEdited = !local.isNamed(by: synced.bookStateRevision) || local.observed.areAhead(of: synced.synced)
        if !isEdited { syncedState = local.saved.revision } else if syncedState == local.saved.revision { syncedState = nil }
        return isEdited
    }
    /// Whether the book is just what was synced last, with what is not saved yet: compares nothing else, waits for no sync, and saves nothing. False also when nobody has looked since something was
    /// done and undone.
    public func isAsSynced() async -> Bool {
        let now = await session.current.snapshot.revision
        return now == syncedState
    }
    private func runInTurn(_ request: Request) async throws -> (SyncOutcome, (local: LocalBook, blob: StateBlob, tip: CommitHeader)?) {
        // One at a time: two would each send what the other sends.
        try await turns.wait(for: "")
        defer { turns.end("") }
        status.isRunning = true
        tell()
        defer {
            status.isRunning = false
            tell()
        }
        originalsDue = nil
        do {
            let outcome = try await steps(request)
            (status.outcome, status.error) = (outcome, nil)
            if case .diverged(let divergence) = outcome.result { lastDivergence = divergence } else { lastDivergence = nil }
            if originalsDue != nil { hasSentOriginals = false }
            return (outcome, originalsDue)
        } catch {
            if !(error is CancellationError) { status.error = error }
            throw error
        }
    }

    private func steps(_ request: Request) async throws -> SyncOutcome {
        var outcome = SyncOutcome()
        do { return try await steps(request, &outcome) } catch {
            if !outcome.pulled.isEmpty, let id = request.decides { decided = id }
            throw error
        }
    }
    private func steps(_ first: Request, _ outcome: inout SyncOutcome) async throws -> SyncOutcome {
        var request = first
        (stagesAll, bases, joinedTexts) = (false, [:], [:])
        for _ in 0..<10 {
            try Task.checkCancellation()
            do {
                guard case .done(let result) = try await step(&request, &outcome) else { continue }
                outcome.result = result
                return outcome
            } catch BookError.syncStuck(let cause) {
                outcome.result = .stuck(cause)
                return outcome
            } catch let error as SyncStoreError where error.kind == .digestMismatch {
                // A file changed while it was sent. Nothing refers to what was stored.
                continue
            }
        }
        throw SyncEngineError.neverAtRest
    }

    func step(_ request: inout Request, _ outcome: inout SyncOutcome) async throws -> Step {
        let isLook = request.isLook
        if !isLook { try await writeNotes() }
        let record = try await session.syncRecord()
        guard record.isEnabled != false else { return .done(.off(.stopped)) }
        guard let remoteID = record.remoteID else { return .done(.off(record.hasHistory ? .otherRemote : .neverStarted)) }
        guard try await (isLook ? remote.readIdentityIfAny() : remote.identity()) == remoteID else {
            // Of a start elsewhere that never came to a version, nothing is there.
            return .done(.off(record.hasHistory ? .otherRemote : .neverStarted))
        }
        if let question = await session.question { return .done(.question(question)) }

        // To read the book would finish it.
        if isLook, let problem = await session.unfinishedPull {
            if case .syncStuck(let cause) = problem { return .done(.stuck(cause)) }
            return .done(.stuck(problem))
        }
        let local = try await localBook()
        var synced = record.lastSynced
        if previewsCheckedAt == nil { previewsCheckedAt = synced?.commitId }
        if let bookID = synced?.bookId, bookID.lowercased() != local.id { return .done(.off(.otherRemote)) }
        let commits = try await remote.commits(local.id), tips = CommitHeader.tips(of: commits)
        isConverted = commits.contains { $0.bookFormat != nil }
        // Commits go first when a book is deleted, so without any the marker says whether it was.
        if let deletion = commits.isEmpty ? try await remote.deletionMarker(local.id) : try await remote.tombstone(local.id) { return .done(.deleted(at: deletion.deletedAt)) }
        if isLook { synced = try await lookAtSent(remoteID, synced, commits, tips, local) } else if try await settleSent(remoteID, synced, commits, tips, local, request, &outcome) { return .again }

        if Self.isArriving(tips, commits) { return .done(.remoteBehind) }

        if let abandoned = record.abandoned, synced == nil {
            // The book may be half of one version and half of another. It is never sent as the first version of a book the remote does not have (yet).
            guard let tip = tips.last else { return .done(.remoteBehind) }
            // It is just what the pull made of it, and what it was before is on the remote.
            if tips.count == 1, abandoned.bookStateRevision.map(local.isNamed) == true {
                if isLook { throw WouldWrite(look: .takes) }
                _ = try await pull(tip, local, nil, &outcome)
                return .again
            }
        }

        if isConverted, local.state.isLegacy, !hasOnly(local, synced, tips) {
            guard await session.mayConvert else { return .done(.convertedElsewhere) }
            // The user has said so before, and older manifests have come back.
            if isLook { throw WouldWrite(look: .settlesFirst) }
            guard try await session.convertAsAccepted() else { return .done(.convertedElsewhere) }
            return .again
        }
        if let last = synced, let caughtUp = await caughtUp(local, last) {
            synced = caughtUp
            if !isLook { try await session.change(syncRecord: .synced(caughtUp)) }
        }
        let knowsMore = synced.map { local.observed.areAhead(of: $0.synced) } ?? false
        let decision = SyncDecision.make(isPullInProgress: false, tips: tips, commits: commits, lastSynced: synced?.synced, isNamed: local.isNamed, isAhead: knowsMore)
        if isConverted, local.state.isLegacy {
            switch decision {
            case .push(let tip), .inSync(let tip):
                // Nothing of it was changed here, so it is that version in the newest format. What this Mac knows of the photos goes after that.
                if isLook { throw WouldWrite(look: .takes) }
                _ = try await pull(tip, local, synced, &outcome)
                return .again
            default: break
            }
        }
        if isLook {
            switch decision {
            case .initialPush, .push: throw WouldWrite(look: .sends)
            case .adopt, .fastForward: throw WouldWrite(look: .takes)
            case .inSync: throw WouldWrite(look: .inSync)
            case .resume, .remoteBehind, .diverged: break
            }
        }
        switch decision {
        case .resume: throw BookError.unfinishedSync
        case .remoteBehind: return .done(.remoteBehind)
        case .initialPush: return try await push(local, following: [], remoteID, synced, &outcome)
        case .adopt(let tip), .fastForward(let tip, _):
            _ = try await pull(tip, local, synced, &outcome)
            return .again
        case .push(let tip):
            try await checkTemplate(local, synced)
            if try await putBackMissing(local, synced, &outcome) { return .again }
            return try await push(local, following: [tip], remoteID, synced, &outcome)
        case .inSync(let tip):
            let blob = try await snapshot(tip).blob
            let cover = Self.cover(of: local)?.digest, isLost = lostCover != nil && lostCover == tip.coverDigest
            let coverIsAhead = cover != nil && cover != tip.coverDigest && (isLost || Self.lacksCover(tip, commits))
            if coverIsAhead { return try await push(local, following: [tip], remoteID, synced, &outcome) }
            if await isAhead(local, of: blob) { return try await push(local, following: [tip], remoteID, synced, &outcome) }
            try await noteArrived(local, synced)
            return await finished(local, blob, tip, &outcome)
        case .diverged(let tips):
            try await checkTemplate(local, synced)
            if isLook { if try await withMissing(local, synced) != nil { throw WouldWrite(look: .settlesFirst) } } else if try await putBackMissing(local, synced, &outcome) { return .again }
            return try await join(tips, commits, local, remoteID, synced, &request, &outcome)
        }
    }

    /// Whether a book that nobody has converted here has nothing that the remote lacks: it is as it was last synced, or just the one version that is there.
    private func hasOnly(_ local: LocalBook, _ synced: SyncedRecord?, _ tips: [CommitHeader]) -> Bool {
        if let synced, local.isNamed(by: synced.bookStateRevision) { return true }
        return (synced == nil || tips.count == 1) && tips.contains { local.isNamed(by: $0.bookStateRevision) }
    }
    /// Whether a commit is lacking that may lie between these versions: they look like several while one follows the other. What is lacking behind all of them does not matter.
    static func isArriving(_ tips: [CommitHeader], _ commits: [CommitHeader]) -> Bool {
        guard tips.count > 1 else { return false }
        let (listed, history) = (Set(commits.map(\.commitID)), CommitHistory(commits.map(\.commit)))
        let gaps = commits.filter { !listed.isSuperset(of: $0.parents) }
        return gaps.contains { gap in !tips.allSatisfy { history.isAncestor(ExactString(gap.commitID), of: ExactString($0.commitID)) } }
    }
    /// A template whose folder is gone was moved or not copied, rather than deleted file by file; on every other Mac it would go, too.
    private func checkTemplate(_ local: LocalBook, _ synced: SyncedRecord?) async throws {
        func hasTemplate(_ content: JObject) -> Bool { content.keys.contains { $0.hasPrefix("template/") } }
        guard let synced, !hasTemplate(local.state.content), hasTemplate(try await snapshot(synced.stateDigest, of: local.id).content) else { return }
        throw SyncEngineError.templateMissing
    }

    // MARK: - Reading

    func localBook() async throws -> LocalBook {
        let here = await pictures?.here() ?? SyncPicturesHere()
        let saved: SavedBook
        do { saved = try await session.savedBook(ownedFiles: LocalBook.ownedFiles) } catch BookError.unfinishedSync {
            // A pull of the session's own that lacks a staged file. The session has tried what it can.
            guard let lost = try await session.lostFiles(), try await Self.fetch(lost, from: remote) else { throw BookError.syncStuck(.unfinishedSync) }
            saved = try await session.savedBook(ownedFiles: LocalBook.ownedFiles)
        }
        guard let id = await session.bookID else { throw BookError.readOnly }
        return try LocalBook(saved, id: id, pictures: here)
    }

    /// The snapshot of a commit, checked against its digest and the revision the commit names; and that revision, in the form a Mac computes it.
    func snapshot(_ header: CommitHeader) async throws -> (blob: StateBlob, revision: String) {
        let blob = try await snapshot(header.stateDigest, of: header.bookID)
        return (blob, try blob.revision(for: header))
    }
    func snapshot(_ digest: String, of bookID: String) async throws -> StateBlob {
        if let known = snapshots.first(where: { $0.digest == digest }) { return known.blob }
        let blob = try await Self.snapshot(digest, of: bookID, from: remote)
        remember(blob, digest)
        return blob
    }
    private static func snapshot(_ digest: String, of bookID: String, from remote: SyncRemote) async throws -> StateBlob {
        do {
            guard let bytes = try await remote.blob(.content(bookID, digest: digest)) else { throw SyncFormatError.incomplete }
            return try StateBlob.read(Array(bytes), digest: digest)
        } catch SyncRemoteError.damaged { throw SyncFormatError.incomplete }
    }
    func remember(_ blob: StateBlob, _ digest: String) {
        snapshots.removeAll { $0.digest == digest }
        snapshots.append((digest, blob))
        if snapshots.count > 6 { snapshots.removeFirst() }
    }

    // MARK: - A pull that lacks a staged file

    /// For a book that does not open as a pull of this Mac's own was cut off and a staged file is gone: gets from the remote what is lacking. True when all is there: the book
    /// opens then. False for any other book, and when something was lost that only a merge on this Mac had.
    public static func fetchLostFiles(of folder: URL, locations: BookLocations, from remote: SyncRemote) async throws -> Bool {
        guard let lost = try await BookSession.lostFiles(of: folder, locations: locations) else { return false }
        return try await fetch(lost, from: remote)
    }
    private static func fetch(_ lost: LostFiles, from remote: SyncRemote) async throws -> Bool {
        guard let bookID = lost.version.bookId else { return false }
        try FileManager.default.createDirectory(at: lost.staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var isWhole = true
        let manifests = Set([lost.project, lost.photos].compactMap { $0 })
        for digest in lost.digests.subtracting(manifests) {
            if try await !remote.download(.content(bookID, digest: digest), to: lost.staging.appendingPathComponent(digest)) { isWhole = false }
        }
        guard !manifests.isEmpty else { return isWhole }
        // They are made again as the pull made them. Only what comes out the same is of use.
        guard let here = lost.here else { return false }
        let version = try await snapshot(lost.version.stateDigest, of: bookID, from: remote).book
        // A version of formats 1 to 7 may have been taken in converted. Earlier builds did not keep the order of the files here, and the pull may be of one.
        let versions = version.isLegacy ? [version, version.converted()] : [version]
        let made = try versions.flatMap { version in try [true, false].map { try SyncedSnapshot(version, keepsOrder: $0).manifests(project: here.project, photos: here.photos) } }
        for (digest, bytes) in [(lost.project, made.map(\.project)), (lost.photos, made.map(\.photos))] {
            guard let digest else { continue }
            if let same = bytes.first(where: { SyncDigest.of($0) == digest }) { try await BookSession.stage(same, as: digest, in: lost.staging) } else { isWhole = false }
        }
        return isWhole
    }
}

extension SyncOutcome {
    init(_ result: Result) { self.result = result }
}
extension SyncRecord {
    /// Something on a remote belongs to this book.
    var hasHistory: Bool { lastSynced != nil || abandoned != nil }
}
