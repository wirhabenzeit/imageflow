// The Markdown merge, as the Electron app had it in src/sync-merge.ts: the front matter by key, the body by line. It works on UTF-8 bytes, because a
// Swift string takes "\r\n" for one character and compares by canonical equivalence.

private let returnByte = UInt8(ascii: "\r"), lineByte = UInt8(ascii: "\n")

/// `same`: equal content whatever the order of the keys; `nil` is `undefined`. A front matter can hold `.inf` and `.nan`,
/// and two `.nan` count as the same (`sameMeta`).
func same(_ a: JSON?, _ b: JSON?) -> Bool { JSON.equal(a, b) }
/// For values that cannot change too: what they hold counts, not the order of their keys.
func same(_ a: Value?, _ b: Value?) -> Bool { a == b || JSON.equal(a?.json, b?.json) }
func same(_ a: Record?, _ b: Record?) -> Bool { same(a.map(Value.record), b.map(Value.record)) }
func same(_ a: JObject?, _ b: JObject?) -> Bool { JSON.equal(a.map { .object($0) }, b.map { .object($0) }) }

/// The keys of the records in the order they are first met. As in the TypeScript this is no object, so keys that look
/// like numbers do not go first.
func unionKeys(_ records: Record?...) -> [String] { unique(records.flatMap { $0?.keys ?? [] }).map(\.text) }
func unionKeys(_ records: JObject?...) -> [String] { unique(records.flatMap { $0?.keys ?? [] }.map(ExactString.init)).map(\.text) }

/// `mergePlainRecord`: merges two records key by key, records inside them too, anything else as a whole. `choose` says
/// which side wins at a path both changed, `onConflict` hears of it.
func mergeRecords(_ base: JObject?, _ local: JObject?, _ remote: JObject?, at prefix: [String] = [], choose: ([String]) -> MergeSide,
                  onConflict: ([String], JSON?, JSON?, MergeSide) -> Void) -> JObject {
    let result = JObject()
    for key in unionKeys(base, local, remote) {
        let b = base?[key], l = local?[key], r = remote?[key]
        if same(l, r) || same(r, b) { result[key] = l; continue }
        if same(l, b) { result[key] = r; continue }
        let path = prefix + [key]
        if let l = l?.object, let r = r?.object {
            result[key] = .object(mergeRecords(b?.object, l, r, at: path, choose: choose, onConflict: onConflict))
            continue
        }
        let winner = choose(path)
        onConflict(path, l, r, winner)
        result[key] = winner == .local ? l : r
    }
    return result
}

struct TextConflict {
    /// The key of the front matter, "frontmatter" for the whole of it, or nil for the body.
    var field: String?
    var local: JSON?, remote: JSON?
    let winner: MergeSide
}

/// `mergeMarkdown`. A front matter only one side changed is kept as it was written, also when the change is a comment or another spelling of the same (#626). Of one that both changed each
/// entry is, with its comments (#617). Only where that cannot be done is it written anew, as the TypeScript merge does.
/// `choose` gets a field (see `TextConflict`) and the side that wins otherwise.
func mergeMarkdown(_ base: String, _ local: String, _ remote: String, prefer: MergeSide = .remote,
                   choose: (String?, MergeSide) -> MergeSide = { $1 }) -> (text: String, conflicts: [TextConflict]) {
    if sameBytes(local, remote) || sameBytes(remote, base) { return (local, []) }
    if sameBytes(local, base) { return (remote, []) }
    let b = Markdown(base), l = Markdown(local), r = Markdown(remote)
    let side = choose(nil, prefer)
    guard let header = mergeHeaders(b, l, r, prefer: prefer, choose: choose) else {
        let merged = mergeTextLines(Array(base.utf8)[...], Array(local.utf8)[...], Array(remote.utf8)[...], prefer: side)
        let text = String(decoding: merged.text, as: UTF8.self)
        // Lines that merge cleanly can still make a header nobody can read, such as one with a field twice. If both sides
        // were readable, one side's header is taken whole, as a conflict that covers the body's conflicts too.
        if !l.meta.isInvalid && !r.meta.isInvalid {
            let made = Markdown(text)
            if made.meta.isInvalid || made.header == nil && l.header != nil && r.header != nil {
                let body = mergeTextLines(b.body, l.body, r.body, prefer: side)
                return (withBody(Array((side == .local ? l : r).header ?? []), body.text), [TextConflict(winner: side)])
            }
        }
        return (text, merged.conflicted ? [TextConflict(winner: side)] : [])
    }
    let body = mergeTextLines(b.body, l.body, r.body, prefer: side)
    return (withBody(header.text, body.text), header.conflicts + (body.conflicted ? [TextConflict(winner: side)] : []))
}

/// A header that ended its file has no line break after `---`; a body the other side added starts on the next line.
private func withBody(_ header: [UInt8], _ body: [UInt8]) -> String {
    var text = header
    if let last = header.last, last != lineByte, !body.isEmpty {
        // A lone carriage return is half of the line break.
        text += last == returnByte ? "\n".utf8 : (zip(header, header.dropFirst()).contains { $0 == (returnByte, lineByte) } ? "\r\n" : "\n").utf8
    }
    return String(decoding: text + body, as: UTF8.self)
}

/// Whether a record anywhere in the value has one of these keys.
func hasKey(_ value: JSON, in names: [String]) -> Bool {
    if let record = value.object { return names.contains(where: record.has) || record.allValues.contains { hasKey($0, in: names) } }
    return value.array?.items.contains { hasKey($0, in: names) } ?? false
}

/// The merged front matter with its fences; nil if there is none, or none that can be merged by key.
private func mergeHeaders(_ b: Markdown, _ l: Markdown, _ r: Markdown, prefer: MergeSide, choose: (String?, MergeSide) -> MergeSide) -> (text: [UInt8], conflicts: [TextConflict])? {
    if [b, l, r].contains(where: \.meta.isInvalid) || [b, l, r].allSatisfy({ $0.header == nil }) { return nil }
    // Only headers that would be compared count: one that a single side has is taken as it is, whatever it holds.
    func cannotCompare(_ x: Markdown, _ y: Markdown) -> Bool { x.header != nil && y.header != nil && (x.meta.isOpaque || y.meta.isOpaque) }
    if cannotCompare(l, r) { return nil }
    let (bMeta, lMeta, rMeta) = (b.meta.record, l.meta.record, r.meta.record)
    let isSame = l.header == nil && r.header == nil || !l.meta.isOpaque && !r.meta.isOpaque && same(lMeta, rMeta)
    if !isSame && (cannotCompare(l, b) || cannotCompare(r, b)) { return nil }

    let preferred = prefer == .local ? l : r, isWrittenSame = l.isWritten(as: r)
    if isWrittenSame { return (Array(preferred.header ?? l.header ?? r.header ?? []), []) }
    if l.isWritten(as: b) { return (Array(r.header ?? []), []) }
    if r.isWritten(as: b) { return (Array(l.header ?? []), []) }
    if l.header == nil || r.header == nil {
        // One side removed the front matter that the other edited.
        let winner = choose("frontmatter", l.header != nil ? .local : .remote)
        func state(_ side: Markdown) -> JSON { .string(side.header != nil ? "Edited" : "Removed") }
        return (Array((winner == .local ? l.header : r.header) ?? []), [TextConflict(field: "frontmatter", local: state(l), remote: state(r), winner: winner)])
    }
    var conflicts: [TextConflict] = [], winners: [[ExactString]: MergeSide] = [:]
    let merged = mergeRecords(bMeta, lMeta, rMeta, choose: { choose($0.joined(separator: "."), prefer) }) { path, local, remote, winner in
        conflicts.append(TextConflict(field: path.joined(separator: "."), local: local, remote: remote, winner: winner))
        winners[path.map(ExactString.init)] = winner
    }
    let newLine = preferred.newLine
    if let lines = mergeWritten(b, l, r, merged, prefer: prefer, winner: { winners[$0.map(ExactString.init)] }) {
        // A mark of the byte order stays as well, and the end of the file where nothing is behind the header.
        let isOpen = preferred.header?.last.map { $0 != lineByte && $0 != returnByte } ?? false
        let text = ([preferred.opening] + lines).flatMap { $0 + newLine.utf8 } + "---".utf8 + (isOpen ? "" : newLine).utf8
        // Whatever is lost sight of above, this is what is to come of it.
        let made = Markdown(String(decoding: text, as: UTF8.self))
        if made.body.isEmpty, same(made.meta.record, merged) { return (text, conflicts) }
    }
    if isSame { return (Array(preferred.header ?? []), []) }
    if b.header != nil, same(lMeta, bMeta) { return (Array(r.header ?? []), []) }
    if b.header != nil, same(rMeta, bMeta) { return (Array(l.header ?? []), []) }
    // A collection as a key cannot be written back. Whether the merged header has one is asked for both sides of every
    // conflict, so that a choice made in one never turns it into another conflict.
    let names = l.collectionKeys + r.collectionKeys
    if !names.isEmpty && [MergeSide.local, .remote].contains(where: { winner in
        hasKey(.object(mergeRecords(bMeta, lMeta, rMeta, choose: { _ in winner }, onConflict: { _, _, _, _ in })), in: names)
    }) { return nil }
    let yaml = merged.isEmpty ? "" : YAMLWriter.text(for: .object(merged))
    var text = Array(("---" + newLine).utf8)
    for byte in yaml.utf8 { if byte == lineByte { text += newLine.utf8 } else { text.append(byte) } }
    return (text + ("---" + newLine).utf8, conflicts)
}

/// A Markdown file in its two parts (`parseMarkdownForMerge`).
struct Markdown {
    enum Meta {
        /// It is meant as YAML and is none, or no mapping.
        case invalid
        case record(JObject)
        /// YAML beyond what JSON can hold, which can be neither compared nor written back. It is readable all the same.
        case opaque
        case absent

        var isInvalid: Bool { if case .invalid = self { return true }; return false }
        var isOpaque: Bool { if case .opaque = self { return true }; return false }
        var record: JObject? { if case .record(let record) = self { return record }; return nil }
    }
    /// The front matter as it is written, with its fences.
    private(set) var header: ArraySlice<UInt8>?
    private(set) var meta = Meta.absent
    /// What `meta` calls the keys that are collections: `created: {{date}}` is YAML for a mapping with the mapping `{date}`
    /// as its key. Written back, such a key would be a string.
    private(set) var collectionKeys: [String] = []
    private(set) var body: ArraySlice<UInt8>
    /// The lines of the front matter between its fences, without what ends them, and the one before.
    private(set) var lines: [[UInt8]] = [], opening: [UInt8] = []
    /// "\r\n" if any line ends so.
    let newLine: String

    init(_ text: String) {
        let source = Array(text.utf8)
        body = source[...]
        newLine = zip(source, source.dropFirst()).contains { $0 == (returnByte, lineByte) } ? "\r\n" : "\n"
        let lines = source.split(separator: lineByte, omittingEmptySubsequences: false).map { $0.last == returnByte ? $0.dropLast() : $0 }
        guard let first = lines.first, Self.isFence(first, closing: false),
              let close = lines.indices.dropFirst().first(where: { Self.isFence(lines[$0], closing: true) }) else { return }
        let yaml = lines[1..<close].map { String(decoding: $0, as: UTF8.self) }
        let isMeantAsYAML = yaml.first { !trimmed($0).isEmpty }.map(Self.looksLikeYAML) ?? true
        switch YAMLReader.read(yaml.joined(separator: "\n")) {
        case .malformed: if !isMeantAsYAML { return }; meta = .invalid
        case .unreadable: meta = .invalid
        case .unsupported(isMapping: true): meta = .opaque
        case .value(.null, _): meta = .record(JObject())
        case .value(.object(let record), let keys): meta = .record(record); collectionKeys = keys
        case .value, .unsupported: if !isMeantAsYAML { return }; meta = .invalid
        }
        let end = source[lines[close].endIndex...].firstIndex(of: lineByte).map { $0 + 1 } ?? source.count
        header = source[..<end]
        self.lines = lines[1..<close].map(Array.init)
        opening = Array(first.prefix { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") })
        body = source[end...]
    }

    /// Whether the front matter of both is written alike, whatever ends the lines and however it is fenced.
    func isWritten(as other: Markdown) -> Bool { (header == nil) == (other.header == nil) && lines == other.lines }

    /// `/^(?:\uFEFF)?---[ \t]*$/` and `/^(?:---|\.\.\.)[ \t]*$/`
    private static func isFence(_ line: ArraySlice<UInt8>, closing: Bool) -> Bool {
        let line = !closing && line.starts(with: "\u{FEFF}".utf8) ? line.dropFirst(3) : line
        guard line.starts(with: "---".utf8) || closing && line.starts(with: "...".utf8) else { return false }
        return line.dropFirst(3).allSatisfy { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }
    }
    /// `/^\s*(?:[A-Za-z0-9_"'][^:\n]*:(?:\s|$)|-\s)/`
    private static func looksLikeYAML(_ line: String) -> Bool {
        let text = line.unicodeScalars.drop { jsSpaces.contains($0.value) }
        guard let first = text.first, first.isASCII, let mark = first == "-" ? text.startIndex : text.firstIndex(of: ":") else { return false }
        if first != "-" && !isLetterOrDigit(UInt8(ascii: first)) && !["_", "\"", "'"].contains(first) { return false }
        let next = text.index(after: mark)
        return next == text.endIndex ? first != "-" : jsSpaces.contains(text[next].value)
    }
}
