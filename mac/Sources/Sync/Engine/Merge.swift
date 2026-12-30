import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules

extension SyncEngine {
    /// The versions of the remote and this Mac's are not one line, and are joined.
    ///
    /// With one version on the remote the book here takes in the merge, and sends it like any edit: a crash in between leaves a book with edits after the version it last synced.
    ///
    /// With several, they are joined on the remote, and the book then takes that in like a version of another Mac. This Mac's edits go there first, as one more version. So the
    /// merge is made of what every Mac can read, and is the same on whatever Mac: **it is named by what is in it**, and Macs that join the same versions at the same time send
    /// one commit. None has to wait for another.
    func join(_ tips: [CommitHeader], _ commits: [CommitHeader], _ local: LocalBook, _ remoteID: String, _ synced: SyncedRecord?, _ request: inout Request,
              _ outcome: inout SyncOutcome) async throws -> Step {
        let id = Self.id(tips, local, synced)
        // It names all that a divergence is made of, so a sync that asks again, as a timer does, finds the same without reading or merging anything.
        if request.asksOnly, let known = lastDivergence, known.id == id { return .done(.diverged(known)) }
        var choices: MergeChoices?, keepsCopy = false
        switch request {
        case .sync, .goOn, .look: break
        case .resolve(let asked, let given, let keepingCopy):
            // Of what the user saw nothing else is decided. Without choices the merge says what there is to decide now.
            if asked == id { (choices, keepsCopy) = (given, keepingCopy) }
        case .keepBoth(let asked, let version):
            guard asked == id else { break }
            guard let target = tips.count == 1 ? tips[0] : tips.first(where: { $0.commitID == version }) else { throw SyncEngineError.versionNeeded }
            if synced?.commitId != target.commitID || synced.map({ local.isNamed(by: $0.bookStateRevision) }) != true {
                // Everything is here and checked before the copy is made: a remote that is still arriving leaves no stray one.
                try await stage(snapshot(target).blob.content, [:], local)
                guard try await keepCopy(local, synced, replacedBy: target, commits, &outcome), try await pull(target, local, synced, &outcome) else { return .again }
            }
            // The other versions are not in the book. They are joined with it now, or asked about, or kept beside it, too.
            request = .goOn(with: target.commitID)
            return .again
        }

        let versions = Array(zip(tips, try await blobs(of: tips)))
        // A commit has at most 16 parents. The next step joins the rest.
        let others = Array(versions.filter { $0.0.commitID != synced?.commitId }.prefix(15))
        guard let synced else { return .done(.diverged(try await divergence(id, .noCommonVersion, versions, commits, local, nil))) }
        let isEdited = !local.isNamed(by: synced.bookStateRevision)
        let past = Past(commits, mine: synced.commitId), mine = Version(id: Past.here, book: local.state.portable), theirs = others.map(Version.init)
        var merge = Joined?.none, parents = others.map(\.0) + tips.filter { $0.commitID == synced.commitId }
        do {
            if tips.count > 1, let clean = try await clean(isEdited ? theirs + [mine] : versions.prefix(16).map(Version.init), past, local) {
                (merge, parents) = (clean, Array(tips.prefix(16)))
            } else {
                // Something is to be decided: as this Mac's version against each of the others.
                let joined = try await joined([mine] + theirs, past, local, choices)
                guard joined.isDecided else { return .done(.diverged(try await divergence(id, .conflicts(joined.conflicts), versions, commits, local, synced))) }
                merge = joined
                if choices != nil { outcome.settled = joined.conflicts }
            }
        } catch let refusal as NotMergeable {
            guard case .goOn(synced.commitId) = request, !isEdited, tips.count > 1, let target = parents.last, target.commitID == synced.commitId else {
                return .done(.diverged(try await divergence(id, .notMergeable(refusal.reason), versions, commits, local, synced)))
            }
            // The user has chosen this one. What cannot be joined with it is kept as a book of its own, and only then is this the one version of the remote.
            let kept = try await snapshot(target).blob
            for (tip, blob) in others where try !isSame(blob, kept) { try await keepCopy(of: tip, blob, local, &outcome) }
            if isConverted, target.bookFormat == nil {
                let made = try makeSnapshot(of: kept.book.converted(), following: [kept], kept.facts)
                try await send(joining: parents, made.state.revision, target.title.text, made.blob, made.bytes, remoteID, synced, &outcome)
            } else {
                guard let bytes = try await remote.blob(.content(local.id, digest: target.stateDigest)) else { throw SyncFormatError.incomplete }
                try await send(joining: parents, target.bookStateRevision, target.title.text, kept, bytes, remoteID, synced, &outcome)
            }
            request = .sync
            return .again
        }
        if request.isLook { throw WouldWrite(look: .joins(tips.last.flatMap { SyncTime.date($0.createdAt) })) }
        guard let merge else { return .again }

        try await stage(merge.version.content, joinedTexts, local)
        if keepsCopy, try await !keepCopy(local, synced, replacedBy: nil, commits, &outcome) { return .again }
        guard tips.count > 1 else {
            guard try await take(merge.version, joinedWith: versions[0].0, versions[0].1, local, synced, &outcome) else { return .again }
            request = .sync
            return .again
        }
        if isEdited {
            guard let last = commits.first(where: { $0.commitID == synced.commitId }) else { throw SyncFormatError.incomplete }
            let sent = try await send(local, following: [last], remoteID, synced, &outcome)
            // The decisions are about these versions, and stay good as long as there is no other.
            request = choices.map { .resolve(Self.id(CommitHeader.tips(of: commits + [sent.header]), local, sent.record), $0, keepingCopy: false) } ?? .sync
            return .again
        }
        parents = CommitHeader.tips(of: parents)
        let blobs = try await blobs(of: parents), made = try makeSnapshot(of: merge.version, following: blobs, try await facts(of: parents, blobs, past))
        let texts = Set(made.blob.content.allValues.compactMap(\.string))
        for (digest, bytes) in joinedTexts where texts.contains(digest) { try await remote.put(try .content(local.id, digest: digest), .bytes(bytes)) }
        try await send(joining: parents, made.state.revision, made.state.project.string("title") ?? "", made.blob, made.bytes, remoteID, synced, &outcome)
        remember(made.blob, made.digest)
        outcome.pulled += parents.map(\.commitID).filter { $0 != synced.commitId && !outcome.pushed.contains($0) && !outcome.pulled.contains($0) }
        request = .sync
        return .again
    }

    /// Takes a merge with the one version of the remote into the book, which has last synced that version then; what else is in it counts as edits since.
    private func take(_ merged: BookVersion, joinedWith tip: CommitHeader, _ blob: StateBlob, _ local: LocalBook, _ synced: SyncedRecord, _ outcome: inout SyncOutcome) async throws -> Bool {
        let photos = merged.photos, changedHere = changedHere(local, synced, blob, photos: photos)
        var version = StagedVersion(try SyncedSnapshot(merged), basedOn: local.revision,
                                    record: SyncedRecord(tip, revision: try blob.revision(for: tip), facts: blob.facts, local: local, before: synced, photos: photos, ahead: changedHere))
        version.stateRevision = try merged.revision()
        version.previousCommit = synced.commitId
        try addFacts(blob.facts, photos: photos, local, changedHere.originals, to: &version)
        guard try await take(version, &outcome) else { return false }
        outcome.pulled.append(tip.commitID)
        return true
    }
    /// Sends a commit that follows all of `parents`, which are in the order of `CommitHeader.tips`. All that its snapshot refers to is on the remote.
    private func send(joining parents: [CommitHeader], _ revision: String, _ title: String, _ blob: StateBlob, _ snapshot: Data, _ remoteID: String, _ synced: SyncedRecord, _ outcome: inout SyncOutcome) async throws {
        let header = try CommitHeader(joining: CommitHeader.tips(of: parents), bookStateRevision: revision, title: title, stateDigest: SyncDigest.of(snapshot), bookFormat: blob.bookFormat)
        try Task.checkCancellation()
        try await send(header, snapshot, nil, remoteID, synced, &outcome)
    }

    private func blobs(of tips: [CommitHeader]) async throws -> [StateBlob] {
        var blobs: [StateBlob] = []
        for tip in tips { blobs.append(try await snapshot(tip).blob) }
        return blobs
    }

    /// Names what a decision is about: these versions, this state of the book here, and what both began with.
    private static func id(_ tips: [CommitHeader], _ local: LocalBook, _ synced: SyncedRecord?) -> String {
        SyncDigest.of(Data((tips.map(\.commitID) + [local.revision, synced?.commitId ?? ""]).joined(separator: ",").utf8))
    }

    // MARK: - Merging

    /// The commits of the remote, and this Mac's version as one more, after the version it last synced.
    private struct Past {
        static let here = "this Mac"
        let headers: [CommitHeader], commits: [Commit]
        init(_ headers: [CommitHeader], mine synced: String) {
            self.headers = headers
            commits = headers.map(\.commit) + [Commit(id: ExactString(Self.here), parents: [ExactString(synced)], createdAt: "")]
        }
        /// The latest versions that are in one of `versions` and in `other`, in the order of `CommitHeader.tips`. More than one when Macs have joined the same versions differently.
        func common(_ versions: [String], and other: String) -> [CommitHeader] {
            let both = ExactString("both"), history = CommitHistory(commits + [Commit(id: both, parents: versions.map(ExactString.init), createdAt: "")])
            let common = Set(history.commonAncestors(of: both, and: ExactString(other)).map(\.id.text))
            return CommitHeader.tips(of: headers.filter { common.contains($0.commitID) })
        }
    }
    private struct Version {
        let id: String, book: BookVersion
        init(id: String, book: BookVersion) { (self.id, self.book) = (id, book) }
        init(_ version: (CommitHeader, StateBlob)) { self.init(id: version.0.commitID, book: version.1.book) }
    }
    private struct Joined {
        let version: BookVersion, conflicts: [MergeConflict], isDecided: Bool
    }
    private struct NotMergeable: Error { let reason: String }

    /// Joins versions, one after the other, each from what it has in common with those before.
    private func joined(_ versions: [Version], _ past: Past, _ local: LocalBook, _ choices: MergeChoices?) async throws -> Joined {
        // All in the newest format, if the book is in that anywhere.
        let converts = isConverted || versions.contains { !$0.book.isLegacy }
        let versions = converts ? versions.map { Version(id: $0.id, book: $0.book.converted()) } : versions
        var inBook = [versions[0].id], version = versions[0].book, conflicts: [MergeConflict] = [], isDecided = true, found: Set<ExactString> = []
        for next in versions.dropFirst() {
            let begin = try await base(past.common(inBook, and: next.id), past, local), base = converts ? begin.converted() : begin, texts = try await texts(base.content, version.content, next.book.content, local)
            // With several versions one place can be in question more than once.
            let prefix = versions.count > 2 ? next.id + " " : ""
            var given = choices ?? MergeChoices()
            given.byID = [:]
            for (id, side) in choices?.byID ?? [:] where id.text.hasPrefix(prefix) { given.byID[ExactString(String(id.text.dropFirst(prefix.count)))] = side }
            do {
                let merged = try mergeBooks(base: base, local: version, remote: next.book, texts: texts, choices: given)
                for conflict in merged.conflicts {
                    if given.defaultSide == nil && given.byID[ExactString(conflict.id)] == nil { isDecided = false }
                    let whole = conflict.between(version, next.book, since: base), name = ExactString(prefix + conflict.id)
                    if let seen = choices?.seen, seen[name] != whole.content { isDecided = false }
                    found.insert(name)
                    conflicts.append(prefix.isEmpty ? whole : whole.named(name.text))
                }
                version = try book(of: merged)
                _ = try version.revision()
            } catch { throw NotMergeable(reason: error.localizedDescription) }
            inBook.append(next.id)
        }
        // One that is not in question any more was answered for something else, too.
        if let choices, choices.seen != nil, !conflicts.isEmpty, !found.isSuperset(of: choices.byID.keys) { isDecided = false }
        return Joined(version: version, conflicts: conflicts, isDecided: isDecided)
    }
    /// The merge of versions that nobody has to decide anything about, which is the same on every Mac; nil when there is none.
    private func clean(_ versions: [Version], _ past: Past, _ local: LocalBook) async throws -> Joined? {
        do {
            let joined = try await joined(versions, past, local, nil)
            return joined.conflicts.isEmpty ? joined : nil
        } catch is NotMergeable { return nil }
    }

    private func book(of merged: MergedBook) throws -> BookVersion {
        let content = JObject()
        for (path, source) in merged.content.entries {
            switch source {
            case .base(let digest) where isDisputed(digest): continue
            case .local(let digest), .remote(let digest), .base(let digest): content[path] = .string(digest)
            case .merged(let text):
                let bytes = Data(text.utf8), digest = SyncDigest.of(bytes)
                joinedTexts[digest] = bytes
                content[path] = .string(digest)
            }
        }
        return try BookVersion(merged: merged, content: content)
    }

    /// What both sides of a merge began with, when these are the latest versions both have. Several are joined, as from one of them alone what the others brought would look
    /// like an edit of one side, and taking it back like nothing. If they do not join by themselves, Macs have decided that, maybe differently: then it is what all
    /// decisions leave as it is (`agreement`). Without a common version it is an empty book, and all that differs is a conflict.
    private func base(_ common: [CommitHeader], _ past: Past, _ local: LocalBook) async throws -> BookVersion {
        guard let first = common.first else { return BookVersion(project: JObject(), photos: JObject(), content: JObject()) }
        guard common.count > 1 else { return try await snapshot(first).blob.book }
        let names = common.map(\.commitID)
        if let known = bases[names] { return known }
        let versions = zip(common, try await blobs(of: common)).map(Version.init)
        let base: BookVersion
        if let clean = try await clean(versions, past, local) { base = clean.version } else {
            // Each of them goes before the others once, so whatever is in question between any two comes out differently.
            var ways: [BookVersion] = [], first = MergeChoices(defaultSide: .local)
            first.isStrict = true
            do {
                for (n, version) in versions.enumerated() {
                    let others = versions.enumerated().filter { $0.offset != n }.map(\.element)
                    ways.append(try await joined([version] + others, past, local, first).version)
                }
            } catch is NotMergeable { ways = BookVersion.alike(versions.map(\.book)) }
            base = agreement(of: ways) ?? versions[0].book
        }
        bases[names] = base
        return base
    }
    /// What versions say of their photos, together.
    private func facts(of versions: [CommitHeader], _ blobs: [StateBlob], _ past: Past) async throws -> JObject {
        var facts = blobs[0].facts, inBook = [versions[0].commitID]
        for (next, blob) in zip(versions, blobs).dropFirst() {
            facts = PushedFacts.joined(facts, blob.facts, since: try await self.blobs(of: past.common(inBook, and: next.commitID)).map(\.facts))
            inBook.append(next.commitID)
        }
        return facts
    }

    /// The texts that both sides changed, to be joined by line. One that is no text, or very long, is left out: then it is one side's or the other's, whole.
    private func texts(_ base: JObject, _ mine: JObject, _ theirs: JObject, _ local: LocalBook) async throws -> [ExactString: TextVersions] {
        func text(_ digest: String) async throws -> String? {
            var bytes = joinedTexts[digest]
            if bytes == nil, let file = local.place(of: digest), let found = try? Data(contentsOf: file), SyncDigest.of(found) == digest { bytes = found }
            if bytes == nil {
                do { bytes = try await remote.blob(.content(local.id, digest: digest)) } catch SyncRemoteError.damaged {}
            }
            guard let bytes else { throw SyncFormatError.incomplete }
            return bytes.count > 5 << 20 || bytes.contains(0) ? nil : String(validating: bytes, as: UTF8.self)
        }
        var texts: [ExactString: TextVersions] = [:]
        for path in conflictingTextPaths(base: base, local: mine, remote: theirs) {
            guard let a = mine.string(path), let b = theirs.string(path), let one = try await text(a), let other = try await text(b) else { continue }
            var before: String?
            if let digest = base.string(path), !isDisputed(digest) {
                before = try await text(digest)
                if before == nil { continue }
            }
            texts[ExactString(path)] = TextVersions(base: before, local: one, remote: other)
        }
        return texts
    }

    // MARK: - What cannot be joined

    private func divergence(_ id: String, _ reason: SyncDivergence.Reason, _ all: [(CommitHeader, StateBlob)], _ commits: [CommitHeader], _ local: LocalBook,
                            _ synced: SyncedRecord?) async throws -> SyncDivergence {
        let common = synced.flatMap { synced in commits.first { $0.commitID == synced.commitId } }
        var known: Set<String> = []
        if let common, let before = try? await snapshot(common).blob { known = Set((before.named?.entries ?? []).map(\.value.digest)) }
        let versions = all.map { tip, blob in
            // Of the originals that are new, those that were named last.
            let latest = (blob.named?.entries ?? []).map(\.value).filter { !known.contains($0.digest) && $0.by != nil }.max { $0.at < $1.at }
            return SyncDivergence.Version(id: tip.commitID, title: tip.title.text, savedAt: SyncTime.date(tip.createdAt), mac: latest?.by?.text,
                                          project: Data(JSONText.file(blob.project)), photos: Data(JSONText.file(blob.photos)), facts: Data(JSONText.file(blob.facts)))
        }
        var divergence = SyncDivergence(id: id, title: local.title, reason: reason, versions: versions, mac: options.mac, savedAt: local.savedAt,
                                        commonVersionAt: common.flatMap { SyncTime.date($0.createdAt) }, suggestsCopy: true)
        divergence.facts = Data(JSONText.file(local.facts))
        if case .conflicts(let conflicts) = reason { divergence.suggestsCopy = conflicts.contains { $0.isFileConflict || $0.givesUpFile } }
        return divergence
    }

    /// Makes sure that this Mac's version is somewhere else than in the book before that becomes another one: in `target`, or beside the book in a copy that was read
    /// again and compared, and that the disk has. Without a target the user asked for the copy, and it is made whatever is elsewhere. False when the book was edited meanwhile.
    private func keepCopy(_ local: LocalBook, _ synced: SyncedRecord?, replacedBy target: CommitHeader?, _ commits: [CommitHeader], _ outcome: inout SyncOutcome) async throws -> Bool {
        if let target {
            if local.isNamed(by: target.bookStateRevision) { return true }
            // Not edited, and `target` follows it. That another version on the remote is just this one does not count: the book goes on without that.
            if let synced, local.isNamed(by: synced.bookStateRevision),
               CommitHistory(commits.map(\.commit)).isAncestor(ExactString(synced.commitId), of: ExactString(target.commitID)) { return true }
            // As far as a pull got that was given up: there is nothing of the user's in it.
            if synced == nil, let revision = try await session.syncRecord().abandoned?.bookStateRevision, local.isNamed(by: revision) { return true }
        }
        // Of an attempt before, which another edit or the network ended.
        if let copy = copies[local.revision], try await isCopy(copy, of: [local.revision], local) {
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
        guard try LocalBook.state(now).revision == local.revision else { return false }
        copies[copied] = nil
        throw await refused(copy, &outcome)
    }
    /// A copy that was just made and does not hold what it is to hold: the next attempt makes another, so it goes again.
    private func refused(_ copy: URL, _ outcome: inout SyncOutcome) async -> SyncEngineError {
        outcome.conflictCopies.removeAll { $0 == copy }
        try? await session.removeCopy(copy)
        return .copyDiffers(copy)
    }
    /// Makes sure that a version of the remote lies beside the book as a book of its own, with all that is known of it here and there: it is about to be none of the latest.
    private func keepCopy(of tip: CommitHeader, _ blob: StateBlob, _ local: LocalBook, _ outcome: inout SyncOutcome) async throws {
        let revision = try blob.revision(for: tip), files = FileManager.default
        // Beside a book that is converted it is written so, too. What the conversion of a book made by hand says otherwise is a state of its own.
        let names = blob.book.isLegacy ? [revision, try blob.book.converted().revision()] : [revision]
        // Nobody asks for them again: the copy does not sync, and this version is none of the latest soon.
        try await keepPreviews(local, blob)
        /// The originals that have not arrived yet from the Mac that has them. The copy shows their previews.
        func tellWhatIsMissing(in copy: URL) {
            let missing = blob.originals.keys.filter { id in PushedFacts.place(of: blob.photos.object(id)).map { !files.fileExists(atPath: copy.appendingPathComponent($0).path) } ?? false }
            if !missing.isEmpty { outcome.missingInCopies[copy] = missing.sorted() }
        }
        if let copy = copies[revision], try await isCopy(copy, of: names, local) {
            tellWhatIsMissing(in: copy)
            if !outcome.conflictCopies.contains(copy) { outcome.conflictCopies.append(copy) }
            return
        }
        // On the volume of the book, where the copy of a file takes no space.
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: local.saved.folder, create: true)
        defer { try? files.removeItem(at: folder) }
        /// False when neither this Mac nor the remote has it.
        func get(_ key: BlobKey, _ digest: String, _ path: String, here: URL?) async throws -> Bool {
            let place = folder.appendingPathComponent(path), files = FileManager.default
            try files.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let here, (try? files.copyItem(at: here, to: place)) != nil {
                if try await SyncDigest.of(file: place) == digest { return true }
                try files.removeItem(at: place)
            }
            return try await remote.download(key, to: place, sha256: digest)
        }
        for (path, digest) in blob.content.entries {
            guard let digest = digest.string, try await get(.content(local.id, digest: digest), digest, path, here: local.place(of: digest)) else { throw SyncFormatError.incomplete }
        }
        for (id, original) in blob.originals.entries {
            guard let path = PushedFacts.place(of: blob.photos.object(id)), !files.fileExists(atPath: folder.appendingPathComponent(path).path) else { continue }
            let here = local.pictures.files[id].flatMap { $0.digest == original.digest ? $0.url : nil }
            _ = try await get(.original(local.id, digest: original.digest, ext: original.ext), original.digest, path, here: here)
        }
        let manifests = try SyncedSnapshot(blob.book).manifests(project: local.saved.project, photos: local.saved.photos)
        for (name, bytes) in [("project.json", manifests.project), ("photos.json", manifests.photos), ("assets-meta.json", Data(JSONText.compact(Value(.object(blob.assetsMeta)))))] {
            try bytes.write(to: folder.appendingPathComponent(name))
        }
        // It does not sync, so nothing brings them later.
        try BookMirror.put(try await MirrorReadings.copies(of: blob, local.id, remote), in: folder)
        let copy = copyPlace(beside: local.saved.folder)
        try await session.makeBook(of: folder, at: copy)
        outcome.conflictCopies.append(copy)
        guard try await isCopy(copy, of: names, local) else { throw await refused(copy, &outcome) }
        copies[revision] = copy
        tellWhatIsMissing(in: copy)
    }
    /// Whether the book at `copy` is the state with one of these revisions, whatever format it was written in.
    private func isCopy(_ copy: URL, of revisions: [String], _ local: LocalBook) async throws -> Bool {
        guard FileManager.default.fileExists(atPath: copy.path), let book = try? await SavedBook.ofCopy(copy, as: local.id, ownedFiles: LocalBook.ownedFiles) else { return false }
        guard let state = try? LocalBook.state(book) else { return false }
        return revisions.contains(where: state.isNamed)
    }
    /// Whether two versions of the remote are one state, each by whatever version of the format it has.
    private func isSame(_ one: StateBlob, _ other: StateBlob) throws -> Bool {
        let books = BookVersion.alike([one.book, other.book])
        return try books[0].revision() == books[1].revision()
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
