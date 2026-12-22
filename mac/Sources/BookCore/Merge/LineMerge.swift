// The line merge (diff3), on UTF-8 bytes: a Swift string takes "\r\n" for one character.

private struct TextHunk { var baseStart: Int, baseEnd: Int, lines: ArraySlice<Int> }

/// `splitLines`: the lines with their terminators. Only `\n` ends a line, so in UTF-8 it is one byte.
private func splitLines(_ text: ArraySlice<UInt8>) -> [ArraySlice<UInt8>] {
    var lines: [ArraySlice<UInt8>] = []
    var start = text.startIndex
    while start < text.endIndex {
        let end = text[start...].firstIndex(of: 0x0A).map { $0 + 1 } ?? text.endIndex
        lines.append(text[start..<end])
        start = end
    }
    return lines
}

private func diffLines(_ base: [Int], _ target: [Int]) -> [TextHunk] {
    var prefix = 0
    while prefix < base.count && prefix < target.count && base[prefix] == target[prefix] { prefix += 1 }
    var suffix = 0
    while suffix < base.count - prefix && suffix < target.count - prefix && base[base.count - 1 - suffix] == target[target.count - 1 - suffix] { suffix += 1 }
    let baseMid = base[prefix..<(base.count - suffix)], targetMid = target[prefix..<(target.count - suffix)]
    if baseMid.isEmpty && targetMid.isEmpty { return [] }
    guard let pairs = lcsPairs(baseMid, targetMid) else { return [TextHunk(baseStart: prefix, baseEnd: base.count - suffix, lines: targetMid)] }
    var hunks: [TextHunk] = []
    var bi = 0, ti = 0
    for (mb, mt) in pairs {
        if mb > bi || mt > ti { hunks.append(TextHunk(baseStart: prefix + bi, baseEnd: prefix + mb, lines: target[(prefix + ti)..<(prefix + mt)])) }
        bi = mb + 1
        ti = mt + 1
    }
    if bi < baseMid.count || ti < targetMid.count {
        hunks.append(TextHunk(baseStart: prefix + bi, baseEnd: prefix + baseMid.count, lines: target[(prefix + ti)..<(prefix + targetMid.count)]))
    }
    return hunks
}

private func overlap(_ a: TextHunk, _ b: TextHunk) -> Bool {
    if a.baseStart == a.baseEnd && b.baseStart == b.baseEnd { return a.baseStart == b.baseStart }
    if a.baseStart == a.baseEnd { return a.baseStart >= b.baseStart && a.baseStart <= b.baseEnd }
    if b.baseStart == b.baseEnd { return b.baseStart >= a.baseStart && b.baseStart <= a.baseEnd }
    return max(a.baseStart, b.baseStart) < min(a.baseEnd, b.baseEnd)
}

private func applied(_ base: [Int], _ start: Int, _ end: Int, _ hunks: [TextHunk]) -> [Int] {
    var out: [Int] = [], pos = start
    for hunk in hunks {
        if hunk.baseStart > pos { out += base[pos..<hunk.baseStart] }
        out += hunk.lines
        pos = hunk.baseEnd
    }
    if pos < end { out += base[pos..<end] }
    return out
}

/// `mergeTextLines` on UTF-8 bytes: disjoint edits merge, colliding regions take `prefer` and flag `conflicted`.
func mergeTextLines(_ base: ArraySlice<UInt8>, _ local: ArraySlice<UInt8>, _ remote: ArraySlice<UInt8>, prefer: MergeSide = .remote) -> (text: [UInt8], conflicted: Bool) {
    if local == remote { return (Array(local), false) }
    if local == base { return (Array(remote), false) }
    if remote == base { return (Array(local), false) }
    var interner = Interner<ArraySlice<UInt8>>()
    let baseLines = splitLines(base).map { interner.id($0) }
    let localHunks = diffLines(baseLines, splitLines(local).map { interner.id($0) })
    let remoteHunks = diffLines(baseLines, splitLines(remote).map { interner.id($0) })
    var out: [Int] = [], pos = 0, li = 0, ri = 0, conflicted = false
    func take(_ hunk: TextHunk) {
        if hunk.baseStart > pos { out += baseLines[pos..<hunk.baseStart] }
        out += hunk.lines
        pos = hunk.baseEnd
    }
    while li < localHunks.count || ri < remoteHunks.count {
        let lh = li < localHunks.count ? localHunks[li] : nil, rh = ri < remoteHunks.count ? remoteHunks[ri] : nil
        guard let rh else { if let lh { take(lh) }; li += 1; continue }
        if let lh, lh.baseEnd <= rh.baseStart, !overlap(lh, rh) { take(lh); li += 1; continue }
        guard let lh, !(rh.baseEnd <= lh.baseStart && !overlap(lh, rh)) else { take(rh); ri += 1; continue }
        // Every hunk of either side that touches the growing span.
        var clusterLocal = [lh], clusterRemote = [rh]
        var span = TextHunk(baseStart: min(lh.baseStart, rh.baseStart), baseEnd: max(lh.baseEnd, rh.baseEnd), lines: [])
        li += 1; ri += 1
        while true {
            var grew = false
            if li < localHunks.count, overlap(span, localHunks[li]) {
                clusterLocal.append(localHunks[li]); span.baseEnd = max(span.baseEnd, localHunks[li].baseEnd); li += 1; grew = true
            }
            if ri < remoteHunks.count, overlap(span, remoteHunks[ri]) {
                clusterRemote.append(remoteHunks[ri]); span.baseEnd = max(span.baseEnd, remoteHunks[ri].baseEnd); ri += 1; grew = true
            }
            if !grew { break }
        }
        if span.baseStart > pos { out += baseLines[pos..<span.baseStart] }
        let l = applied(baseLines, span.baseStart, span.baseEnd, clusterLocal), r = applied(baseLines, span.baseStart, span.baseEnd, clusterRemote)
        if l == r { out += l } else { conflicted = true; out += prefer == .local ? l : r }
        pos = span.baseEnd
    }
    if pos < baseLines.count { out += baseLines[pos...] }
    var text: [UInt8] = []
    for id in out { text += interner.keys[id] }
    return (text, conflicted)
}
