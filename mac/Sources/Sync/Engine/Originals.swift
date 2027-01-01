import Foundation
import ImageFlowBook
import ImageFlowBookCore
import Synchronization

/// What came of `SyncEngine.fetchOriginals`. The photos are given by ID.
public struct FetchedOriginals: Sendable {
    /// One that a version names and that the remote does not have yet: the Mac that has it is still to send it.
    public struct Missing: Equatable, Sendable {
        public let photo: String
        /// The Mac that named it, and when, if that is known.
        public let mac: String?, since: Date?
    }
    /// Those now in `photos/`, also where an older version was before.
    public internal(set) var placed: [String] = []
    public internal(set) var notArrived: [Missing] = []
    /// At their place is another file, which is this Mac's own. It was not touched.
    public internal(set) var keptOther: [String] = []
    /// What failed, and why for the last of them. Trying again goes on with what was downloaded.
    public internal(set) var left: [String] = [], leftError: (any Error)?
    public var leftBecause: String? { leftError?.localizedDescription }
}
public struct SyncProgress: Equatable, Sendable {
    public let done: Int, total: Int
}

/// What `localDigests` is to say of a photo, if it still says `before`; `now` is nil for a file that was never synced.
struct OriginalNote: Equatable, Sendable { let before: String?, now: String? }

/// The originals of a copy that the book it was made from has on the same remote.
struct CopiedOriginals: Sendable {
    let photos: [String: OriginalBlob]
    private let keys: [String: BlobKey]
    /// Leaves out what no key can be made of. nil when nothing is left.
    init?(_ source: SyncRecord.CopySource, for bookID: String) {
        guard source.bookId.lowercased() != bookID.lowercased() else { return nil }
        var photos: [String: OriginalBlob] = [:], keys: [String: BlobKey] = [:]
        for (id, original) in source.originals {
            guard let key = try? BlobKey.original(source.bookId.lowercased(), digest: original.digest, ext: original.ext) else { continue }
            photos[id] = OriginalBlob(digest: original.digest, ext: original.ext)
            keys[original.digest + original.ext] = key
        }
        guard !photos.isEmpty else { return nil }
        (self.photos, self.keys) = (photos, keys)
    }
    /// Where the other book has it.
    func key(of original: OriginalBlob) -> BlobKey? { keys[original.digest + original.ext] }
}

/// The originals follow the book: a commit names them, and they are sent once it is there. What is still to be sent or fetched is never written down, but seen each time from the
/// version last synced, a listing of the remote, and the files of `photos/`. So whatever cuts it off, the next time goes on.
extension SyncEngine {
    /// `file`: nil when this Mac has only a preview. `from`: where the book that this one is a copy of has it.
    private struct ToSend: Sendable { let key: BlobKey, file: URL?, original: OriginalBlob; var from: BlobKey? }

    func copiedOriginals(_ bookID: String) async throws -> CopiedOriginals? { try await session.syncRecord().copySource.flatMap { CopiedOriginals($0, for: bookID) } }

    /// After the book itself has synced, and without holding up the next sync: this Mac's originals go up, then what a clean-up took from under a push, and versions of
    /// originals that other Macs have replaced are replaced here. An error is in the outcome, and what is left is for the next sync.
    func moveOriginals(_ local: LocalBook, _ blob: StateBlob, _ tip: CommitHeader, _ outcome: inout SyncOutcome) async {
        var wanted: [String: ToSend] = [:]
        // Without it what is here is uploaded, and the rest comes with a later sync.
        let copied = try? await copiedOriginals(local.id)
        for (id, original) in blob.originals.entries {
            // An older version than the one that is named is not sent, nor is one that was replaced since.
            let file = local.pictures.files[id].flatMap { $0.digest == original.digest ? $0.url : nil }, from = copied?.key(of: original)
            guard file != nil || from != nil, let key = try? BlobKey.original(local.id, digest: original.digest, ext: original.ext) else { continue }
            wanted[key.key] = ToSend(key: key, file: file ?? wanted[key.key]?.file, original: original, from: from)
        }
        // One sync at a time does this. Another says what it leaves.
        guard !isMovingOriginals else {
            for item in wanted.values where item.file != nil {
                if await !remote.lists(item.key) { outcome.originalsLeft += 1 }
            }
            return
        }
        isMovingOriginals = true
        defer {
            isMovingOriginals = false
            status.originals = nil
        }
        sweepsClones?(local.saved.folder)
        sweepsClones = nil
        let areAllThere = await send(wanted.values.sorted { $0.key.key < $1.key.key }, of: local.id, &outcome)
        // From here on the copy is a book like any other. If that is not written down, the next sync finds everything there.
        if areAllThere, copied != nil { try? await session.change(syncRecord: .tookOriginals) }
        guard !Task.isCancelled else { return }
        await sendLostPreviews(local, blob, tip, &outcome)
        await sendLostCover(local, tip, &outcome)
        do {
            let fetched = try await fetch(.older, only: nil, progress: nil)
            outcome.replacedOriginals = fetched.placed
            if let because = fetched.leftError { outcome.leftError = because }
        } catch { outcome.leftError = error }
    }

    /// The keys of a part of the book that are on the remote now. Asked each time, since another Mac may have cleaned up.
    func there(_ keys: [BlobKey], _ bookID: String, _ folder: BookFolder) async throws -> Set<String> { Set(try await stored(keys, bookID, folder).keys) }
    /// The same with the time the store got them.
    private func stored(_ keys: [BlobKey], _ bookID: String, _ folder: BookFolder) async throws -> [String: Date] {
        // Over a store with a change feed the sync has just brought the index up to date.
        var known: [String: Date] = [:]
        for key in keys {
            guard let object = await remote.listed(key) else { return Dictionary(try await remote.objects(bookID, in: folder).map { ($0.key, $0.lastModified) }) { one, _ in one } }
            known[key.key] = object.lastModified
        }
        return known
    }

    /// False when one is still to be sent or copied.
    private func send(_ all: [ToSend], of bookID: String, _ outcome: inout SyncOutcome) async -> Bool {
        guard !all.isEmpty else { return true }
        var missing: [ToSend] = [], waits = false
        do {
            let there = try await there(all.map(\.key), bookID, .originals)
            missing = all.filter { !there.contains($0.key.key) }
            if let source = missing.lazy.compactMap(\.from).first?.bookID {
                // Its own Mac may not have sent it yet, or it was deleted there. What is here is uploaded then, and what is not waits for a later sync: this Mac has nothing to send.
                let has = try await self.there(missing.compactMap(\.from), source, .originals)
                for index in missing.indices { if let from = missing[index].from, !has.contains(from.key) { missing[index].from = nil } }
                waits = missing.contains { $0.file == nil && $0.from == nil }
                missing.removeAll { $0.file == nil && $0.from == nil }
            }
        } catch {
            (outcome.originalsLeft, outcome.leftError) = (all.count { $0.file != nil }, error)
            return false
        }
        guard !missing.isEmpty else { return !waits }
        let remoteID = await remote.knownIdentity
        let (left, because) = await each(missing, progress: { [weak self] in await self?.tell(originals: $0) }, before: { [remote] in
            // It can take hours. A book that was deleted meanwhile, or another remote in its place, gets nothing more.
            guard try await remote.identity() == remoteID, try await remote.tombstone(bookID, .fresh) == nil else { throw SyncRemoteError.bookDeleted }
        }) { [session, remote, originalTurns] item in
            if let from = item.from, try await remote.copy(from, toBook: bookID) { return }
            // The store compares the digest: a file that was replaced since is one for the next sync.
            if let file = item.file { try await remote.put(item.key, .file(file), sha256: item.original.digest); return }
            guard let from = item.from else { return }
            // The store cannot copy, and this Mac keeps only previews: down from the one book, up into the other.
            let digest = item.original.digest, staged = try await session.originalsFolder().appendingPathComponent(digest)
            try await originalTurns.wait(for: digest)
            defer { originalTurns.end(digest) }
            try await Self.stage(item.original, from.bookID, at: staged, nil, remote)
            defer { try? FileManager.default.removeItem(at: staged) }
            try await remote.put(item.key, .file(staged), sha256: digest)
        }
        outcome.originalsLeft = left.count
        if let because { outcome.leftError = because }
        return left.isEmpty && because == nil && !waits
    }

    /// Does the same with many, the first alone, then a few at once. Goes on after an error that is about one of them, and stops at one that the others would meet as well.
    /// Returns those that are not done. `before` is asked now and then.
    func each<Item: Sendable>(_ items: [Item], progress: (@Sendable (SyncProgress) async -> Void)?, before: @escaping @Sendable () async throws -> Void = {},
                                      _ body: @escaping @Sendable (Item) async throws -> Void) async -> (left: [Item], because: (any Error)?) {
        await progress?(SyncProgress(done: 0, total: items.count))
        return await withTaskGroup(of: (Item, (any Error)?).self) { group in
            var waiting = items[...], left: [Item] = [], because: (any Error)?, isStopped = false, running = 0, done = 0, looked = ContinuousClock.now
            func next() {
                guard !isStopped, let item = waiting.popFirst() else { return }
                running += 1
                group.addTask { do { try await body(item); return (item, nil) } catch { return (item, error) } }
            }
            next()
            while let (item, error) = await group.next() {
                running -= 1
                if let error {
                    left.append(item)
                    if because == nil || !(error is CancellationError) { because = error }
                    if Self.isForAll(error) { isStopped = true }
                } else {
                    done += 1
                    await progress?(SyncProgress(done: done, total: items.count))
                }
                if Task.isCancelled { isStopped = true }
                if !isStopped, !waiting.isEmpty, looked.duration(to: .now) >= looksEvery {
                    do { try await before() } catch { (because, isStopped) = (error, true) }
                    looked = .now
                }
                for _ in running..<max(running, 6) { next() }
            }
            left += waiting
            // Cancelled while the last ones came to a good end: what was not begun is lacking all the same.
            if because == nil, !left.isEmpty { because = CancellationError() }
            return (left, because)
        }
    }
    private static func isForAll(_ error: any Error) -> Bool {
        if let error = error as? SyncStoreError { return error.isAccess || error.kind == .full }
        return error is CancellationError || error as? SyncRemoteError == .bookDeleted || error as? BookError == .closed || error as? BookError == .diskFull
    }
    private func tell(originals: SyncProgress) {
        status.originals = originals
        tell()
    }

    /// Previews that the version names and the remote lacks, as a clean-up took one just before a push named it again. Only the very bytes that are named help;
    /// if this Mac has others, the next sync sends a version that names those.
    private func sendLostPreviews(_ local: LocalBook, _ blob: StateBlob, _ tip: CommitHeader, _ outcome: inout SyncOutcome) async {
        guard let pictures else { return }
        let named = blob.previews.entries.compactMap { digest, preview in (try? BlobKey.proxy(local.id, originalDigest: digest, ext: preview.type.rawValue)).map { ($0, digest, preview) } }
        do {
            let times = try await stored(named.map(\.0), local.id, .proxies)
            for (key, digest, preview) in named where times[key.key] == nil {
                guard let mine = await pictures.preview(of: digest) else { continue }
                guard SyncDigest.of(mine.bytes) == preview.sha256 else { lostPreviews[digest] = preview.sha256; continue }
                try await remote.put(key, .bytes(mine.bytes), sha256: preview.sha256)
            }
            try await checkPreviews(named, times, tip)
        } catch { outcome.leftError = error }
    }

    /// A preview that was gone and is stored anew has other bytes, and if the Mac that did it was cut off before its commit, the latest version still names the old ones. Then nobody can
    /// use it. A Mac that has the picture finds that out, and its next version names what is there. A preview is stored before the first commit that names it, so only those are read that
    /// came after the version this Mac had when it looked last.
    private func checkPreviews(_ named: [(BlobKey, String, PreviewBlob)], _ times: [String: Date], _ tip: CommitHeader) async throws {
        if let checked = previewsCheckedAt, let since = await remote.commitTimes[checked] {
            for (key, digest, preview) in named where lostPreviews[digest] != preview.sha256 && !rightPreviews.contains(key) {
                guard let time = times[key.key], time > since, checkedPreviews[key] != time, await pictures?.preview(of: digest) != nil else { continue }
                do { _ = try await remote.blob(key, sha256: preview.sha256) } catch SyncRemoteError.damaged {
                    lostPreviews[digest] = preview.sha256
                    continue
                }
                checkedPreviews[key] = time
            }
        }
        (previewsCheckedAt, rightPreviews) = (tip.commitID, [])
    }

    // MARK: - Fetching

    private struct ToFetch: Sendable {
        let original: OriginalBlob
        /// The photos that have it, with their places in the book, and the version of each that is there and gives way.
        var places: [(photo: String, path: String, replaces: String?)]
    }

    /// Gets originals that this Mac lacks, of these photos or of the whole book, and puts them into `photos/`. Also a newer version of one this Mac has as it last synced it. The
    /// bytes are compared with what the version last synced says of them before they get there; no other file that is at their place is touched.
    ///
    /// It does not hold up a sync, and may be asked for again for one photo while it runs for all. Throws when the remote cannot be asked at all; what fails for one
    /// photo is in the answer.
    public func fetchOriginals(of photos: Set<String>? = nil, progress: (@Sendable (SyncProgress) async -> Void)? = nil) async throws -> FetchedOriginals {
        try await fetch(.all, only: photos, progress: progress)
    }
    /// Only those whose file is not here, from a remote that the book does not sync with any more: nothing is written there, and no file here is replaced.
    public func fetchMissingOriginals(progress: (@Sendable (SyncProgress) async -> Void)? = nil) async throws -> FetchedOriginals { try await fetch(.missing, only: nil, progress: progress) }

    /// Those whose file is not here, those of which this Mac has an older version, or both.
    private enum Wanted { case all, older, missing }
    private func fetch(_ which: Wanted, only photos: Set<String>?, progress: (@Sendable (SyncProgress) async -> Void)?) async throws -> FetchedOriginals {
        if !unnoted.isEmpty { try await note([:]) }
        let record = try await session.syncRecord()
        guard let synced = record.lastSynced, let remoteID = record.remoteID, let bookID = await session.bookID else { throw SyncEngineError.notSynced }
        func isOlder(_ photo: String) -> Bool { synced.localDigests[photo].map { $0 != synced.photoDigests[photo] } ?? false }
        if which == .older, !synced.localDigests.keys.contains(where: isOlder) { return FetchedOriginals() }
        guard try await (which == .missing ? remote.identityIfAny() : remote.identity()) == remoteID else { throw SyncEngineError.notSynced }
        let blob = try await snapshot(synced.stateDigest, of: bookID), book = await session.current.snapshot
        let index = try JSONParser.parse(Array(book.photos)).object ?? JObject()
        var wanted: [String: ToFetch] = [:], fetched = FetchedOriginals()
        for (photo, original) in blob.originals.entries {
            guard photos?.contains(photo) != false, let path = PushedFacts.place(of: index.object(photo)) else { continue }
            var older: String?
            if (try? FileManager.default.attributesOfItem(atPath: book.folder.appendingPathComponent(path).path)) != nil {
                // What is there and is not the version this Mac last synced is its own, and goes up with the next sync.
                guard which != .missing, isOlder(photo), synced.photoDigests[photo] == original.digest else { continue }
                older = synced.localDigests[photo]
            } else if which == .older { continue }
            wanted[original.digest, default: ToFetch(original: original, places: [])].places.append((photo, path, older))
        }
        guard !wanted.isEmpty else { return fetched }

        let there = Set(try await remote.objects(bookID, in: .originals).map(\.key))
        var ready: [ToFetch] = []
        for item in wanted.values.sorted(by: { $0.original.digest < $1.original.digest }) {
            if there.contains(try BlobKey.original(bookID, digest: item.original.digest, ext: item.original.ext).key) { ready.append(item); continue }
            for (photo, _, _) in item.places {
                let named = blob.named?[photo].flatMap { $0.digest == item.original.digest ? $0 : nil }
                fetched.notArrived.append(.init(photo: photo, mac: named?.by?.text, since: named.flatMap { SyncTime.date($0.at) }))
            }
        }
        let staging = try await session.originalsFolder()
        if fetching == 0 { Self.sweep(staging, keeping: Set(blob.originals.entries.map(\.value.digest))) }
        fetching += 1
        defer { fetching -= 1 }
        let mine = Dictionary((await pictures?.here().files ?? [:]).values.map { ($0.digest, $0.url) }) { one, _ in one }
        let placed = Placed(), folder = book.folder
        let (left, because) = await each(ready, progress: progress) { [self, session, remote, originalTurns] item in
            let digest = item.original.digest
            // Asked for twice at once, it is downloaded once.
            try await originalTurns.wait(for: digest)
            defer { originalTurns.end(digest) }
            var places: [(photo: String, path: String, replaces: String?)] = []
            for place in item.places {
                guard let older = place.replaces else { places.append(place); continue }
                let file = folder.appendingPathComponent(place.path), now = try? await SyncDigest.of(file: file)
                if now == digest { placed.add(place.photo, .wasThere, digest); continue }
                guard now == older else { placed.add(place.photo, .keptOther, digest); continue }
                // Only one that a version names was synced. Any other is the user's, whatever is recorded of it.
                let isNamed = try await isNamed(older, bookID)
                guard isNamed == true else {
                    // It was recorded by mistake, and goes up once that is taken back. While a version cannot be read, that may be the one that names it.
                    placed.add(place.photo, .keptOther, digest, isOwn: isNamed == false)
                    continue
                }
                // It may be nowhere else, as it was replaced before it went up.
                let key = try BlobKey.original(bookID, digest: older, ext: item.original.ext)
                if !there.contains(key.key) { try await remote.put(key, .file(file), sha256: older) }
                places.append(place)
            }
            guard !places.isEmpty else { return }
            let staged = staging.appendingPathComponent(digest)
            try await Self.stage(item.original, bookID, at: staged, mine[digest], remote)
            for place in places { placed.add(place.photo, try await session.place(original: staged, digest: digest, at: place.path, replacing: place.replaces), digest) }
            try? FileManager.default.removeItem(at: staged)
        }
        let all = placed.all
        var held: [String: OriginalNote] = [:]
        for (photo, digest) in placed.digests { held[photo] = OriginalNote(before: synced.localDigests[photo], now: digest) }
        for photo in placed.own { held[photo] = OriginalNote(before: synced.localDigests[photo], now: nil) }
        // Whatever becomes of the task: what is in the book is noted.
        await Task { try? await self.note(held) }.value
        try Task.checkCancellation()
        fetched.placed = all.filter { $0.value == .placed }.keys.sorted()
        fetched.keptOther = all.filter { $0.value == .keptOther }.keys.sorted()
        fetched.left = left.flatMap { $0.places.map(\.photo) }.filter { all[$0] == nil }.sorted()
        fetched.leftError = because
        return fetched
    }
    /// Whether any version of the book says that a photo had this original. The latest are read first, and each only once: what it names does not change.
    /// nil when none does of those that can be read, and there are others.
    private func isNamed(_ digest: String, _ bookID: String) async throws -> Bool? {
        if namedOriginals.contains(digest) { return true }
        let commits = try await remote.commits(bookID)
        for commit in commits.sorted(by: { $0.createdAt > $1.createdAt }) where !searched.contains(commit.stateDigest) {
            try Task.checkCancellation()
            let blob: StateBlob
            do { blob = try await snapshot(commit.stateDigest, of: bookID) } catch is SyncFormatError { continue }
            searched.insert(commit.stateDigest)
            namedOriginals.formUnion(blob.originals.entries.map(\.value.digest))
            namedOriginals.formUnion(PushedFacts.digests(blob.facts).values)
            if namedOriginals.contains(digest) { return true }
        }
        // Another original that is looked for at the same time may have had them read.
        if namedOriginals.contains(digest) { return true }
        guard commits.allSatisfy({ searched.contains($0.stateDigest) }) else { return nil }
        return try SyncRemote.isWhole(commits, try await remote.objects(bookID, in: .snapshots), bookID) ? false : nil
    }
    private final class Placed: Sendable {
        private struct State {
            var held: [String: PlacedOriginal] = [:]
            var known: [String: String] = [:]
            var mine: Set<String> = []
        }
        private let state = Mutex(State())
        var all: [String: PlacedOriginal] { state.withLock { $0.held } }
        /// Of those that have the version it was about, its digest.
        var digests: [String: String] { state.withLock { $0.known } }
        /// Files of the user that are recorded as synced.
        var own: Set<String> { state.withLock { $0.mine } }
        func add(_ photo: String, _ placed: PlacedOriginal, _ digest: String, isOwn: Bool = false) {
            state.withLock { state in
                state.held[photo] = placed
                if isOwn { state.mine.insert(photo) }
                if placed != .keptOther { state.known[photo] = digest }
            }
        }
    }

    /// Downloads an original to `staged`, unless it is there from an earlier try, or this Mac has a file with the same contents.
    private static func stage(_ original: OriginalBlob, _ bookID: String, at staged: URL, _ mine: URL?, _ remote: SyncRemote) async throws {
        let files = FileManager.default
        for source in [nil, mine] {
            if let source { guard (try? files.copyItem(at: source, to: staged)) != nil else { continue } }
            guard files.fileExists(atPath: staged.path) else { continue }
            if try await SyncDigest.of(file: staged) == original.digest { return }
            try files.removeItem(at: staged)
        }
        guard try await remote.download(.original(bookID, digest: original.digest, ext: original.ext), to: staged) else { throw SyncFormatError.incomplete }
    }
    /// Downloads that were cut off in the middle, and those of versions that the book has no more.
    private static func sweep(_ staging: URL, keeping digests: Set<String>) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? [] where !digests.contains(name) {
            try? FileManager.default.removeItem(at: staging.appendingPathComponent(name))
        }
    }

    /// What this Mac has of these photos now, by digest, is what was synced and no edit. If that is not written down, as after a crash, it is none all the same while the
    /// version last synced has it (`LocalBook.changedOriginals`).
    private func note(_ photos: [String: OriginalNote]) async throws {
        unnoted.merge(photos) { $1 }
        guard !unnoted.isEmpty else { return }
        try await turns.wait(for: "")
        defer { turns.end("") }
        try await writeNotes()
    }
    /// Writes what `note` could not, and is called in the turn of a sync before anything else: the file that was there before may be back by then, and that is an edit.
    func writeNotes() async throws {
        guard !unnoted.isEmpty else { return }
        let notes = unnoted
        if let synced = try await session.syncRecord().lastSynced {
            var noted = synced
            // Another version may have been synced meanwhile. Then this one is the older one, and gives way next. If the record has been changed for the photo, that is newer.
            for (photo, note) in notes where synced.photoDigests[photo] != nil && synced.localDigests[photo] == note.before { noted.localDigests[photo] = note.now }
            if noted != synced { try await session.change(syncRecord: .synced(noted)) }
        }
        unnoted = unnoted.filter { notes[$0.key] != $0.value }
    }
    /// The same after a crash: what this Mac has is the version last synced, and the record says that it had an older one.
    func noteArrived(_ local: LocalBook, _ synced: SyncedRecord?) async throws {
        guard let synced else { return }
        var noted = synced
        for (id, file) in local.pictures.files where synced.photoDigests[id] == file.digest && synced.localDigests[id] != nil { noted.localDigests[id] = file.digest }
        // A photo of a library is compared from here on with what this Mac sees of it now, where it sees it for the first time, or as the version has it: without that the first edit in
        // the library here would not count as one.
        let observed = local.observed
        for (id, key) in observed.keys where synced.localKeys[id.text] == nil || synced.photoDigests[id.text] == observed.digests[id] { noted.localKeys[id.text] = key }
        if noted != synced { try await session.change(syncRecord: .synced(noted)) }
    }
}
