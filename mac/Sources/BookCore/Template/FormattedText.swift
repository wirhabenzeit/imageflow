/// What `maxLength` counts for a parameter with inline Markdown.
func visibleLength(ofFormatted source: String) -> Int { visibleUnits(ofFormatted: source).count }
func visibleText(ofFormatted source: String) -> String { String(decoding: visibleUnits(ofFormatted: source), as: UTF16.self) }

/// `plainFormatted` of src/formatted-text.ts: the UTF-16 units of the text and of the markers that stay literal. `*`, `**`,
/// `***` and `~~` are markers where they pair up. Which mark a pair stands for does not change the text, so that is not kept.
private func visibleUnits(ofFormatted source: String) -> [UInt16] {
    let star = UInt16(UInt8(ascii: "*")), tilde = UInt16(UInt8(ascii: "~")), backslash = UInt16(UInt8(ascii: "\\"))
    let units = Array(source.utf16)
    func isSpace(_ at: Int) -> Bool { !units.indices.contains(at) || jsSpaces.contains(UInt32(units[at])) }

    var text: [UInt16] = []
    /// The markers that opened and are not closed yet, in order, for `*` and for `~`: how long each is and before which unit of `text`.
    var open: [UInt16: [(length: Int, at: Int)]] = [star: [], tilde: []]

    var at = 0
    while at < units.count {
        let unit = units[at]
        if unit == backslash, at + 1 < units.count, [star, tilde, backslash].contains(units[at + 1]) { text.append(units[at + 1]); at += 2; continue }
        guard unit == star || unit == tilde else { text.append(unit); at += 1; continue }
        let start = at
        while at < units.count && units[at] == unit { at += 1 }
        var remaining = at - start
        guard unit == star ? remaining <= 3 : remaining == 2 else { text += Array(repeating: unit, count: remaining); continue }

        // An opener is followed by a visible character, a closer follows one.
        let canOpen = !isSpace(at), canClose = start > 0 && !isSpace(start - 1)
        var waiting = open[unit] ?? []
        /// A closer matches the nearest opener of the same length, even under another one.
        func close(_ length: Int) -> Bool {
            guard let opener = waiting.lastIndex(where: { $0.length == length }) else { return false }
            waiting.remove(at: opener)
            remaining -= length
            return true
        }
        if canClose && !close(remaining) && remaining == 3 {
            // `***` also closes a `*` and a `**`, the nearer one first; either way both are looked for.
            _ = close(1)
            _ = close(2)
        }
        if remaining > 0 && canOpen {
            waiting += (remaining == 3 ? [2, 1] : [remaining]).map { ($0, text.count) }
            remaining = 0
        }
        text += Array(repeating: unit, count: remaining)
        open[unit] = waiting
    }
    // From the back, so that the places before stay right.
    for (unit, markers) in open.flatMap({ unit, waiting in waiting.map { (unit, $0) } }).sorted(by: { $0.1.at > $1.1.at }) {
        text.insert(contentsOf: Array(repeating: unit, count: markers.length), at: markers.at)
    }
    return text
}
