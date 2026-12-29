// The front matter of a text as it is written: what a merge by value would write anew is put together of the lines of both sides (#617, #626). The TypeScript merge has no such thing.

/// The entries of a mapping in block style, each with the lines it is written in: `title: Harbour   # working title`, with the comments and blank lines before it and all that belongs to it.
private struct WrittenEntries {
    typealias Line = [UInt8]
    struct Entry { let key: ExactString, value: JSON, lines: [Line]; /// How many of these come before the key, and its own.
        let lead: Int }
    var entries: [Entry] = [], indent = 0
    /// Comments and blank lines after the last entry.
    var end: [Line] = []

    subscript(key: ExactString) -> Entry? { entries.first { $0.key == key } }

    /// nil unless each entry, read alone, says just what `record` has of it. So nothing is taken apart that belongs together: a reference to another entry, text over several lines, or a mapping in braces.
    init?(_ lines: [Line], of record: JObject) {
        func depth(_ line: Line) -> Int { line.prefix { $0 == UInt8(ascii: " ") }.count }
        func says(_ line: Line) -> Bool { line.first { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") }.map { $0 != UInt8(ascii: "#") } ?? false }
        indent = lines.first(where: says).map(depth) ?? 0
        var found: [(lines: [Line], lead: Int)] = [], waiting: [Line] = []
        for line in lines {
            let own = depth(line), isEmpty = own == line.count
            if !says(line), isEmpty || own <= indent || found.isEmpty { waiting.append(line); continue }
            guard own >= indent else { return nil }
            // Of a list that is written as deep as its key.
            let isItem = line.dropFirst(own).first == UInt8(ascii: "-") && (line.count == own + 1 || line[own + 1] == UInt8(ascii: " "))
            if own == indent && !isItem { found.append((waiting + [line], waiting.count + 1)) } else {
                guard !found.isEmpty else { return nil }
                found[found.count - 1].lines += waiting + [line]
            }
            waiting = []
        }
        end = waiting
        for (lines, lead) in found {
            guard case .value(.object(let alone), _) = YAMLReader.read(Self.text(lines)), alone.keys.count == 1, let key = alone.keys.first, let value = alone[key], JSON.equal(value, record[key]) else { return nil }
            entries.append(Entry(key: ExactString(key), value: value, lines: lines, lead: lead))
        }
        guard Set(entries.map(\.key)).count == entries.count, entries.count == record.keys.count else { return nil }
    }
    static var none: WrittenEntries { WrittenEntries() }
    private init() {}

    static func text(_ lines: [Line]) -> String { String(decoding: Array(lines.joined(separator: [UInt8(ascii: "\n")])), as: UTF8.self) }
}

/// What `mergeRecords` made of three headers, `made`, in the lines the sides have written. `winner` is the side it took at a path both changed.
/// nil when that cannot be done; the caller compares what the lines say with `made`.
func mergeWritten(_ base: Markdown, _ local: Markdown, _ remote: Markdown, _ made: JObject, prefer: MergeSide, winner: ([String]) -> MergeSide?) -> [[UInt8]]? {
    func entries(_ side: Markdown) -> WrittenEntries? { side.header == nil ? .some(.none) : side.meta.record.flatMap { WrittenEntries(side.lines, of: $0) } }
    guard let l = entries(local), let r = entries(remote) else { return nil }
    // A base that cannot be taken apart is compared by its values alone.
    return merge(entries(base), base.meta.record, l, r, made, [], prefer, winner, names: local.collectionKeys + remote.collectionKeys)
}

private func merge(_ b: WrittenEntries?, _ base: JObject?, _ l: WrittenEntries, _ r: WrittenEntries, _ made: JObject, _ path: [String], _ prefer: MergeSide,
                   _ winner: ([String]) -> MergeSide?, names: [String]) -> [[UInt8]]? {
    func chosen<T: Equatable>(_ b: T?, _ l: T, _ r: T) -> T { l == r || r == b ? l : l == b ? r : prefer == .local ? l : r }
    if !l.entries.isEmpty, !r.entries.isEmpty, l.indent != r.indent { return nil }
    var lines: [[UInt8]] = []
    for key in unique((b?.entries ?? []).map(\.key) + l.entries.map(\.key) + r.entries.map(\.key)) {
        let (was, mine, theirs) = (b?[key], l[key], r[key])
        // As written.
        if mine?.lines == theirs?.lines || theirs?.lines == was?.lines && b != nil { lines += mine?.lines ?? []; continue }
        if mine?.lines == was?.lines && b != nil { lines += theirs?.lines ?? []; continue }
        // Both have written it anew. If only one of them has changed what it says, that counts.
        let before = base?[key.text]
        if same(mine?.value, theirs?.value) { lines += (prefer == .local ? mine : theirs)?.lines ?? []; continue }
        if same(theirs?.value, before) { lines += mine?.lines ?? []; continue }
        if same(mine?.value, before) { lines += theirs?.lines ?? []; continue }
        let path = path + [key.text]
        if let mine, let theirs, let one = mine.value.object, let other = theirs.value.object {
            guard let value = made.object(key.text) else { return nil }
            let known = was.flatMap { was in was.value.object.flatMap { WrittenEntries(Array(was.lines[was.lead...]), of: $0) } }
            if let l = WrittenEntries(Array(mine.lines[mine.lead...]), of: one), let r = WrittenEntries(Array(theirs.lines[theirs.lead...]), of: other),
               let inside = merge(known, before?.object, l, r, value, path, prefer, winner, names: names) {
                lines += chosen(was.map { Array($0.lines[..<$0.lead]) }, Array(mine.lines[..<mine.lead]), Array(theirs.lines[..<theirs.lead])) + inside
                continue
            }
            // Written in braces, or as deep as it is on neither side: this entry alone is written anew. A collection as a key cannot be.
            let entry = JObject([(key.text, .object(value))]), depth = [UInt8](repeating: UInt8(ascii: " "), count: l.indent)
            if hasKey(.object(entry), in: names) { return nil }
            let written = Array(YAMLWriter.text(for: .object(entry)).utf8).split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).dropLast()
            for line in written { lines.append(line.isEmpty ? [] : depth + Array(line)) }
            continue
        }
        guard let side = winner(path) else { return nil }
        lines += (side == .local ? mine : theirs)?.lines ?? []
    }
    return lines + chosen(b?.end, l.end, r.end)
}
