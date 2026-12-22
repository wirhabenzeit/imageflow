// Ported from `yaml` 2.9.1 (https://eemeli.org/yaml), stringify/stringifyString.js, with the default options.
// Copyright Eemeli Aro <eemeli@gmail.com>, ISC licence: the notice is in YAMLReader.swift.

private let backslash: UInt16 = 92, doubleQuote: UInt16 = 34, singleQuote: UInt16 = 39

/// Which style a string is written in, and the string in it.
enum YAMLStringWriter {
    static func stringify(_ value: UTF16Text, _ ctx: YAMLContext, style: YAMLStyle = .plain) -> UTF16Text {
        // Control characters (a lone surrogate cannot be in a Swift string).
        if value.contains(where: { $0 <= 8 || ($0 >= 0x0B && $0 <= 0x1F) || ($0 >= 0x7F && $0 <= 0x9F) }) { return doubleQuoted(value, ctx) }
        switch style {
        case .plain: return plain(value, ctx)
        case .singleQuoted: return singleQuoted(value, ctx)
        case .doubleQuoted: return doubleQuoted(value, ctx)
        case .block: return ctx.implicitKey || ctx.inFlow ? quoted(value, ctx) : block(value, ctx)
        }
    }
    static func isBlank(_ c: UInt16) -> Bool { c == space || c == tab }
    /// `/^(%|---|\.\.\.)/m`
    static func containsDocumentMarker(_ s: UTF16Text) -> Bool {
        for i in s.indices where i == 0 || [lineFeed, 13, 0x2028, 0x2029].contains(s[i - 1]) {
            if s[i] == unit("%") { return true }
            if i + 2 < s.count, s[i] == s[i + 1], s[i] == s[i + 2], s[i] == unit("-") || s[i] == unit(".") { return true }
        }
        return false
    }
    static func lineLengthOverLimit(_ s: UTF16Text, _ indentLength: Int) -> Bool {
        let limit = YAMLFold.lineWidth - indentLength
        if s.count <= limit { return false }
        var start = 0
        for (i, c) in s.enumerated() where c == lineFeed {
            if i - start > limit { return true }
            start = i + 1
            if s.count - start <= limit { return false }
        }
        return true
    }
    /// `value.replace(/\n+/g, before + '$&' + after)`
    static func aroundNewlines(_ s: UTF16Text, before: UTF16Text = [], after: UTF16Text) -> UTF16Text {
        var out: UTF16Text = []
        for i in s.indices {
            if s[i] == lineFeed && (i == 0 || s[i - 1] != lineFeed) { out += before }
            out.append(s[i])
            if s[i] == lineFeed && (i + 1 == s.count || s[i + 1] != lineFeed) { out += after }
        }
        return out
    }
    static func doubleQuoted(_ value: UTF16Text, _ ctx: YAMLContext) -> UTF16Text {
        var bytes: [UInt8] = []
        JSONText.writeText(String(decoding: value, as: UTF16.self), to: &bytes)
        let json = units(String(decoding: bytes, as: UTF8.self))
        func at(_ i: Int) -> UInt16? { i < json.count ? json[i] : nil }
        let n = unit("n")
        let indent = !ctx.indent.isEmpty ? ctx.indent : containsDocumentMarker(value) ? [space, space] : []
        var str: UTF16Text = [], start = 0, i = 0
        while var ch = at(i) {
            if ch == space && at(i + 1) == backslash && at(i + 2) == n {
                str += json[start..<i]; str += [backslash, space]
                i += 1; start = i; ch = backslash
            }
            if ch == backslash {
                switch at(i + 1) {
                case unit("u"):
                    str += json[start..<i]
                    let code = String(decoding: json[(i + 2)..<(i + 6)], as: UTF16.self)
                    switch code {
                    case "0000": str += units("\\0")
                    case "0007": str += units("\\a")
                    case "000b": str += units("\\v")
                    case "001b": str += units("\\e")
                    default: str += code.begins(with: "00") ? units("\\x" + String(code.dropFirst(2))) : UTF16Text(json[i..<(i + 6)])
                    }
                    i += 5; start = i + 1
                case n:
                    if ctx.implicitKey || at(i + 2) == doubleQuote || json.count < 40 { i += 1 }
                    else {
                        str += json[start..<i]; str += [lineFeed, lineFeed]
                        while at(i + 2) == backslash && at(i + 3) == n && at(i + 4) != doubleQuote { str.append(lineFeed); i += 2 }
                        str += indent
                        if at(i + 2) == space { str.append(backslash) }
                        i += 1; start = i + 1
                    }
                default: i += 1
                }
            }
            i += 1
        }
        str = start != 0 ? str + (start < json.count ? json[start...] : []) : json
        return ctx.implicitKey ? str : YAMLFold.fold(str, indent, .quoted, ctx.indentAtStart)
    }
    static func singleQuoted(_ value: UTF16Text, _ ctx: YAMLContext) -> UTF16Text {
        for i in value.indices where value[i] == lineFeed {
            if ctx.implicitKey || (i > 0 && isBlank(value[i - 1])) || (i + 1 < value.count && isBlank(value[i + 1])) { return doubleQuoted(value, ctx) }
        }
        let indent = !ctx.indent.isEmpty ? ctx.indent : containsDocumentMarker(value) ? [space, space] : []
        let doubled = value.flatMap { $0 == singleQuote ? [singleQuote, singleQuote] : [$0] }
        var lineEnd: UTF16Text = [lineFeed], res: UTF16Text = [singleQuote]
        lineEnd += indent
        res += aroundNewlines(doubled, after: lineEnd)
        res.append(singleQuote)
        return ctx.implicitKey ? res : YAMLFold.fold(res, indent, .flow, ctx.indentAtStart)
    }
    static func quoted(_ value: UTF16Text, _ ctx: YAMLContext) -> UTF16Text {
        value.contains(doubleQuote) && !value.contains(singleQuote) ? singleQuoted(value, ctx) : doubleQuoted(value, ctx)
    }
    /// `/^[\n\t ,[\]{}#&*!|>'"%@`]|^[?-]$|^[?-][ \t]|[\n:][ \t]|[ \t]\n|[\n\t ]#|[\n\t :]$/`
    static func needsQuotes(_ s: UTF16Text) -> Bool {
        guard let c0 = s.first, let last = s.last else { return false }
        if units("\n\t ,[]{}#&*!|>'\"%@`").contains(c0) { return true }
        if (c0 == unit("?") || c0 == unit("-")) && (s.count == 1 || isBlank(s[1])) { return true }
        if last == lineFeed || isBlank(last) || last == unit(":") { return true }
        for i in 1..<max(1, s.count) {
            let a = s[i - 1], b = s[i]
            if (a == lineFeed || a == unit(":")) && isBlank(b) { return true }
            if isBlank(a) && b == lineFeed { return true }
            if (a == lineFeed || isBlank(a)) && b == unit("#") { return true }
        }
        return false
    }
    static func plain(_ value: UTF16Text, _ ctx: YAMLContext) -> UTF16Text {
        let multiline = value.contains(lineFeed)
        if ctx.implicitKey && multiline { return quoted(value, ctx) }
        if ctx.inFlow && value.contains(where: { YAMLLexer.isFlowIndicator($0) }) { return quoted(value, ctx) }
        if needsQuotes(value) { return ctx.implicitKey || ctx.inFlow || !multiline ? quoted(value, ctx) : block(value, ctx) }
        if !ctx.implicitKey && !ctx.inFlow && multiline { return block(value, ctx) }
        if containsDocumentMarker(value) {
            if ctx.indent.isEmpty { return block(value, ctx) }   // only a string on its own, which a front matter never is
            if ctx.implicitKey && ctx.indent.count == 2 { return quoted(value, ctx) }
        }
        if YAMLCore.isNotString(value) { return quoted(value, ctx) }
        // Only in a flow collection it can have several lines by now.
        let text = multiline ? aroundNewlines(value, after: [lineFeed] + ctx.indent) : value
        return ctx.implicitKey ? text : YAMLFold.fold(text, ctx.indent, .flow, ctx.indentAtStart)
    }
    static func block(_ source: UTF16Text, _ ctx: YAMLContext) -> UTF16Text {
        var value = source
        // `/\n[\t ]+$/`: whitespace only on the last line.
        var w = value.count
        while w > 0, isBlank(value[w - 1]) { w -= 1 }
        if w < value.count && w > 0 && value[w - 1] == lineFeed { return quoted(value, ctx) }
        let indent: UTF16Text = !ctx.indent.isEmpty ? ctx.indent : containsDocumentMarker(value) ? [space, space] : []
        let literal = !lineLengthOverLimit(value, indent.count)
        if value.isEmpty { return units(literal ? "|\n" : ">\n") }
        var endStart = value.count
        while endStart > 0, value[endStart - 1] == lineFeed || isBlank(value[endStart - 1]) { endStart -= 1 }
        var end = UTF16Text(value[endStart...])
        let chomp: UTF16Text
        if let at = end.firstIndex(of: lineFeed) { chomp = value == end || at != end.count - 1 ? [unit("+")] : [] } else { chomp = [unit("-")] }
        if !end.isEmpty {
            value.removeLast(end.count)
            if end.last == lineFeed { end.removeLast() }
            // `/(^|(?<!\n))\n+(?!\n|$)/g` → `$&${indent}`: after each run of newlines that does not end the string.
            var out: UTF16Text = []
            for i in end.indices { out.append(end[i]); if end[i] == lineFeed && i + 1 < end.count && end[i + 1] != lineFeed { out += indent } }
            end = out
        }
        var startWithSpace = false, startEnd = 0, startNl = -1
        while startEnd < value.count {
            if value[startEnd] == space { startWithSpace = true } else if value[startEnd] == lineFeed { startNl = startEnd } else { break }
            startEnd += 1
        }
        var start = UTF16Text(value[..<(startNl < startEnd ? startNl + 1 : startEnd)])
        if !start.isEmpty { value.removeFirst(start.count); start = aroundNewlines(start, after: indent) }
        let header = (startWithSpace ? [indent.isEmpty ? unit("1") : unit("2")] : []) + chomp
        if !literal {
            let folded = aroundNewlines(unfoldMoreIndented(aroundNewlines(value, before: [lineFeed], after: [])), after: indent)
            var overflow = false
            let body = YAMLFold.fold(start + folded + end, indent, .block, indent.count) { overflow = true }
            if !overflow { return [unit(">")] + header + [lineFeed] + indent + body }
        }
        return [unit("|")] + header + [lineFeed] + indent + start + aroundNewlines(value, after: indent) + end
    }
    /// `.replace(/(?:^|\n)([\t ].*)(?:([\n\t ]*)\n(?![\n\t ]))?/g, '$1$2')`: more-indented lines are not folded.
    static func unfoldMoreIndented(_ s: UTF16Text) -> UTF16Text {
        func isEnd(_ c: UInt16) -> Bool { [lineFeed, carriageReturn, 0x2028, 0x2029].contains(c) }
        var out: UTF16Text = [], at = 0
        while at < s.count {
            let line = at == 0 && isBlank(s[0]) ? 0 : s[at] == lineFeed && at + 1 < s.count && isBlank(s[at + 1]) ? at + 1 : nil
            guard let line else { out.append(s[at]); at += 1; continue }
            let end = s[line...].firstIndex(where: isEnd) ?? s.count
            let next = s[end...].firstIndex { $0 != lineFeed && !isBlank($0) } ?? s.count
            // Of the white space after the line, the last line break goes, if the next line begins right after it.
            let hasBreak = next > end && s[next - 1] == lineFeed
            out += s[line..<(hasBreak ? next - 1 : end)]
            at = hasBreak ? next : end
        }
        return out
    }
}
