// The merge of an order of IDs. Strings are given small numbers first, so the loops compare integers.

/// Gives equal strings (or lines) the same small number.
struct Interner<Key: Hashable> {
    private var ids: [Key: Int] = [:]
    private(set) var keys: [Key] = []
    mutating func id(_ key: Key) -> Int {
        if let id = ids[key] { return id }
        ids[key] = keys.count
        keys.append(key)
        return keys.count - 1
    }
}

/// `lcsPairs`: the matching index pairs, or nil when the table would exceed `maxCells`. Which of several longest
/// subsequences comes out is decided by the walk at the end (`>=` prefers to drop a line of `a`), so it has to stay.
func lcsPairs(_ a: ArraySlice<Int>, _ b: ArraySlice<Int>, maxCells: Int = 2_000_000) -> [(Int, Int)]? {
    let n = a.count, m = b.count
    if n == 0 || m == 0 { return [] }
    if n * m > maxCells { return nil }
    let cols = m + 1
    var dp = [Int32](repeating: 0, count: (n + 1) * cols)
    return a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { b in dp.withUnsafeMutableBufferPointer { dp in
        for i in stride(from: n - 1, through: 0, by: -1) {
            let row = i * cols, next = row + cols
            for j in stride(from: m - 1, through: 0, by: -1) {
                dp[row + j] = a[i] == b[j] ? dp[next + j + 1] + 1 : max(dp[next + j], dp[row + j + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0, j = 0
        while i < n && j < m {
            if a[i] == b[j] { pairs.append((i, j)); i += 1; j += 1 }
            else if dp[(i + 1) * cols + j] >= dp[i * cols + j + 1] { i += 1 }
            else { j += 1 }
        }
        return pairs
    } } }
}

struct MergedSequence { let ids: [String], conflicted: Bool, movedConflicts: [String] }

/// `mergeIdSequence`: 3-way merge of an order of unique IDs. `kept` says which IDs survive.
func mergeIDSequence(_ base: [String], _ local: [String], _ remote: [String], prefer: MergeSide = .remote, kept isKept: (String) -> Bool) -> MergedSequence {
    var interner = Interner<ExactString>()
    let base = base.map { interner.id(ExactString($0)) }, local = local.map { interner.id(ExactString($0)) }, remote = remote.map { interner.id(ExactString($0)) }
    let kept = interner.keys.map { isKept($0.text) }
    func flags(_ ids: [Int]) -> [Bool] { var out = [Bool](repeating: false, count: kept.count); for id in ids { out[id] = true }; return out }
    let inLocal = flags(local), inRemote = flags(remote)
    let common = base.filter { kept[$0] && inLocal[$0] && inRemote[$0] }
    let isCommon = flags(common)
    let localCommon = local.filter { isCommon[$0] }, remoteCommon = remote.filter { isCommon[$0] }

    var mergedCommon: [Int]
    var movedConflicts: [Int] = []
    if localCommon == remoteCommon { mergedCommon = localCommon }
    else if localCommon == common { mergedCommon = remoteCommon }
    else if remoteCommon == common { mergedCommon = localCommon }
    else {
        func movedIn(_ order: [Int]) -> [Bool] {
            guard let pairs = lcsPairs(common[...], order[...]) else { return flags(order) }
            var moved = flags(order)
            for (i, _) in pairs { moved[common[i]] = false }
            return moved
        }
        let localMoved = movedIn(localCommon), remoteMoved = movedIn(remoteCommon)
        // The nearest preceding ID that did not move on that side, or nil for the start.
        func anchorOf(_ order: [Int], _ moved: [Bool], _ id: Int) -> Int? {
            var i = (order.firstIndex(of: id) ?? -1) - 1
            while i >= 0 { if !moved[order[i]] { return order[i] }; i -= 1 }
            return nil
        }
        for id in common where localMoved[id] && remoteMoved[id] {
            if anchorOf(localCommon, localMoved, id) != anchorOf(remoteCommon, remoteMoved, id) { movedConflicts.append(id) }
        }
        let preferLocal = prefer == .local
        let baseMoved = preferLocal ? localMoved : remoteMoved
        let otherOrder = preferLocal ? remoteCommon : localCommon, otherMoved = preferLocal ? remoteMoved : localMoved
        mergedCommon = preferLocal ? localCommon : remoteCommon
        // The other side's moves that do not collide, replayed.
        var placedAfter: [Int?: Int] = [:]
        for id in otherOrder where otherMoved[id] && !baseMoved[id] {
            let anchor = anchorOf(otherOrder, otherMoved, id)
            if let at = mergedCommon.firstIndex(of: id) { mergedCommon.remove(at: at) }
            let target = placedAfter[anchor] ?? anchor
            let insertAt = target.map { (mergedCommon.firstIndex(of: $0) ?? -1) + 1 } ?? 0
            mergedCommon.insert(id, at: insertAt)
            placedAfter[anchor] = id
        }
    }

    // New IDs, and those kept although one side deleted them, after their nearest preceding surviving ID on their side.
    var result = mergedCommon
    var present = flags(result)
    var insertedAfter: [Int?: Int] = [:]
    func insertRemaining(_ side: [Int]) {
        for (index, id) in side.enumerated() where kept[id] && !present[id] {
            let anchor = side[..<index].last { present[$0] }
            var after = anchor
            if let previous = insertedAfter[anchor], present[previous] { after = previous }
            let at = after.map { (result.firstIndex(of: $0) ?? -1) + 1 } ?? 0
            result.insert(id, at: at)
            present[id] = true
            insertedAfter[anchor] = id
        }
    }
    if prefer == .local { insertRemaining(local); insertRemaining(remote) } else { insertRemaining(remote); insertRemaining(local) }
    return MergedSequence(ids: result.map { interner.keys[$0].text }, conflicted: !movedConflicts.isEmpty, movedConflicts: movedConflicts.map { interner.keys[$0].text })
}
