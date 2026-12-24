import Foundation

/// A saved state in the history of a synced book, as far as finding a common ancestor needs it.
public struct Commit: Equatable, Sendable {
    public let id: ExactString, parents: [ExactString], createdAt: String
    public init(id: ExactString, parents: [ExactString], createdAt: String) { self.id = id; self.parents = parents; self.createdAt = createdAt }
}

/// `isAncestor` and `findCommonAncestor` of src/sync-merge.ts.
public struct CommitHistory {
    private let commits: [ExactString: Commit]
    public init(_ commits: [Commit]) { self.commits = Dictionary(commits.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last }) }

    /// A commit counts as its own ancestor. A parent need not be known itself.
    public func isAncestor(_ ancestor: ExactString, of descendant: ExactString) -> Bool {
        var seen: Set<ExactString> = [descendant], queue = [descendant]
        while let id = queue.popLast() {
            if id == ancestor { return true }
            queue += (commits[id]?.parents ?? []).filter { seen.insert($0).inserted }
        }
        return false
    }

    /// The nearest state two commits have in common; nil when their histories do not meet. Of several that are not
    /// ancestors of each other, the least far from both, then the latest.
    public func commonAncestor(of a: ExactString, and b: ExactString) -> Commit? {
        nearestCommon(of: a, and: b).reduce(nil) { best, next -> (commit: Commit, far: Int, sum: Int)? in
            guard let best else { return next }
            if (next.far, next.sum) != (best.far, best.sum) { return (next.far, next.sum) < (best.far, best.sum) ? next : best }
            let (new, old) = (next.commit, best.commit)
            return Self.isAfter(new.createdAt, old.createdAt) || sameBytes(new.createdAt, old.createdAt) && Self.isAfter(new.id.text, old.id.text) ? next : best
        }?.commit
    }
    /// All states two commits have in common that are not behind another one: more than one when two Macs have each joined the same versions.
    public func commonAncestors(of a: ExactString, and b: ExactString) -> [Commit] { nearestCommon(of: a, and: b).map(\.commit) }

    private func nearestCommon(of a: ExactString, and b: ExactString) -> [(commit: Commit, far: Int, sum: Int)] {
        let fromA = distances(from: [a]), distanceFromB = Dictionary(distances(from: [b]).map { ($0.commit.id, $0.distance) }, uniquingKeysWith: min)
        let common = fromA.compactMap { commit, distance in distanceFromB[commit.id].map { (commit: commit, far: max(distance, $0), sum: distance + $0) } }
        // A shared ancestor behind another shared one is not the nearest.
        let behind = Set(distances(from: common.flatMap(\.commit.parents)).map(\.commit.id))
        return common.filter { !behind.contains($0.commit.id) }
    }

    /// The known ones of these commits and all their ancestors, nearest first.
    private func distances(from starts: [ExactString]) -> [(commit: Commit, distance: Int)] {
        var found = unique(starts).compactMap { commits[$0] }.map { (commit: $0, distance: 0) }, seen = Set(starts), at = 0
        while at < found.count {
            for parent in found[at].commit.parents {
                if let commit = commits[parent], seen.insert(parent).inserted { found.append((commit, found[at].distance + 1)) }
            }
            at += 1
        }
        return found
    }
    /// `a.localeCompare(b) > 0`, the only comparison of the merge that depends on a language. Dates and UUIDs come here,
    /// which Foundation orders like the app's Chromium.
    static func isAfter(_ a: String, _ b: String) -> Bool { a.compare(b, options: [], range: nil, locale: Locale(identifier: "en_US")) == .orderedDescending }
}
