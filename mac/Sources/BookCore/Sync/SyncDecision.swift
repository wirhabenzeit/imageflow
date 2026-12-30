/// What this Mac last synced of a book (`SyncedCommit` of src/sync-snapshot.ts). The records are by photo ID.
public struct SyncedCommit: Equatable, Sendable {
    public let commitID: String, bookStateRevision: String
    /// Of the originals, in the snapshot.
    public let photoDigests: [ExactString: String]
    /// Of the originals this Mac held then. One that has not changed since says nothing against a snapshot, however old it is.
    public let localDigests: [ExactString: String]
    /// For photos without a file: a key of the content, and a digest of the marks, that this Mac's own library showed then.
    public let localKeys: [ExactString: String], localMarks: [ExactString: String]
    public init(commitID: String, bookStateRevision: String, photoDigests: [ExactString: String], localDigests: [ExactString: String] = [:], localKeys: [ExactString: String] = [:], localMarks: [ExactString: String] = [:]) {
        self.commitID = commitID; self.bookStateRevision = bookStateRevision; self.photoDigests = photoDigests
        self.localDigests = localDigests; self.localKeys = localKeys; self.localMarks = localMarks
    }
}

/// What this Mac's sources show of the photos now, by photo ID.
public struct ObservedPhotos: Equatable, Sendable {
    /// Of the originals this Mac can read.
    public var digests: [ExactString: String]
    /// For photos without a file, of the content they show; for those that answered, of their marks.
    public var keys: [ExactString: String], marks: [ExactString: String]
    public init(digests: [ExactString: String] = [:], keys: [ExactString: String] = [:], marks: [ExactString: String] = [:]) { self.digests = digests; self.keys = keys; self.marks = marks }

    /// `noProperties`: the digest of the marks of a photo that has none, which is that of an empty string.
    public static let noMarks = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    /// `changedOriginals`: the photos whose original changed here since the last sync, whose facts here then win. An original
    /// that is as it was is merely older than the snapshot's.
    public func changedOriginals(since synced: SyncedCommit?) -> Set<ExactString> {
        Set(digests.filter { id, digest in
            guard let key = keys[id] else { return digest != synced?.localDigests[id] ?? synced?.photoDigests[id] }
            // A photo without a file: another Mac may show another version of it for good, so only this Mac's own view counts.
            return synced?.localKeys[id].map { $0 != key } ?? (synced?.photoDigests[id] == nil)
        }.keys)
    }
    /// `changedProperties`: the photos without a file whose marks changed here since the last sync, or that have some and
    /// were never recorded.
    public func changedMarks(since synced: SyncedCommit?) -> Set<ExactString> {
        Set(marks.filter { id, digest in digest != synced?.localMarks[id] ?? Self.noMarks }.keys)
    }
    /// `factsAhead`: whether this Mac knows something of a photo that the last synced snapshot lacks.
    public func areAhead(of synced: SyncedCommit) -> Bool {
        changedOriginals(since: synced).contains { digests[$0] != synced.photoDigests[$0] } || !changedMarks(since: synced).isEmpty
    }
}

/// `decideSync`: what a sync does (docs/decisions/0010, Milestone 1).
public enum SyncDecision: Equatable, Sendable {
    /// Finish the pull that was interrupted.
    case resume
    /// The commit this Mac last synced is not there: pushing would start a second history.
    case remoteBehind
    case initialPush
    /// The remote already holds this state: only record it.
    case adopt(CommitHeader)
    case push(CommitHeader)
    case inSync(CommitHeader)
    case fastForward(CommitHeader, thenPush: Bool)
    case diverged([CommitHeader])

    /// `commits`: every commit the remote lists. `isAhead`: this Mac knows a fact of a photo that the last synced snapshot
    /// lacks (`ObservedPhotos.areAhead`), which never makes a book diverge. `isNamed`: whether the book is the state with a revision (`SyncState.isNamed`), which counts by the version of the
    /// commit that has it.
    public static func make(isPullInProgress: Bool, tips: [CommitHeader], commits: [CommitHeader], lastSynced: SyncedCommit?, isNamed: (String) -> Bool, isAhead: Bool) -> SyncDecision {
        if isPullInProgress { return .resume }
        if let lastSynced, !commits.contains(where: { $0.commitID == lastSynced.commitID }) { return .remoteBehind }
        guard let tip = tips.first else { return .initialPush }
        if tips.count > 1 { return .diverged(tips) }
        let isThisState = isNamed(tip.bookStateRevision)
        guard let lastSynced else { return isThisState ? .adopt(tip) : .diverged([tip]) }
        let isEdited = !isNamed(lastSynced.bookStateRevision)
        if tip.commitID == lastSynced.commitID { return isEdited || isAhead ? .push(tip) : .inSync(tip) }
        if !isEdited { return .fastForward(tip, thenPush: isAhead) }
        return isThisState ? .adopt(tip) : .diverged([tip])
    }
}
