/// Merges two versions of a book function by function as src/sync-merge.ts of the Electron app did. Records are shared between the versions
/// and the result, and `stripDeletedReferences` changes them in place: `mergeBooks` hands copies over.
final class Merger {
    let prefer: MergeSide
    let byID: [ExactString: MergeSide], isStrict: Bool
    var conflicts: [MergeConflict] = []
    var removedPhotos = Set<ExactString>(), removedTexts = Set<ExactString>(), removedFiles = Set<ExactString>()
    init(prefer: MergeSide, byID: [ExactString: MergeSide], isStrict: Bool = false) { self.prefer = prefer; self.byID = byID; self.isStrict = isStrict }

    func conflictID(_ kind: MergeConflict.Kind, _ path: [String]) -> String { kind.rawValue + ":" + path.joined(separator: "/") }
    func chooseSide(_ kind: MergeConflict.Kind, _ path: [String], _ fallback: MergeSide? = nil) -> MergeSide {
        let otherwise = isStrict ? prefer : fallback ?? prefer
        return byID.isEmpty ? otherwise : byID[ExactString(conflictID(kind, path))] ?? otherwise
    }
    func record(_ kind: MergeConflict.Kind, _ path: [String], _ location: String, label: String? = nil, _ local: String, _ remote: String, _ winner: MergeSide) {
        conflicts.append(MergeConflict(id: conflictID(kind, path), kind: kind, path: path, location: location, label: label ?? location, localSummary: local, remoteSummary: remote, winner: winner))
    }

    func mergeAtomic(_ kind: MergeConflict.Kind, _ path: @autoclosure () -> [String], _ location: @autoclosure () -> String, _ base: JSON?, _ local: JSON?, _ remote: JSON?) -> JSON? {
        if same(local, remote) { return local }
        if same(local, base) { return remote }
        if same(remote, base) { return local }
        let at = path(), what = location(), winner = chooseSide(kind, at)
        record(kind, at, what, label: conflictDetail(what, local, remote, winner), summarizeValue(local, "This Mac’s version"), summarizeValue(remote, "Other Mac’s version"), winner)
        return winner == .local ? local : remote
    }

    /// What every keyed record does first: equal on both sides, or changed on one. The outer nil says that both sides
    /// changed it; the inner one, that the record is gone.
    func unchallenged(_ b: JObject?, _ l: JObject?, _ r: JObject?) -> JObject?? {
        if same(l, r) { return .some(l) }
        if same(l, b) { return .some(r) }
        if same(r, b) { return .some(l) }
        return nil
    }
    /// A record one side removed and the other edited: the edited one is kept unless chosen otherwise.
    func removedOrEdited(_ kind: MergeConflict.Kind, _ path: [String], _ location: String, detail: String? = nil, _ l: JObject?, _ r: JObject?) -> JObject? {
        let winner = chooseSide(kind, path, l != nil ? .local : .remote), chosen = winner == .local ? l : r
        let what = "removed on one Mac, edited on the other; \(chosen != nil ? "kept" : "removed")"
        record(kind, path, location, label: detail.map { "\($0): \(what))" } ?? "\(location) (\(what))",
               l != nil ? "Edited on this Mac" : "Removed", r != nil ? "Edited on other Mac" : "Removed", winner)
        return chosen
    }
}
