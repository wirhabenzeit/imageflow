import Foundation

// The three-way merge of two versions of a book (ADR 0010), and its result. mac/Tests/BookCoreTests/Fixtures/merge has what the Electron app made of the same versions.

public enum MergeSide: String, Sendable { case local, remote }

/// One version of a book: the two manifests as a snapshot has them, and the digest of every content file by its path.
public struct BookVersion: Sendable {
    public let project: Record, photos: Record, content: Record
    public init(project: Record, photos: Record, content: Record) { (self.project, self.photos, self.content) = (project, photos, content) }
    fileprivate var working: WorkingVersion { WorkingVersion(version: version, project: project.object, photos: photos.object, content: content.object) }
}
/// The same as the merge works on it, which changes the records in place and shares them with its result.
struct WorkingVersion { let version: SyncVersion, project: JObject, photos: JObject, content: JObject }

/// The three versions of a text that both sides changed.
public struct TextVersions: Sendable {
    public let base: String?, local: String, remote: String
    public init(base: String?, local: String, remote: String) { self.base = base; self.local = local; self.remote = remote }
}

public struct MergeConflict: Sendable {
    public enum Kind: String, Sendable {
        case bookField = "book-field", bookParam = "book-param", cover, spreadOrder = "spread-order", spreadDeleteEdit = "spread-delete-edit"
        case spreadField = "spread-field", spreadParam = "spread-param", box, boxParam = "box-param", elementParam = "element-param", photo
        case textRef = "text-ref", fileRef = "file-ref", textContent = "text-content", fileContent = "file-content", templateFile = "template-file"
    }
    /// Names the conflict in a choice (`MergeChoices.byID`), and stays the same when the merge is repeated.
    public let id: String
    public let kind: Kind
    public let path: [String]
    /// Where it is, for the reader: "Spread “overview” → map → zoom".
    public let location: String
    /// The place and what became of it.
    public let label: String
    public let localSummary: String, remoteSummary: String
    /// The side the merged book has.
    public let winner: MergeSide
    /// Names what both versions have there (`between`): the summaries of two conflicts may be the same though what they are about is not. Empty until it was asked for.
    public internal(set) var content = ""
    /// Whether a text or file of this Mac leaves the book if the other side is chosen (`between`).
    public internal(set) var givesUpFile = false
    /// Whole files or overlapping texts, for which the app suggests keeping a copy.
    public var isFileConflict: Bool { kind == .templateFile || kind == .fileContent || kind == .textContent }
    /// The same under another ID: where several merges follow each other, each has conflicts of its own.
    public func named(_ id: String) -> MergeConflict {
        MergeConflict(id: id, kind: kind, path: path, location: location, label: label, localSummary: localSummary, remoteSummary: remoteSummary, winner: winner, content: content, givesUpFile: givesUpFile)
    }
}

/// How the user settled conflicts of an earlier merge of the same versions.
public struct MergeChoices: Sendable {
    public var defaultSide: MergeSide?, byID: [ExactString: MergeSide]
    /// `defaultSide` wins every conflict without a choice of its own, also where it has removed what the other side edited or uses. Otherwise the side that still has it does.
    public var isStrict = false
    /// For choices about other versions than those that are merged: what every conflict was about that has one, as `MergeConflict.content`, by its ID. A choice holds only if its conflict
    /// comes up again and is about the same. nil when they are about just these versions. `mergeBooks` does not look at it, whoever calls that does.
    public var seen: [ExactString: String]?
    public init(defaultSide: MergeSide? = nil, byID: [ExactString: MergeSide] = [:]) { self.defaultSide = defaultSide; self.byID = byID }
}

public struct MergedBook: Sendable {
    /// Where a content file of the merged book comes from: a version, by the digest there, or the merge of its text.
    public enum Content: Equatable, Sendable { case local(String), remote(String), base(String), merged(String) }
    public let project: Record, photos: Record
    public let content: OrderedMap<Content>
    public let conflicts: [MergeConflict]
}

/// The two versions cannot be merged; the app then keeps a conflict copy.
public struct MergeRefused: Error, Equatable, LocalizedError {
    public let reason: String
    init(_ reason: String) { self.reason = reason }
    public var errorDescription: String? { reason }
}

/// `mergeBookStates`: what each side changed since `base`, together. Where both changed the same value the preferred side
/// wins, and the conflict is reported. If one side is of the newest format, all are taken in it (`BookVersion.alike`), and so is what comes of it.
public func mergeBooks(base: BookVersion, local: BookVersion, remote: BookVersion, texts: [ExactString: TextVersions] = [:],
                       prefer: MergeSide = .remote, choices: MergeChoices = MergeChoices()) throws -> MergedBook {
    let merger = Merger(prefer: choices.defaultSide ?? prefer, byID: choices.byID, isStrict: choices.isStrict)
    let versions = BookVersion.alike([base, local, remote]).map(\.working)
    return try merger.merge(versions[0], versions[1], versions[2], texts)
}

/// `conflictingTextPaths`: the texts both sides changed, which the merge needs in `texts`. The arguments are the
/// `content` of the versions.
public func conflictingTextPaths(base: Record, local: Record, remote: Record) -> [String] {
    unionKeys(local, remote).filter { path in
        guard path.begins(with: "texts/"), let l = local.string(path), let r = remote.string(path) else { return false }
        let b = base.string(path)
        return !sameBytes(l, r) && !(b.map { sameBytes($0, l) || sameBytes($0, r) } ?? false)
    }.sorted(by: precedes)
}

/// `formatMergeConflicts`: the first conflicts in one line, for a notice.
public func summary(of conflicts: [MergeConflict], maxShown: Int = 3) -> String {
    let shown = conflicts.prefix(maxShown).map(\.label).joined(separator: "; ")
    return conflicts.count > maxShown ? shown + "; and \(conflicts.count - maxShown) more" : shown
}
