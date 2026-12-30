import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// What is written down of a commit before it is sent (`sync/push.json` in the book's state): enough to send the very same one again. When the answer of the store was
/// lost, or the app ended, it is not known whether the commit landed; another in its place would come back as a second version beside it.
private struct SentNote: Codable {
    var version = 1
    let remoteID: String
    /// What the book had last synced then. When it has synced something else since, the note says nothing any more.
    let previous: String?
    let commit: Data, snapshot: Data
    /// What to record once the commit is there. nil for one that joins versions: the book here is not that version yet, and takes it in like any other.
    let record: SyncedRecord?
}

extension SyncEngine {
    /// Sends the book as it was saved. `tips`: the versions it has in it, all that the remote has.
    ///
    /// In this order: the files, then the note, then the snapshot and the commit, then the record. Before the commit nothing on the remote refers to what was sent.
    func push(_ local: LocalBook, following tips: [CommitHeader], _ remoteID: String, _ synced: SyncedRecord?, _ outcome: inout SyncOutcome) async throws -> Step {
        let sent = try await send(local, following: tips, remoteID, synced, &outcome)
        return await finished(local, sent.blob, sent.header, &outcome)
    }
    func send(_ local: LocalBook, following tips: [CommitHeader], _ remoteID: String, _ synced: SyncedRecord?, _ outcome: inout SyncOutcome) async throws -> (header: CommitHeader, record: SyncedRecord, blob: StateBlob) {
        var blobs: [StateBlob] = []
        for tip in tips { blobs.append(try await snapshot(tip).blob) }
        let made = try await makeSnapshot(local, following: blobs, blobs.isEmpty ? nil : PushedFacts.combined(blobs), synced)
        let before = tips.compactMap(\.coverDigest).last, cover = try await sendCover(local) ?? before
        // Nothing the remote does not have: what seemed to be new cannot be sent, as a copy that is gone.
        if tips.count == 1, made.digest == tips[0].stateDigest, cover == before {
            let record = made.record(tips[0], local, synced)
            try await session.change(syncRecord: .synced(record))
            return (tips[0], record, made.blob)
        }
        let header = try CommitHeader(commitID: UUID().uuidString.lowercased(), bookID: local.id, parents: tips.prefix(16).map(\.commitID), bookStateRevision: local.revision,
                                      createdAt: SyncTime.text(options.now()), title: local.title, stateDigest: made.digest, coverDigest: cover, bookFormat: made.blob.bookFormat)
        let record = made.record(header, local, synced)
        try Task.checkCancellation()
        try await send(header, made.bytes, record, remoteID, synced, &outcome)
        remember(made.blob, made.digest)
        return (header, record, made.blob)
    }
    /// All that the snapshot refers to is on the remote already.
    func send(_ header: CommitHeader, _ snapshot: Data, _ record: SyncedRecord?, _ remoteID: String, _ synced: SyncedRecord?, _ outcome: inout SyncOutcome) async throws {
        try await session.write(sentNote: JSONEncoder().encode(SentNote(remoteID: remoteID, previous: synced?.commitId, commit: header.stored(), snapshot: snapshot, record: record)))
        try await remote.put(header, state: snapshot)
        try await conclude(header, record, &outcome)
    }

    private func conclude(_ header: CommitHeader, _ record: SyncedRecord?, _ outcome: inout SyncOutcome) async throws {
        if let record { try await session.change(syncRecord: .synced(record)) }
        try? await session.write(sentNote: nil)
        outcome.pushed.append(header.commitID)
    }

    /// What `settleSent` would make of a commit that this Mac sent and does not know of, without doing it: `synced`, what the book has synced last then, or how the sync begins.
    func lookAtSent(_ remoteID: String, _ synced: SyncedRecord?, _ commits: [CommitHeader], _ tips: [CommitHeader], _ local: LocalBook) async throws -> SyncedRecord? {
        guard let file = try await session.sentNote(), let note = try? JSONDecoder().decode(SentNote.self, from: file), note.version == 1, note.remoteID == remoteID, note.previous == synced?.commitId,
              let header = try? CommitHeader.read(stored: note.commit), header.bookID == local.id else { return synced }
        if commits.contains(where: { $0.commitID == header.commitID }) { return note.record ?? synced }
        guard Set(tips.map(\.commitID)) == Set(header.parents) else { return synced }
        // It is sent again, or the book as it is now: both follow all that the remote has. A joined version comes back as one to take in, or to decide about.
        throw WouldWrite(look: note.record == nil ? .settlesFirst : .sends)
    }
    /// Finds out what became of a commit that this Mac sent, or was about to, and does not know of. True when it is there now.
    func settleSent(_ remoteID: String, _ synced: SyncedRecord?, _ commits: [CommitHeader], _ tips: [CommitHeader], _ local: LocalBook, _ request: Request, _ outcome: inout SyncOutcome) async throws -> Bool {
        guard let file = try await session.sentNote() else { return false }
        guard let note = try? JSONDecoder().decode(SentNote.self, from: file), note.version == 1, note.remoteID == remoteID, note.previous == synced?.commitId,
              let header = try? CommitHeader.read(stored: note.commit), header.bookID == local.id else {
            try await session.write(sentNote: nil)
            return false
        }
        if !commits.contains(where: { $0.commitID == header.commitID }) {
            // The user decides anew, and what they decided before does not count any more. Decided the same way it is the same commit again.
            if note.record == nil, request.isDecision {
                try await session.write(sentNote: nil)
                return false
            }
            // Another Mac has sent something since. If this one turns up after all, it is one more version, and in the book already. The next note replaces this one.
            guard Set(tips.map(\.commitID)) == Set(header.parents) else { return false }
            // Long after, files that nothing refers to may have been cleared away. A version without them could be read by nobody; an ordinary push sends them again.
            let blob = try StateBlob.read(Array(note.snapshot), digest: header.stateDigest)
            guard try await has(blob.content.entries.compactMap(\.value.string).map { try BlobKey.content(local.id, digest: $0) }, local.id, .content) else { return false }
            // A version that joins others names only pictures that those name, and that no clean-up takes.
            if note.record != nil {
                let previews = try blob.previews.entries.map { try BlobKey.proxy(local.id, originalDigest: $0.key, ext: $0.value.type.rawValue) }
                let cover = try header.coverDigest.map { try BlobKey.cover(local.id, digest: $0) }
                guard try await has(previews, local.id, .proxies), try await has(cover.map { [$0] } ?? [], local.id, .covers) else { return false }
            }
            try await remote.put(header, state: note.snapshot)
        }
        try await conclude(header, note.record, &outcome)
        return true
    }
    /// Whether the remote has all of these, by a listing made now.
    private func has(_ keys: [BlobKey], _ bookID: String, _ folder: BookFolder) async throws -> Bool {
        keys.isEmpty ? true : Set(try await remote.objects(bookID, in: folder).map(\.key)).isSuperset(of: keys.map(\.key))
    }

    private struct MadeSnapshot {
        let blob: StateBlob, bytes: Data, digest: String
        let marksSent: Set<ExactString>
        /// What this Mac last synced once `header`, whose snapshot this is, is on the remote.
        func record(_ header: CommitHeader, _ local: LocalBook, _ before: SyncedRecord?) -> SyncedRecord {
            // An original that is neither the snapshot's nor what it was at the last sync is not recorded, and still counts as changed here.
            let digests = PushedFacts.digests(blob.facts)
            let ahead = local.pictures.files.filter { id, file in digests[ExactString(id)] != file.digest && before?.localDigests[id] != file.digest }.keys
            return SyncedRecord(header, revision: local.revision, facts: blob.facts, local: local, before: before, photos: local.state.photos,
                                ahead: (Set(ahead.map(ExactString.init)), Set(local.pictures.marks.keys.map(ExactString.init)).subtracting(marksSent)))
        }
    }

    /// Uploads all a snapshot of the book refers to, and makes it. `parents`: the snapshots it follows, `before`: what they say together.
    private func makeSnapshot(_ local: LocalBook, following parents: [StateBlob], _ before: StateBlob?, _ synced: SyncedRecord?) async throws -> MadeSnapshot {
        let state = local.state
        // First, since it refuses a book that lacks a file.
        _ = try state.snapshot(following: parents)
        var files: [String: URL] = [:]
        for (path, digest) in state.content.entries { if let digest = digest.string { files[digest] = local.saved.folder.appendingPathComponent(path) } }
        var small: [SyncRemote.SmallBlob] = [], large: [(BlobKey, URL)] = []
        for (digest, file) in files {
            let key = try BlobKey.content(local.id, digest: digest)
            if await remote.lists(key) { continue }
            let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard let size, size < 1 << 18 else { large.append((key, file)); continue }
            let bytes = try Data(contentsOf: file)
            guard SyncDigest.of(bytes) == digest else { throw SyncStoreError(.digestMismatch) }
            small.append(.init(key, bytes))
        }
        // The copies of linked texts and files that this Mac read last.
        let keys = MirrorReadings.keys(of: state.project)
        var mine: Set<String> = []
        for key in MirrorReadings.ahead(local.mirror, of: before?.mirror, keys: keys) {
            guard let digest = local.mirror.object(key)?.string("digest"), let copy = BookMirror.copy(of: key, in: local.saved.folder), SyncDigest.of(copy.contents) == digest else { continue }
            small.append(.init(try .content(local.id, digest: digest), copy.contents))
            mine.insert(key)
        }
        for start in stride(from: 0, to: small.count, by: SyncRemote.batchCount) {
            try Task.checkCancellation()
            try await remote.put(Array(small[start..<min(start + SyncRemote.batchCount, small.count)]))
        }
        for (key, file) in large { try await remote.put(key, .file(file)) }

        let observed = local.observed, marksChanged = observed.changedMarks(since: synced?.synced)
        let marks = Dictionary(local.pictures.marks.map { (ExactString($0.key), $0.value) }) { one, _ in one }
        let facts = PushedFacts.merged(photos: state.photos, here: local.facts, before: before?.facts ?? JObject(), changed: local.changedOriginals(since: synced), marks: marks, changedMarks: marksChanged)
        let (originals, named) = names(local, facts, before, before == nil ? try await copiedOriginals(local.id) : nil)
        let snapshot = try state.snapshot(following: parents, assetsMeta: JObject([("version", .number(1)), ("assets", .object(facts))]), originals: originals, named: named.isEmpty ? nil : named,
                                          previews: try await sendPreviews(local, facts, before), mirror: MirrorReadings.merged(local.mirror, before: before?.mirror, keys: keys, mine: mine))
        return MadeSnapshot(blob: snapshot.blob, bytes: Data(snapshot.bytes), digest: snapshot.digest, marksSent: Set(facts.keys.map(ExactString.init)))
    }

    /// The originals that sync with the book. They are named, not sent: they follow the commit, and until one has arrived another Mac shows its preview.
    /// The first version of a copy also names those that are only on the remote, in the book it is a copy of (`copied`): `moveOriginals` gets them from there.
    private func names(_ local: LocalBook, _ facts: JObject, _ before: StateBlob?, _ copied: CopiedOriginals?) -> (OrderedMap<OriginalBlob>, OrderedMap<NamedOriginal>) {
        var originals = OrderedMap<OriginalBlob>(), named = OrderedMap<NamedOriginal>()
        for (id, ext) in PushedFacts.ownOriginals(local.state.photos) {
            let id = id.text, digest = facts.object(id)?.string("digest"), isHere = digest != nil && local.pictures.files[id]?.digest == digest
            let elsewhere = copied?.photos[id].flatMap { $0.digest == digest ? $0 : nil }
            guard let original = isHere ? digest.map({ OriginalBlob(digest: $0, ext: ext) }) : before?.originals[id] ?? elsewhere else { continue }
            originals[id] = original
            // The version that was named before keeps when and where it was first.
            if let earlier = before?.named?[id], earlier.digest == original.digest { named[id] = earlier }
            else if isHere { named[id] = NamedOriginal(digest: original.digest, at: SyncTime.text(options.now()), by: options.mac.map { ExactString(String($0.prefix(100))) }) }
        }
        return (originals, named)
    }

    /// The snapshot of a merge. It is made of `parents` alone, all of which are on the remote whole: nothing in it may depend on this Mac or on the time.
    func makeSnapshot(of version: BookVersion, following parents: [StateBlob], _ said: JObject) throws -> (state: SyncState, blob: StateBlob, bytes: Data, digest: String) {
        let state = try SyncState(version), all = PushedFacts.combined(parents), facts = JObject(said.entries.filter { state.photos.has($0.key) })
        var originals = OrderedMap<OriginalBlob>(), named = OrderedMap<NamedOriginal>(), previews = OrderedMap<PreviewBlob>()
        for id in PushedFacts.ownOriginals(state.photos).keys.map(\.text).sorted() {
            let digest = facts.object(id)?.string("digest")
            guard let original = parents.lazy.compactMap({ $0.originals[id] }).first(where: { $0.digest == digest }) ?? all.originals[id] else { continue }
            originals[id] = original
            named[id] = parents.compactMap { $0.named?[id] }.filter { $0.digest == original.digest }.min { $0.at < $1.at }
        }
        for digest in Set(PushedFacts.digests(facts).values).sorted() { previews[digest] = all.previews[digest] }
        let mirror = MirrorReadings.merged(JObject(), before: all.mirror, keys: MirrorReadings.keys(of: state.project), mine: [])
        let made = try state.snapshot(following: parents, assetsMeta: JObject([("version", .number(1)), ("assets", .object(facts))]), originals: originals, named: named.isEmpty ? nil : named,
                                      previews: previews, mirror: mirror)
        return (state, made.blob, Data(made.bytes), made.digest)
    }

    /// In batches, one after the other: iCloud takes over half a second for each request that writes to a zone, whatever is in it, and does not begin the next before it is done. A batch is stored
    /// whole or not at all. What was sent before a sync was cut off, the next one finds there.
    private func sendPreviews(_ local: LocalBook, _ facts: JObject, _ before: StateBlob?) async throws -> OrderedMap<PreviewBlob> {
        var previews = OrderedMap<PreviewBlob>(), batch: [NewPreview] = [], size = 0
        for digest in Set(PushedFacts.digests(facts).values).sorted() {
            let known = before?.previews[digest]
            // One that is gone from the remote is replaced by this Mac's.
            if let known, lostPreviews[digest] != known.sha256 { previews[digest] = known; continue }
            try Task.checkCancellation()
            guard let preview = await pictures?.preview(of: digest) else { previews[digest] = known; continue }
            let key = try BlobKey.proxy(local.id, originalDigest: digest, ext: preview.type.rawValue)
            if batch.count == SyncRemote.batchCount || size + preview.bytes.count > SyncRemote.batchSize {
                for (digest, stored) in try await send(batch, before) { previews[digest] = stored }
                (batch, size) = ([], 0)
            }
            batch.append((digest, preview.type, .init(key, preview.bytes, sha256: SyncDigest.of(preview.bytes))))
            size += preview.bytes.count
        }
        for (digest, stored) in try await send(batch, before) { previews[digest] = stored }
        return previews
    }
    private typealias NewPreview = (digest: String, type: PreviewType, blob: SyncRemote.SmallBlob)
    /// What the remote has of a batch now, by the digest of the original.
    private func send(_ batch: [NewPreview], _ before: StateBlob?) async throws -> [(digest: String, stored: PreviewBlob)] {
        guard !batch.isEmpty else { return [] }
        try Task.checkCancellation()
        // Another Mac's of the same picture has other bytes and is as good.
        let stored = try await remote.putPreviews(batch.map(\.blob))
        return batch.map { digest, type, blob in
            let sha256 = stored[blob.key] ?? SyncDigest.of(blob.bytes)
            // Somebody has put back the very one.
            if sha256 == before?.previews[digest]?.sha256 { lostPreviews[digest] = nil }
            rightPreviews.insert(blob.key)
            return (digest, PreviewBlob(sha256: sha256, type: type))
        }
    }

    /// Whether this Mac knows something about the version it has that its snapshot lacks: what no revision counts.
    func isAhead(_ local: LocalBook, of blob: StateBlob) async -> Bool {
        let photos = local.state.photos
        let facts = JObject(local.facts.entries.filter { photos.has($0.key) })
        if PushedFacts.areTimesAhead(here: facts, of: blob.facts) || facts.keys.contains(where: { !blob.facts.has($0) }) { return true }
        if !MirrorReadings.ahead(local.mirror, of: blob.mirror, keys: MirrorReadings.keys(of: local.state.project)).isEmpty { return true }
        let unnamed = PushedFacts.ownOriginals(photos).keys.contains { id in
            blob.originals[id.text] == nil && local.pictures.files[id.text].map { $0.digest == blob.facts.object(id.text)?.string("digest") } == true
        }
        if unnamed { return true }
        let without = Set(PushedFacts.digests(blob.facts).values).filter { digest in blob.previews[digest].map { lostPreviews[digest] == $0.sha256 } ?? true }
        guard let pictures, !without.isEmpty else { return false }
        for digest in without where await pictures.preview(of: digest) != nil { return true }
        return false
    }

    // MARK: - After the book

    /// The book itself has synced. Previews of pictures that are only elsewhere come down, and the originals follow (`moveOriginals`). What fails is tried again with the next sync.
    func finished(_ local: LocalBook, _ blob: StateBlob, _ tip: CommitHeader, _ outcome: inout SyncOutcome) async -> Step {
        syncedState = local.saved.revision
        await fetchPreviews(local, blob, &outcome)
        await takeCopies(local, blob, &outcome)
        await syncTemplateBundle(local.state.content, local)
        originalsDue = (local, blob, tip)
        return .done(.inSync)
    }

    /// The compiled template of a version, with these `content` files, goes up if this device has it, and comes down if not. It is derived: without it the book is whole, so nothing here stops a
    /// sync or is told as its error, and the next one tries again.
    func syncTemplateBundle(_ content: JObject, _ local: LocalBook, staging: URL? = nil, fetches: Bool = true) async {
        guard let templates else { return }
        let folder = "template/", place = local.saved.folder.appendingPathComponent(folder)
        var files: [String: String] = [:]
        for (path, digest) in content.entries where path.hasPrefix(folder) { files[String(path.dropFirst(folder.count))] = digest.string }
        guard !files.isEmpty else { return }
        let hash = await templates.hash(of: files) { path, digest in
            // Of a version that is not in place yet only what is new is staged.
            if let staged = staging.flatMap({ try? Data(contentsOf: $0.appendingPathComponent(digest)) }) { return staged }
            return try? Data(contentsOf: place.appendingPathComponent(path))
        }
        guard let hash else { return }
        try? await templates.send(hash, of: local.id, to: remote)
        if fetches { try? await templates.fetch(hash, of: local.id, from: remote) }
    }

    /// Copies of linked texts and files that another Mac has read later than this one come down (`adoptMirror`), but for those whose original is here. They are put in place once the
    /// book has synced, and with each sync anew it is seen whether one lacks: so one that did not arrive, or that a crash kept from its place, comes with the next.
    private func takeCopies(_ local: LocalBook, _ blob: StateBlob, _ outcome: inout SyncOutcome) async {
        guard let mirror = blob.mirror else { return }
        var wanted: [(key: String, entry: JObject, digest: String, mine: String?)] = []
        for key in MirrorReadings.keys(of: local.state.project) {
            guard let entry = mirror.object(key), let digest = entry.string("digest") else { continue }
            // As its bytes are, not as the index says.
            let here = BookMirror.copy(of: key, in: local.saved.folder), mine = here.map { SyncDigest.of($0.contents) }
            if mine == digest || here != nil && MirrorReadings.isAhead(local.mirror.object(key), of: entry) { continue }
            wanted.append((key, entry, digest, mine))
        }
        guard !wanted.isEmpty, let pictures else { return }
        let keys = Set(wanted.map(\.key)), paths: [String: String]
        // A book of the newest format does not say where they are, and this Mac may not know.
        if local.state.isLegacy { paths = MirrorReadings.paths(of: (try? JSONParser.parse(Array(local.saved.project)))?.object ?? JObject()) } else {
            let known = await session.sourceLocations
            paths = Dictionary(uniqueKeysWithValues: keys.map { ($0, known.path(of: $0) ?? "") })
        }
        let unreadable = await pictures.unreadable(paths.filter { keys.contains($0.key) })
        for (key, entry, digest, mine) in wanted where unreadable.contains(key) {
            do {
                guard let contents = try await MirrorReadings.contents(of: digest, local.id, remote) else { outcome.copiesLeft += 1; continue }
                _ = try await session.take(mirror: [MirrorCopy(key: key, entry: Data(JSONText.compact(Value(.object(entry)))), contents: contents, replacing: mine)])
            } catch { outcome.copiesLeft += 1 }
        }
    }

    private func fetchPreviews(_ local: LocalBook, _ blob: StateBlob, _ outcome: inout SyncOutcome) async {
        guard let pictures else { return }
        let (lacking, left, because) = await fetchPreviews(local, blob, pictures)
        outcome.previewsLeft += lacking + left
        if let because { outcome.leftError = because }
    }
    /// The same for a version that is kept as a copy. An error ends the sync: there is no next time.
    func keepPreviews(_ local: LocalBook, _ blob: StateBlob) async throws {
        guard let pictures else { return }
        if let because = await fetchPreviews(local, blob, pictures).because { throw because }
    }
    /// How many the remote lacks, and how many could not be fetched, and why.
    private func fetchPreviews(_ local: LocalBook, _ blob: StateBlob, _ pictures: any SyncPictures) async -> (lacking: Int, left: Int, because: (any Error)?) {
        let wanted = await pictures.withoutPreview(previewsElsewhere(local, blob)).sorted().compactMap { digest in blob.previews[digest].map { (digest: digest, preview: $0) } }
        guard !wanted.isEmpty else { return (0, 0, nil) }
        previewsLacking = 0
        let (left, because) = await each(wanted, progress: nil) { [self, id = local.id] item in try await fetch(item.preview, of: item.digest, id, pictures) }
        return (previewsLacking, left.count, because)
    }
    private func fetch(_ preview: PreviewBlob, of digest: String, _ bookID: String, _ pictures: any SyncPictures) async throws {
        if try await !keep(preview, of: digest, bookID, pictures) { previewsLacking += 1 }
    }
    private func previewsElsewhere(_ local: LocalBook, _ blob: StateBlob) -> Set<String> {
        Set(PushedFacts.digests(blob.facts).values).filter { blob.previews.has($0) }.subtracting(local.pictures.files.values.map(\.digest))
    }
    /// False when the remote does not have it, or has another in its place. A Mac that has the picture sees to that (`checkPreviews`).
    private func keep(_ preview: PreviewBlob, of digest: String, _ bookID: String, _ pictures: any SyncPictures) async throws -> Bool {
        let key = try BlobKey.proxy(bookID, originalDigest: digest, ext: preview.type.rawValue)
        let stored: Data?
        do { stored = try await remote.blob(key, sha256: preview.sha256) } catch SyncRemoteError.damaged { return false }
        guard let bytes = stored else { return false }
        rightPreviews.insert(key)
        await pictures.keep(SyncPreview(bytes: bytes, type: preview.type), of: digest)
        return true
    }
}

extension MirrorReadings {
    /// nil while it has not arrived.
    static func contents(of digest: String, _ bookID: String, _ remote: SyncRemote) async throws -> Data? {
        do { return try await remote.blob(.content(bookID, digest: digest)) } catch SyncRemoteError.damaged { return nil }
    }
    /// All of a version that have arrived, for a book that is made of it.
    static func copies(of blob: StateBlob, _ bookID: String, _ remote: SyncRemote, isolation: isolated (any Actor)? = #isolation) async throws -> [MirrorCopy] {
        var copies: [MirrorCopy] = []
        for key in keys(of: blob.project) {
            guard let entry = blob.mirror?.object(key), let digest = entry.string("digest"), let contents = try await contents(of: digest, bookID, remote) else { continue }
            copies.append(MirrorCopy(key: key, entry: Data(JSONText.compact(Value(.object(entry)))), contents: contents))
        }
        return copies
    }
}
