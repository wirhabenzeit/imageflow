import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules

extension SyncEngine {
    /// The versions of the remote and this Mac's are not one line, and are joined.
    ///
    /// With one version on the remote the book here takes in the merge first, and sends it like any edit: a crash in between leaves a book with edits after the version it
    /// last synced. With several the merge is sent first, and then taken in like a version of another Mac (`joinOnRemote`): no single version would say what the book has.
    func join(_ tips: [CommitHeader], _ commits: [CommitHeader], _ local: LocalBook, _ remoteID: String, _ synced: SyncedRecord?, _ request: inout Request,
              _ outcome: inout SyncOutcome) async throws -> Step {
        let id = Self.id(tips, local, synced)
        var choices: MergeChoices?, keepsCopy = false
        switch request {
        case .sync: break
        case .resolve(let asked, let given, let keepingCopy):
            // Of what the user saw nothing else is decided. Without choices the merge says what there is to decide now.
            if asked == id { (choices, keepsCopy) = (given, keepingCopy) }
        case .keepBoth(let asked, let version):
            guard asked == id else { break }
            guard let target = tips.count == 1 ? tips[0] : tips.first(where: { $0.commitID == version }) else { throw SyncEngineError.versionNeeded }
            // Everything is here and checked before the copy is made: a remote that is still arriving leaves no stray one.
            try await stage(snapshot(target).blob.content, [:], local)
            guard try await keepCopy(local, synced, replacedBy: target, commits, &outcome) else { return .again }
            let pulled = outcome.pulled.count
            if synced?.commitId != target.commitID || local.revision != synced?.bookStateRevision { _ = try await pull(target, local, synced, &outcome) }
            // The other versions are not in the book. They are joined with it now, or asked about.
            if outcome.pulled.count > pulled || synced?.commitId == target.commitID { request = .sync(automatic: false) }
            return .again
        }

        let blobs = try await versions(tips)
        // A commit has at most 16 parents. The next step joins the rest.
        let others = Array(zip(tips, blobs).filter { $0.0.commitID != synced?.commitId }.prefix(15))
        let merge: Merge
        switch try await merged(others, commits, local, synced, choices) {
        case .failure(let refusal): return .done(.diverged(try await divergence(id, refusal.reason, tips, blobs, commits, local, synced)))
        case .success(let made): merge = made
        }
        try await stage(merge.version.content, merge.made, local)
        if keepsCopy, try await !keepCopy(local, synced, replacedBy: nil, commits, &outcome) { return .again }
        if tips.count > 1, let synced {
            try await joinOnRemote(others, merge, isTip: tips.contains { $0.commitID == synced.commitId }, commits, local, remoteID, synced, &outcome)
            request = .sync(automatic: request.isAutomatic)
            return .again
        }
        let (last, blob) = (tips[0], blobs[0])
        let photos = merge.version.photos, changedHere = changedHere(local, synced, photos: photos)
        // The book has last synced that version, and what else is in it counts as edits since.
        var version = StagedVersion(try SyncedSnapshot(merge.version), basedOn: local.revision,
                                    record: SyncedRecord(last, revision: try blob.revision(for: last), facts: blob.facts, local: local, before: synced, photos: photos, ahead: changedHere))
        version.stateRevision = try merge.version.revision()
        version.previousCommit = synced?.commitId
        try addFacts(blob.facts, photos: photos, local, changedHere.originals, to: &version)
        guard try await take(version, &outcome) else { return .again }
        outcome.pulled.append(last.commitID)
        request = .sync(automatic: request.isAutomatic)
        return .again
    }

    /// Sends a merge of several versions, whose files are staged here. First this Mac's edits as a version of their own: then what the book has is on the remote and in the
    /// merge, the book takes that in as one that follows its own, and an edit made meanwhile is compared with just what the user saw when they made it.
    private func joinOnRemote(_ others: [(CommitHeader, StateBlob)], _ merge: Merge, isTip: Bool, _ commits: [CommitHeader], _ local: LocalBook, _ remoteID: String, _ synced: SyncedRecord,
                              _ outcome: inout SyncOutcome) async throws {
        guard let last = commits.first(where: { $0.commitID == synced.commitId }) else { throw SyncFormatError.incomplete }
        var parents = others, own: StateBlob?, before = synced
        let changed = changedHere(local, synced, photos: merge.version.photos)
        if local.revision != synced.bookStateRevision {
            let sent = try await send(local, following: [last], remoteID, synced, &outcome)
            (own, before) = (sent.blob, sent.record)
            parents.append((sent.header, sent.blob))
        } else if isTip { parents.append((last, try await snapshot(last).blob)) }

        let made = try makeSnapshot(of: merge.version, following: parents.map(\.1), own: own, local, own == nil ? ([], []) : changed)
        let texts = Set(made.blob.content.allValues.compactMap(\.string))
        for (digest, bytes) in merge.made where texts.contains(digest) { try await remote.put(try .content(local.id, digest: digest), .bytes(bytes)) }
        let headers = parents.map(\.0)
        let header = try CommitHeader(commitID: UUID().uuidString.lowercased(), bookID: local.id, parents: headers.map(\.commitID), bookStateRevision: made.state.revision,
                                      createdAt: SyncTime.text(options.now()), title: made.state.project.string("title") ?? "", stateDigest: made.digest, coverDigest: headers.compactMap(\.coverDigest).last)
        try Task.checkCancellation()
        try await send(header, made.bytes, nil, remoteID, before, &outcome)
        remember(made.blob, made.digest)
        outcome.pulled += others.map(\.0.commitID)
    }

    private func versions(_ tips: [CommitHeader]) async throws -> [StateBlob] {
        var blobs: [StateBlob] = []
        for tip in tips { blobs.append(try await snapshot(tip).blob) }
        return blobs
    }

    /// Names what a decision is about: these versions, this state of the book here, and what both began with.
    private static func id(_ tips: [CommitHeader], _ local: LocalBook, _ synced: SyncedRecord?) -> String {
        SyncDigest.of(Data((tips.map(\.commitID) + [local.revision, synced?.commitId ?? ""]).joined(separator: ",").utf8))
    }

    // MARK: - Merging

    private struct Merge {
        let version: BookVersion
        /// Texts that were joined, by digest.
        let made: [String: Data]
    }
    private struct NotMerged: Error { let reason: SyncDivergence.Reason }

    /// Joins the versions into the book here, one after the other, each from what both have in their past.
    private func merged(_ others: [(CommitHeader, StateBlob)], _ commits: [CommitHeader], _ local: LocalBook, _ synced: SyncedRecord?, _ choices: MergeChoices?) async throws -> Result<Merge, NotMerged> {
        guard let synced else { return .failure(NotMerged(reason: .noCommonVersion)) }
        var inBook = [synced.commitId]
        var version = local.state.portable, made: [String: Data] = [:], conflicts: [MergeConflict] = [], isDecided = true
        for (tip, blob) in others {
            let base = try await base(of: inBook, and: tip.commitID, commits, local, &made)
            let texts = try await texts(base.content, version.content, blob.content, made, local)
            // With several versions one place can be in question more than once.
            let prefix = others.count > 1 ? tip.commitID + " " : ""
            var given = MergeChoices(defaultSide: choices?.defaultSide)
            for (id, side) in choices?.byID ?? [:] where id.text.hasPrefix(prefix) { given.byID[ExactString(String(id.text.dropFirst(prefix.count)))] = side }
            do {
                let merged = try mergeBooks(base: base, local: version, remote: blob.book, texts: texts, choices: given)
                for conflict in merged.conflicts {
                    if given.defaultSide == nil && given.byID[ExactString(conflict.id)] == nil { isDecided = false }
                    conflicts.append(prefix.isEmpty ? conflict : conflict.named(prefix + conflict.id))
                }
                version = try Self.version(merged, &made)
                _ = try version.revision()
            } catch { return .failure(NotMerged(reason: .notMergeable(error.localizedDescription))) }
            inBook.append(tip.commitID)
        }
        return isDecided ? .success(Merge(version: version, made: made)) : .failure(NotMerged(reason: .conflicts(conflicts)))
    }

    private static func version(_ merged: MergedBook, _ made: inout [String: Data]) throws -> BookVersion {
        let content = JObject()
        for (path, source) in merged.content.entries {
            switch source {
            case .local(let digest), .remote(let digest), .base(let digest): content[path] = .string(digest)
            case .merged(let text):
                let bytes = Data(text.utf8), digest = SyncDigest.of(bytes)
                made[digest] = bytes
                content[path] = .string(digest)
            }
        }
        return try BookVersion(merged: merged, content: content)
    }

    /// What a book that has these commits in it and another commit both began with. When two Macs have each joined the same versions, that is several, and it is their merge:
    /// from any one of them alone, what the others brought would look like an edit of one side, and taking it back like nothing.
    ///
    /// An empty book when they have nothing in common, or when that merge has conflicts, which the two Macs may have decided differently: then all that differs is a conflict.
    private func base(of inBook: [String], and tip: String, _ commits: [CommitHeader], _ local: LocalBook, _ made: inout [String: Data]) async throws -> BookVersion {
        let here = ExactString("this Mac")
        let history = CommitHistory(commits.map(\.commit) + [Commit(id: here, parents: inBook.map(ExactString.init), createdAt: "")])
        let common = Set(history.commonAncestors(of: here, and: ExactString(tip)).map(\.id.text))
        let headers = commits.filter { common.contains($0.commitID) }, nothing = BookVersion(project: JObject(), photos: JObject(), content: JObject())
        guard let first = headers.first else { return nothing }
        var version = try await snapshot(first).blob.book, joined = [first.commitID]
        for next in headers.dropFirst() {
            let blob = try await snapshot(next).blob, base = try await base(of: joined, and: next.commitID, commits, local, &made)
            let texts = try await texts(base.content, version.content, blob.content, made, local)
            guard let merged = try? mergeBooks(base: base, local: version, remote: blob.book, texts: texts), merged.conflicts.isEmpty,
                  let both = try? Self.version(merged, &made) else { return nothing }
            version = both
            joined.append(next.commitID)
        }
        return version
    }

    /// The texts that both sides changed, to be joined by line. One that is no text, or very long, is left out: then it is one side's or the other's, whole.
    private func texts(_ base: JObject, _ mine: JObject, _ theirs: JObject, _ made: [String: Data], _ local: LocalBook) async throws -> [ExactString: TextVersions] {
        func text(_ digest: String) async throws -> String? {
            var bytes = made[digest]
            if bytes == nil, let file = local.place(of: digest), let found = try? Data(contentsOf: file), SyncDigest.of(found) == digest { bytes = found }
            if bytes == nil {
                do { bytes = try await remote.blob(.content(local.id, digest: digest)) } catch SyncRemoteError.damaged {}
            }
            guard let bytes else { throw SyncFormatError.incomplete }
            return bytes.count > 5 << 20 ? nil : String(validatingUTF8: bytes.map { CChar(bitPattern: $0) } + [0]).flatMap { $0.utf8.count == bytes.count ? $0 : nil }
        }
        var texts: [ExactString: TextVersions] = [:]
        for path in conflictingTextPaths(base: base, local: mine, remote: theirs) {
            guard let a = mine.string(path), let b = theirs.string(path), let one = try await text(a), let other = try await text(b) else { continue }
            var before: String?
            if let digest = base.string(path) {
                before = try await text(digest)
                if before == nil { continue }
            }
            texts[ExactString(path)] = TextVersions(base: before, local: one, remote: other)
        }
        return texts
    }

    // MARK: - What cannot be joined

    private func divergence(_ id: String, _ reason: SyncDivergence.Reason, _ tips: [CommitHeader], _ blobs: [StateBlob], _ commits: [CommitHeader], _ local: LocalBook,
                            _ synced: SyncedRecord?) async throws -> SyncDivergence {
        let common = synced.flatMap { synced in commits.first { $0.commitID == synced.commitId } }
        var known: Set<String> = []
        if let common, let before = try? await snapshot(common).blob { known = Set((before.named?.entries ?? []).map(\.value.digest)) }
        let versions = zip(tips, blobs).map { tip, blob in
            // Of the originals that are new, those that were named last.
            let latest = (blob.named?.entries ?? []).map(\.value).filter { !known.contains($0.digest) && $0.by != nil }.max { $0.at < $1.at }
            return SyncDivergence.Version(id: tip.commitID, title: tip.title.text, savedAt: SyncTime.date(tip.createdAt), mac: latest?.by?.text)
        }
        var divergence = SyncDivergence(id: id, title: local.title, reason: reason, versions: versions, mac: options.mac, savedAt: local.savedAt,
                                        commonVersionAt: common.flatMap { SyncTime.date($0.createdAt) }, suggestsCopy: true)
        if case .conflicts(let conflicts) = reason { divergence.suggestsCopy = conflicts.contains(where: \.isFileConflict) }
        return divergence
    }

    /// Makes sure that this Mac's version is somewhere else than in the book before that becomes another one: in `target`, or beside the book in a copy that was read
    /// again and compared, and that the disk has. Without a target the user asked for the copy, and it is made whatever is elsewhere. False when the book was edited meanwhile.
    private func keepCopy(_ local: LocalBook, _ synced: SyncedRecord?, replacedBy target: CommitHeader?, _ commits: [CommitHeader], _ outcome: inout SyncOutcome) async throws -> Bool {
        if let target {
            if [local.revision, local.state.betaMergeRevision].contains(target.bookStateRevision) { return true }
            // Not edited, and `target` follows it. That another version on the remote is just this one does not count: the book goes on without that.
            if let synced, local.revision == synced.bookStateRevision,
               CommitHistory(commits.map(\.commit)).isAncestor(ExactString(synced.commitId), of: ExactString(target.commitID)) { return true }
            // As far as a pull got that was given up: there is nothing of the user's in it.
            if synced == nil, try await session.syncRecord().abandoned?.bookStateRevision == local.revision { return true }
        }
        // Of an attempt before, which another edit or the network ended.
        if let copy = copies[local.revision], try await revision(ofCopy: copy, local) == local.revision {
            if !outcome.conflictCopies.contains(copy) { outcome.conflictCopies.append(copy) }
            return true
        }
        let copy = copyPlace(beside: local.saved.folder)
        try await session.copy(to: copy)
        outcome.conflictCopies.append(copy)
        let revision = try await SavedBook.ofCopy(copy, as: local.id, ownedFiles: LocalBook.ownedFiles)
        let copied = try LocalBook.state(revision).revision
        copies[copied] = copy
        if copied == local.revision { return true }
        // The book was edited before it was copied. If not, the next copy would be no better.
        let now = try await session.savedBook(ownedFiles: LocalBook.ownedFiles)
        if try LocalBook.state(now).revision == local.revision { throw SyncEngineError.copyDiffers(copy) }
        return false
    }
    private func revision(ofCopy copy: URL, _ local: LocalBook) async throws -> String? {
        guard FileManager.default.fileExists(atPath: copy.path), let book = try? await SavedBook.ofCopy(copy, as: local.id, ownedFiles: LocalBook.ownedFiles) else { return nil }
        return try? LocalBook.state(book).revision
    }

    /// `<Book> (Conflict 2026-11-21 14.33.05).imageflow`, in the time of this Mac, with a number where that is taken.
    private func copyPlace(beside folder: URL) -> URL {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = folder.pathExtension.lowercased() == "imageflow" ? folder.deletingPathExtension().lastPathComponent : folder.lastPathComponent
        let stem = "\(name) (Conflict \(format.string(from: options.now()))"
        var number = 1
        while true {
            let place = folder.deletingLastPathComponent().appendingPathComponent(stem + (number > 1 ? " \(number)" : "") + ").imageflow", isDirectory: true)
            if !FileManager.default.fileExists(atPath: place.path) { return place }
            number += 1
        }
    }
}
