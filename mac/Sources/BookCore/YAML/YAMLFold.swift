// Ported from `yaml` 2.9.1 (https://eemeli.org/yaml), stringify/foldFlowLines.js.
// Copyright Eemeli Aro <eemeli@gmail.com>, ISC licence: the notice is in YAMLReader.swift.

/// Breaks long lines at spaces.
enum YAMLFold {
    static let lineWidth = 80
    enum Mode { case flow, block, quoted }
    static func fold(_ text: UTF16Text, _ indent: UTF16Text, _ mode: Mode, _ indentAtStart: Int?, onOverflow: () -> Void = {}) -> UTF16Text {
        let minContentWidth = 20
        let endStep = max(1 + minContentWidth, 1 + lineWidth - indent.count)
        if text.count <= endStep { return text }
        var folds: [Int] = [], escapedFolds = Set<Int>()
        var end = lineWidth - indent.count
        if let indentAtStart { if indentAtStart > lineWidth - max(2, minContentWidth) { folds.append(0) } else { end = lineWidth - indentAtStart } }
        func at(_ i: Int) -> UInt16? { i >= 0 && i < text.count ? text[i] : nil }
        var split: Int?, prev: UInt16?, overflow = false
        var i = -1, escStart = -1, escEnd = -1
        if mode == .block { i = consumeMoreIndentedLines(text, i, indent.count); if i != -1 { end = i + endStep } }
        while true {
            i += 1
            guard var ch = at(i) else { break }
            if mode == .quoted && ch == unit("\\") {
                escStart = i
                switch at(i + 1) {
                case unit("x"): i += 3
                case unit("u"): i += 5
                case unit("U"): i += 9
                default: i += 1
                }
                escEnd = i
            }
            if ch == lineFeed {
                if mode == .block { i = consumeMoreIndentedLines(text, i, indent.count) }
                end = i + indent.count + endStep
                split = nil
            } else {
                if ch == space, let p = prev, p != space, p != lineFeed, p != tab, let next = at(i + 1), next != space, next != lineFeed, next != tab { split = i }
                if i >= end {
                    if let s = split, s != 0 { folds.append(s); end = s + endStep; split = nil }
                    else if mode == .quoted {
                        var ended = false
                        while prev == space || prev == tab {
                            if ended { prev = nil; break }
                            prev = ch
                            i += 1
                            if let c = at(i) { ch = c } else { ended = true }
                            overflow = true
                        }
                        let j = i > escEnd + 1 ? i - 2 : escStart - 1
                        if escapedFolds.contains(j) { return text }
                        folds.append(j)
                        escapedFolds.insert(j)
                        end = j + endStep
                        split = nil
                    } else { overflow = true }
                }
            }
            prev = ch
        }
        if overflow { onOverflow() }
        guard let first = folds.first else { return text }
        func slice(_ a: Int, _ b: Int) -> UTF16Text { a < b && a < text.count ? UTF16Text(text[max(0, a)..<min(b, text.count)]) : [] }
        var res = slice(0, first)
        for (k, f) in folds.enumerated() {
            let end = k + 1 < folds.count && folds[k + 1] != 0 ? folds[k + 1] : text.count
            if f == 0 {
                res = [lineFeed]
                res += indent
                res += slice(0, end)
            } else {
                if mode == .quoted && escapedFolds.contains(f) {
                    if let split = at(f) { res.append(split) }
                    res.append(unit("\\"))
                }
                res.append(lineFeed)
                res += indent
                res += slice(f + 1, end)
            }
        }
        return res
    }
    static func consumeMoreIndentedLines(_ text: UTF16Text, _ from: Int, _ indent: Int) -> Int {
        var i = from, end = from, start = from + 1
        func at(_ i: Int) -> UInt16? { i >= 0 && i < text.count ? text[i] : nil }
        var ch = at(start)
        while ch == space || ch == tab {
            if i < start + indent { i += 1; ch = at(i) }
            else {
                repeat { i += 1; ch = at(i) } while ch != nil && ch != lineFeed
                end = i
                start = i + 1
                ch = at(start)
            }
        }
        return end
    }
}
