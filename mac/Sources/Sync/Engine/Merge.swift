import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules

extension SyncEngine {
    /// The versions of the remote and this Mac's are not one line. They are joined here first, and what comes of it is sent like any edit: a crash in between leaves a
    /// book with edits after the version it last synced.
    ///
    /// `known`: versions that are in the book here already.
    func join(_ tips: [CommitHeader], _ known: Set<String>, _ commits: [CommitHeader], _ local: LocalBook, _ synced: SyncedRecord?, _ request: inout Request,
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
            guard try await keepCopy(local, synced, tips, &outcome) else { return .again }
            let pulled = outcome.pulled.count, step = try await pull(target, local, synced, &outcome)
            guard outcome.pulled.count > pulled else { return step }
            joined = (target.commitID, Set(tips.map(\.commitID)))
            request = .sync(automatic: false)
            return step
        }

        let blobs = try await versions(tips)
        let merge: Merge
        switch try await merged(tips, blobs, known, commits, local, synced, choices) {
        case .failure(let refusal): return .done(.diverged(try await divergence(id, refusal.reason, tips, blobs, commits, local, synced)))
        case .success(let made): merge = made
        }
        let last = tips[tips.count - 1]
        let facts = PushedFacts.combined(blobs).facts
        let photos = merge.version.photos, changedHere = changedHere(local, synced, photos: photos)
        // The book has last synced the latest of them, and what else is in it counts as edits since.
        var version = StagedVersion(try SyncedSnapshot(merge.version), basedOn: local.revision,
                                    record: SyncedRecord(last, revision: try blobs[blobs.count - 1].revision(for: last), facts: blobs[blobs.count - 1].facts, local: local, before: synced, photos: photos, ahead: changedHere))
        version.stateRevision = try merge.version.revision()
        version.previousCommit = synced?.commitId
        try addFacts(facts, photos: photos, local, changedHere.originals, to: &version)
        try await stage(merge.version.content, merge.made, local)
        if keepsCopy, try await !keepCopy(local, synced, tips, &outcome) { return .again }
        guard try await take(version, &outcome) else { return .again }
        outcome.pulled += tips.map(\.commitID).filter { $0 != synced?.commitId && !known.contains($0) }
        joined = (last.commitID, known.union(tips.map(\.commitID)))
        request = .sync(automatic: request.isAutomatic)
        return .again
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

    /// Joins the versions into the book here, one after the other, each from the version that both have in their past.
    private func merged(_ tips: [CommitHeader], _ blobs: [StateBlob], _ known: Set<String>, _ commits: [CommitHeader], _ local: LocalBook, _ synced: SyncedRecord?,
                        _ choices: MergeChoices?) async throws -> Result<Merge, NotMerged> {
        guard let synced else { return .failure(NotMerged(reason: .noCommonVersion)) }
        let here = "this Mac", others = zip(tips, blobs).filter { $0.0.commitID != synced.commitId && !known.contains($0.0.commitID) }
        var inBook = [synced.commitId] + known.sorted()
        var version = local.state.portable, made: [String: Data] = [:], conflicts: [MergeConflict] = [], isDecided = true
        for (tip, blob) in others {
            // The book here, as a commit that follows all that is in it.
            let history = CommitHistory(commits.map(\.commit) + [Commit(id: ExactString(here), parents: inBook.map(ExactString.init), createdAt: "")])
            guard let common = history.commonAncestor(of: ExactString(here), and: ExactString(tip.commitID)), let header = commits.first(where: { $0.commitID == common.id.text }) else {
                return .failure(NotMerged(reason: .noCommonVersion))
            }
            let base = try await snapshot(header).blob
            let texts = try await texts(base.content, version.content, blob.content, made, local)
            // With several versions one place can be in question more than once.
            let prefix = others.count > 1 ? tip.commitID + " " : ""
            var given = MergeChoices(defaultSide: choices?.defaultSide)
            for (id, side) in choices?.byID ?? [:] where id.text.hasPrefix(prefix) { given.byID[ExactString(String(id.text.dropFirst(prefix.count)))] = side }
            do {
                let merged = try mergeBooks(base: base.book, local: version, remote: blob.book, texts: texts, choices: given)
                for conflict in merged.conflicts {
                    if given.defaultSide == nil && given.byID[ExactString(conflict.id)] == nil { isDecided = false }
                    conflicts.append(prefix.isEmpty ? conflict : conflict.named(prefix + conflict.id))
                }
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
                version = try BookVersion(merged: merged, content: content)
                _ = try version.revision()
            } catch { return .failure(NotMerged(reason: .notMergeable(error.localizedDescription))) }
            inBook.append(tip.commitID)
        }
        return isDecided ? .success(Merge(version: version, made: made)) : .failure(NotMerged(reason: .conflicts(conflicts)))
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

    /// Makes sure that this Mac's version is somewhere else than in the book before that becomes another one: on the remote, or beside the book in a copy that was read
    /// again and compared, and that the disk has. False when the book was edited meanwhile.
    private func keepCopy(_ local: LocalBook, _ synced: SyncedRecord?, _ tips: [CommitHeader], _ outcome: inout SyncOutcome) async throws -> Bool {
        let revisions = [local.revision, local.state.betaMergeRevision]
        if local.revision == synced?.bookStateRevision || tips.contains(where: { revisions.contains($0.bookStateRevision) }) { return true }
        // As far as a pull got that was given up: there is nothing of the user's in it.
        if synced == nil, try await session.syncRecord().abandoned?.bookStateRevision == local.revision { return true }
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
