import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules

extension SyncEngine {
    /// Makes the book the version of `tip`; false when it is another one by now, and this has to be decided again. This Mac's version is that one, or the one last synced, or lies beside the book as a copy.
    func pull(_ tip: CommitHeader, _ local: LocalBook, _ synced: SyncedRecord?, _ outcome: inout SyncOutcome) async throws -> Bool {
        let (blob, named) = try await snapshot(tip)
        let changedHere = changedHere(local, synced, blob, photos: blob.photos)
        // A book that is converted, here or on the remote, stays so whatever version comes.
        let book = isConverted || !local.state.isLegacy ? blob.book.converted() : blob.book
        // Of a book made by hand the converted state is another than the one that the commit names, and is no edit all the same.
        let revision = blob.book.isLegacy && !book.isLegacy ? try book.revision() : named
        var version = StagedVersion(try SyncedSnapshot(book), basedOn: local.revision,
                                    record: SyncedRecord(tip, revision: revision, facts: blob.facts, local: local, before: synced, photos: blob.photos, ahead: changedHere))
        try addFacts(blob.facts, photos: blob.photos, local, changedHere.originals, to: &version)
        version.previousCommit = synced?.commitId
        try await stage(blob.content, [:], local)
        // Before the version is in place: whoever shows the book asks for its template then, and an iPad cannot compile it.
        await syncTemplateBundle(blob.content, local, staging: try await session.stagingFolder())
        try Task.checkCancellation()
        guard try await take(version, &outcome) else { return false }
        if outcome.pulled.last != tip.commitID, !outcome.pushed.contains(tip.commitID) { outcome.pulled.append(tip.commitID) }
        return true
    }

    /// The photos of which this Mac's own view goes before the version's, until it was sent. Not those of a library whose content is just what the version has: that fact is taken, with the
    /// preview it names, and this Mac's own preview is not sent. `photos`: those the book has then.
    func changedHere(_ local: LocalBook, _ synced: SyncedRecord?, _ blob: StateBlob, photos: JObject) -> (originals: Set<ExactString>, marks: Set<ExactString>) {
        let observed = local.observed, changed = local.changedOriginals(since: synced)
        return (changed.subtracting(local.sameContent(changed, as: blob)).filter { photos.has($0.text) }, observed.changedMarks(since: synced?.synced).filter { photos.has($0.text) })
    }
    /// This Mac's library was behind when the version last synced was taken, and shows by now what that has, of which this Mac has made a preview of its own. Then nothing is new: the record
    /// with that in it, or nil when there is nothing to record.
    func caughtUp(_ local: LocalBook, _ synced: SyncedRecord) async -> SyncedRecord? {
        let changed = local.changedOriginals(since: synced).filter { local.observed.keys[$0] != nil && local.observed.digests[$0] != synced.photoDigests[$0.text] }
        // Without its snapshot nothing can be sent either.
        guard !changed.isEmpty, let blob = try? await snapshot(synced.stateDigest, of: local.id) else { return nil }
        let same = local.sameContent(changed, as: blob)
        guard !same.isEmpty else { return nil }
        var record = synced
        for id in same { record.localKeys[id.text] = local.pictures.keys[id.text] }
        return record
    }
    func addFacts(_ facts: JObject, photos: JObject, _ local: LocalBook, _ changedHere: Set<ExactString>, to version: inout StagedVersion) throws {
        version.keepLocal = changedHere.map(\.text).sorted()
        for (id, fact) in PulledFacts.merged(photos: photos, here: local.saved.facts.map(Array.init), remote: facts, keepLocal: Set(version.keepLocal)) {
            version.pictureFacts[id] = .some(try fact.map { Data(try CanonicalJSON.bytes(.object($0))) })
        }
    }

    /// Puts every file of a version that is not at its place in the book already into the staging folder, checked. `made`: contents that a merge has made, by digest.
    func stage(_ content: JObject, _ made: [String: Data], _ local: LocalBook) async throws {
        let staging = try await session.stagingFolder()
        var wanted: [String: Bool] = [:]
        for (path, digest) in content.entries {
            guard let digest = digest.string, stagesAll || local.state.content.string(path) != digest else { continue }
            wanted[digest] = true
        }
        let bookID = local.id, remote = remote
        try await withThrowingTaskGroup(of: Void.self) { group in
            var waiting = wanted.keys.sorted().makeIterator()
            func next() {
                guard let digest = waiting.next() else { return }
                let (bytes, here) = (made[digest], local.place(of: digest))
                group.addTask {
                    let place = staging.appendingPathComponent(digest)
                    if let bytes { return try await BookSession.stage(bytes, as: digest, in: staging) }
                    // Of an earlier attempt.
                    if FileManager.default.fileExists(atPath: place.path), try await SyncDigest.of(file: place) == digest { return }
                    try? FileManager.default.removeItem(at: place)
                    if let here, (try? FileManager.default.copyItem(at: here, to: place)) != nil {
                        if try await SyncDigest.of(file: place) == digest { return }
                        try FileManager.default.removeItem(at: place)
                    }
                    do {
                        guard try await remote.download(.content(bookID, digest: digest), to: place) else { throw SyncFormatError.incomplete }
                    } catch SyncRemoteError.damaged { throw SyncFormatError.incomplete }
                }
            }
            for _ in 0..<6 { next() }
            while try await group.next() != nil { next() }
        }
    }

    /// Hands a staged version to the session. False when the book is another one by now, and the step has to be made again.
    func take(_ version: StagedVersion, _ outcome: inout SyncOutcome) async throws -> Bool {
        switch try await session.takeIn(version, patience: options.patience) {
        case .applied(_, let paths):
            outcome.changed.formUnion(paths)
            return true
        case .mergeAgain: return false
        case .refused(.notStaged(let paths)):
            // A file that seemed to be here is another one by now, or goes by a name that only looks the same.
            if stagesAll { throw SyncEngineError.refused(.notStaged(paths)) }
            stagesAll = true
            return false
        case .refused(.book(let error)): throw error
        case .refused(.heldBack): throw SyncEngineError.heldBack
        case .refused(let refusal): throw SyncEngineError.refused(refusal)
        case .unfinished(let error): throw BookError.syncStuck(error)
        }
    }

    /// The files of the book with those that `putBackMissing` would put back; nil when it would do nothing.
    func withMissing(_ local: LocalBook, _ synced: SyncedRecord?) async throws -> JObject? {
        guard !local.state.missing.isEmpty, let synced else { return nil }
        let last = try await snapshot(synced.stateDigest, of: local.id), content = local.state.content.clone()
        var isFound = false
        for path in local.state.missing where last.content.has(path) {
            content[path] = last.content[path]
            isFound = true
        }
        return isFound ? content : nil
    }
    /// Texts and files that the book refers to and that are gone here, while the version last synced has them: they come back, as nobody has removed them from the book.
    /// Sent like this, the book would be refused; merged, their absence would say nothing. True when something was put back.
    func putBackMissing(_ local: LocalBook, _ synced: SyncedRecord?, _ outcome: inout SyncOutcome) async throws -> Bool {
        guard let synced, let content = try await withMissing(local, synced) else { return false }
        let own = local.state.portable, whole = BookVersion(project: own.project, photos: own.photos, content: content)
        var version = StagedVersion(try SyncedSnapshot(whole), basedOn: local.revision, record: synced)
        version.stateRevision = try whole.revision()
        try await stage(content, [:], local)
        _ = try await take(version, &outcome)
        return true
    }
}
