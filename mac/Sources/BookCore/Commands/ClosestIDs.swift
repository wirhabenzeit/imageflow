/// `closestIds` of src/closest-ids.ts: the IDs most like one that does not exist, best first.
public func closestIDs(to id: String, among known: [String], limit: Int = 5) -> [String] {
    let wanted = Array(id.lowercased().utf16)
    let close = known.enumerated().compactMap { place, candidate -> (id: String, edits: Int, place: Int)? in
        let other = Array(candidate.lowercased().utf16), edits = distance(wanted, other)
        let isPart = min(wanted.count, other.count) >= 3 && (other.starts(with: wanted) || wanted.starts(with: other))
        return isPart || edits <= min(candidate.utf16.count, id.utf16.count) / 3 ? (candidate, edits, place) : nil
    }
    return close.sorted { a, b in
        if a.edits != b.edits { return a.edits < b.edits }
        return sameBytes(a.id, b.id) ? a.place < b.place : precedes(a.id, b.id)
    }.prefix(limit).map(\.id)
}

/// How many characters to add, drop or replace.
private func distance(_ a: [UInt16], _ b: [UInt16]) -> Int {
    var row = Array(0...b.count)
    for (i, unit) in a.enumerated() {
        var next = [i + 1]
        for (j, other) in b.enumerated() { next.append(min(next[j] + 1, row[j + 1] + 1, row[j] + (unit == other ? 0 : 1))) }
        row = next
    }
    return row[b.count]
}
