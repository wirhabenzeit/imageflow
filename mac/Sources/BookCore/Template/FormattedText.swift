/// `plainFormatted(source).length` of src/formatted-text.ts, which `maxLength` counts for a parameter with inline
/// Markdown: the UTF-16 units of the text and of the markers that stay literal. `*`, `**`, `***` and `~~` are markers
/// where they pair up. Which mark a pair stands for does not change the length, so that is not kept.
func visibleLength(ofFormatted source: String) -> Int {
    let star = UInt16(UInt8(ascii: "*")), tilde = UInt16(UInt8(ascii: "~")), backslash = UInt16(UInt8(ascii: "\\"))
    let units = Array(source.utf16)
    func isSpace(_ at: Int) -> Bool { !units.indices.contains(at) || jsSpaces.contains(UInt32(units[at])) }

    var length = 0
    /// Lengths of the markers that opened and are not closed yet, in order, for `*` and for `~`.
    var open: [UInt16: [Int]] = [star: [], tilde: []]

    var at = 0
    while at < units.count {
        let unit = units[at]
        if unit == backslash, at + 1 < units.count, [star, tilde, backslash].contains(units[at + 1]) { length += 1; at += 2; continue }
        guard unit == star || unit == tilde else { length += 1; at += 1; continue }
        let start = at
        while at < units.count && units[at] == unit { at += 1 }
        var remaining = at - start
        guard unit == star ? remaining <= 3 : remaining == 2 else { length += remaining; continue }

        // An opener is followed by a visible character, a closer follows one.
        let canOpen = !isSpace(at), canClose = start > 0 && !isSpace(start - 1)
        var waiting = open[unit] ?? []
        /// A closer matches the nearest opener of the same length, even under another one.
        func close(_ length: Int) -> Bool {
            guard let opener = waiting.lastIndex(of: length) else { return false }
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
            waiting += remaining == 3 ? [2, 1] : [remaining]
            remaining = 0
        }
        length += remaining
        open[unit] = waiting
    }
    return length + open.values.joined().reduce(0, +)
}
