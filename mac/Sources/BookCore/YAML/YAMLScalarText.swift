// Ported from `yaml` 2.9.1 (https://eemeli.org/yaml), resolve-block-scalar.js and resolve-flow-scalar.js.
// Copyright Eemeli Aro <eemeli@gmail.com>, ISC licence: the notice is in YAMLReader.swift.

// What a scalar says, without its quotes, escapes and folded lines.

extension YAMLComposer {
    func blockScalarLength(_ t: YAMLToken) -> Int { t.props.reduce(0) { $0 + $1.source.count } + t.source.count }
    func resolveBlockScalar(_ t: YAMLToken) -> UTF16Text {
        let header = t.props.first?.source ?? []
        var chomp: UInt16?, headerIndent = 0, bad = false
        for ch in header.dropFirst() {
            if chomp == nil && (ch == unit("-") || ch == unit("+")) { chomp = ch }
            else if headerIndent == 0 && ch > 48 && ch <= 57 { headerIndent = Int(ch) - 48 }
            else { bad = true }
        }
        if bad { errors += 1 }
        var hasSpace = false
        for token in t.props.dropFirst() {
            switch token.type {
            case .space: hasSpace = true
            case .newline: break
            case .comment: if !hasSpace { errors += 1 }
            default: errors += 1
            }
        }
        let lines: [(indent: Int, content: UTF16Text)] = t.source.isEmpty ? [] : t.source.split(separator: lineFeed, omittingEmptySubsequences: false).map { line in
            let n = line.prefix { $0 == space }.count
            return (n, UTF16Text(line.dropFirst(n)))
        }
        func spaces(_ n: Int) -> UTF16Text { UTF16Text(repeating: space, count: max(0, n)) }
        func blank(_ c: UTF16Text) -> Bool { c.isEmpty || c == [carriageReturn] }
        var chompStart = lines.count
        while chompStart > 0, blank(lines[chompStart - 1].content) { chompStart -= 1 }
        if chompStart == 0 { return chomp == unit("+") && !lines.isEmpty ? UTF16Text(repeating: lineFeed, count: max(1, lines.count - 1)) : [] }
        var trimIndent = t.indent + headerIndent
        var contentStart = 0
        for i in 0..<chompStart {
            let (indent, content) = lines[i]
            if blank(content) {
                if headerIndent == 0 && indent > trimIndent { trimIndent = indent }
            } else {
                if indent < trimIndent { errors += 1 }
                if headerIndent == 0 { trimIndent = indent }
                contentStart = i
                if trimIndent == 0 && !atRoot { errors += 1 }
                break
            }
        }
        var i = lines.count - 1
        while i >= chompStart { if lines[i].indent > trimIndent { chompStart = i + 1 }; i -= 1 }
        var value: UTF16Text = [], sep: UTF16Text = [], prevMoreIndented = false
        for i in 0..<contentStart { value += spaces(lines[i].indent - trimIndent); value.append(lineFeed) }
        for i in contentStart..<max(contentStart, chompStart) {
            var (indent, content) = lines[i]
            if content.last == carriageReturn { content.removeLast() }
            if !content.isEmpty && indent < trimIndent { errors += 1; indent = 0 }
            if header.first == unit("|") { value += sep + spaces(indent - trimIndent) + content; sep = [lineFeed] }
            else if indent > trimIndent || content.first == tab {
                if sep == [space] { sep = [lineFeed] } else if !prevMoreIndented && sep == [lineFeed] { sep = [lineFeed, lineFeed] }
                value += sep
                value += spaces(indent - trimIndent)
                value += content
                sep = [lineFeed]
                prevMoreIndented = true
            } else if content.isEmpty {
                if sep == [lineFeed] { value.append(lineFeed) } else { sep = [lineFeed] }
            } else { value += sep + content; sep = [space]; prevMoreIndented = false }
        }
        switch chomp {
        case unit("-"): break
        case unit("+"):
            for i in chompStart..<max(chompStart, lines.count) { value.append(lineFeed); value += spaces(lines[i].indent - trimIndent) }
            if value.last != lineFeed { value.append(lineFeed) }
        default: value.append(lineFeed)
        }
        return value
    }
    func trim(_ s: ArraySlice<UInt16>, start: Bool, end: Bool) -> ArraySlice<UInt16> {
        var s = s
        if start { s = s.drop { $0 == space || $0 == tab } }
        if end { while s.last == space || s.last == tab { s = s.dropLast() } }
        return s
    }
    func unfoldLines(_ source: UTF16Text) -> UTF16Text {
        var lines: [ArraySlice<UInt16>] = [], from = 0
        for (i, c) in source.enumerated() where c == lineFeed {
            lines.append(source[from..<(i > from && source[i - 1] == carriageReturn ? i - 1 : i)])
            from = i + 1
        }
        guard let first = lines.first else { return source }
        var res = UTF16Text(trim(first, start: false, end: true)), sep = space
        for line in lines.dropFirst() {
            let lm = trim(line, start: true, end: true)
            if lm.isEmpty { if sep == lineFeed { res.append(sep) } else { sep = lineFeed } }
            else { res.append(sep); res += lm; sep = space }
        }
        res.append(sep)
        res += trim(source[from...], start: true, end: false)
        return res
    }
    func singleQuotedValue(_ source: UTF16Text) -> UTF16Text {
        if source.last != unit("'") || source.count == 1 { errors += 1 }
        let s = unfoldLines(source.count > 1 ? UTF16Text(source[1..<(source.count - 1)]) : [])
        var out: UTF16Text = [], i = 0
        while i < s.count { out.append(s[i]); i += s[i] == unit("'") && i + 1 < s.count && s[i + 1] == unit("'") ? 2 : 1 }
        return out
    }
    private static let escapes: [UInt16: UInt16] = [unit("0"): 0, unit("a"): 7, unit("b"): 8, unit("e"): 0x1B, unit("f"): 0x0C, unit("n"): 10, unit("r"): 13, unit("t"): 9, unit("v"): 0x0B,
        unit("N"): 0x85, unit("_"): 0xA0, unit("L"): 0x2028, unit("P"): 0x2029, space: space, unit("\""): unit("\""), unit("/"): unit("/"), unit("\\"): unit("\\"), tab: tab]
    func doubleQuotedValue(_ s: UTF16Text) -> UTF16Text {
        var res: UTF16Text = []
        func at(_ i: Int) -> UInt16? { i < s.count ? s[i] : nil }
        var i = 1
        while i < s.count - 1 {
            defer { i += 1 }
            let ch = s[i]
            if ch == carriageReturn && at(i + 1) == lineFeed { continue }
            if ch == lineFeed {
                var fold: UTF16Text = []
                while let c = at(i + 1), c == space || c == tab || c == lineFeed || c == carriageReturn {
                    if c == carriageReturn && at(i + 2) != lineFeed { break }
                    if c == lineFeed { fold.append(lineFeed) }
                    i += 1
                }
                res += fold.isEmpty ? [space] : fold
            } else if ch == unit("\\") {
                i += 1
                let next = at(i)
                if let next, let cc = YAMLComposer.escapes[next] { res.append(cc) }
                else if next == lineFeed { while at(i + 1) == space || at(i + 1) == tab { i += 1 } }
                else if next == carriageReturn && at(i + 1) == lineFeed { i += 1; while at(i + 1) == space || at(i + 1) == tab { i += 1 } }
                else if next == unit("x") || next == unit("u") || next == unit("U") {
                    let length = next == unit("x") ? 2 : next == unit("u") ? 4 : 8
                    let cc = s[min(i + 1, s.count)..<min(i + 1 + length, s.count)]
                    if cc.count == length, cc.allSatisfy({ YAMLLexer.isHex($0) }), let code = UInt32(String(decoding: cc, as: UTF16.self), radix: 16), code <= 0x10FFFF {
                        if code > 0xFFFF { res += UTF16Text(String(decoding: [code], as: UTF32.self).utf16) } else { res.append(UInt16(code)) }
                    } else { errors += 1 }
                    i += length
                } else { errors += 1 }
            } else if ch == space || ch == tab {
                let from = i
                while at(i + 1) == space || at(i + 1) == tab { i += 1 }
                if at(i + 1) != lineFeed && !(at(i + 1) == carriageReturn && at(i + 2) == lineFeed) { res += s[from...i] }
            } else { res.append(ch) }
        }
        if s.last != unit("\"") || s.count == 1 { errors += 1 }
        return res
    }
}
