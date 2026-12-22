// Ported from `yaml` 2.9.1 (https://eemeli.org/yaml), parse/lexer.js, with all input at hand.
// Copyright Eemeli Aro <eemeli@gmail.com>, ISC licence: the notice is in YAMLReader.swift.

/// Cuts a text into lexemes. Together they are the text again, but for the marks.
struct YAMLLexer {
    /// Marks in the output that are no source text.
    static let document: UTF16Text = [0x02], flowEnd: UTF16Text = [0x18], scalar: UTF16Text = [0x1F]
    static let byteOrderMark: UInt16 = 0xFEFF
    enum State { case stream, lineStart, blockStart, doc, flow }
    let b: UTF16Text
    var pos = 0
    var out: [UTF16Text] = []
    var blockScalarIndent = -1, blockScalarKeep = false
    var flowKey = false, flowLevel = 0, indentNext = 0, indentValue = 0

    init(_ source: UTF16Text) { b = source }
    static func lex(_ source: UTF16Text) -> [UTF16Text] {
        var l = YAMLLexer(source)
        var next = State.stream
        while l.pos + 1 <= l.b.count {
            switch next {
            case .stream: next = l.parseStream()
            case .lineStart: next = l.parseLineStart()
            case .blockStart: next = l.parseBlockStart()
            case .doc: next = l.parseDocument()
            case .flow: next = l.parseFlowCollection()
            }
        }
        return l.out
    }
    func at(_ i: Int) -> UInt16? { i >= 0 && i < b.count ? b[i] : nil }
    func charAt(_ n: Int) -> UInt16? { at(pos + n) }
    static func isEmpty(_ c: UInt16?) -> Bool { c == nil || c == space || c == lineFeed || c == carriageReturn || c == tab }
    static func isFlowIndicator(_ c: UInt16?) -> Bool { c == unit(",") || c == unit("[") || c == unit("]") || c == unit("{") || c == unit("}") }
    static func isNotAnchorChar(_ c: UInt16?) -> Bool { c == nil || c == space || c == lineFeed || c == carriageReturn || c == tab || isFlowIndicator(c) }
    func indexOf(_ c: UInt16, _ from: Int) -> Int {
        var i = max(0, from)
        while i < b.count { if b[i] == c { return i }; i += 1 }
        return -1
    }
    func atLineEnd() -> Bool {
        var i = pos
        while at(i) == space || at(i) == tab { i += 1 }
        let ch = at(i)
        if ch == nil || ch == unit("#") || ch == lineFeed { return true }
        if ch == carriageReturn { return at(i + 1) == lineFeed }
        return false
    }
    func isMarker(_ i: Int) -> (dash: Bool, dots: Bool) {
        (at(i) == unit("-") && at(i + 1) == unit("-") && at(i + 2) == unit("-"), at(i) == unit(".") && at(i + 1) == unit(".") && at(i + 2) == unit("."))
    }
    func continueScalar(_ offset: Int) -> Int {
        let ch = at(offset)
        if indentNext > 0 {
            var indent = 0
            while at(offset + indent) == space { indent += 1 }
            let c = at(offset + indent)
            if c == carriageReturn, at(indent + offset + 1) == lineFeed { return offset + indent + 1 }
            return c == lineFeed || indent >= indentNext ? offset + indent : -1
        }
        if ch == unit("-") || ch == unit(".") {
            let m = isMarker(offset)
            if (m.dash || m.dots) && YAMLLexer.isEmpty(at(offset + 3)) { return -1 }
        }
        return offset
    }
    /// The rest of the line, as its end index.
    func lineEnd() -> Int {
        var end = indexOf(lineFeed, pos)
        if end == -1 { return b.count }
        if end > 0, at(end - 1) == carriageReturn { end -= 1 }
        return max(end, pos)
    }
    @discardableResult mutating func pushCount(_ n: Int) -> Int {
        if n > 0 { out.append(UTF16Text(b[pos..<min(pos + n, b.count)])); pos += n; return n }
        return 0
    }
    @discardableResult mutating func pushToIndex(_ i: Int, _ allowEmpty: Bool) -> Int {
        let end = min(i, b.count)
        if end > pos { let n = end - pos; out.append(UTF16Text(b[pos..<end])); pos += n; return n }
        if allowEmpty { out.append([]) }
        return 0
    }
    @discardableResult mutating func pushNewline() -> Int {
        if charAt(0) == lineFeed { return pushCount(1) }
        if charAt(0) == carriageReturn && charAt(1) == lineFeed { return pushCount(2) }
        return 0
    }
    @discardableResult mutating func pushSpaces(_ tabs: Bool) -> Int {
        var i = pos
        while at(i) == space || (tabs && at(i) == tab) { i += 1 }
        return pushCount(i - pos)
    }
    @discardableResult mutating func pushUntil(_ test: (UInt16?) -> Bool) -> Int {
        var i = pos
        while !test(at(i)) { i += 1 }
        return pushToIndex(i, false)
    }
    mutating func parseStream() -> State {
        if charAt(0) == YAMLLexer.byteOrderMark { pushCount(1) }
        let line = lineEnd() - pos
        if charAt(0) == unit("%") {
            // A directive: `%YAML`, `%TAG`. A comment may follow it.
            func isBlank(_ i: Int) -> Bool { at(i) == space || at(i) == tab }
            var end = (pos..<(pos + line)).first { b[$0] == unit("#") && isBlank($0 - 1) } ?? pos + line
            while isBlank(end - 1) { end -= 1 }
            let n = pushCount(end - pos) + pushSpaces(true)
            pushCount(line - n)
            pushNewline()
            return .stream
        }
        if atLineEnd() {
            let sp = pushSpaces(true)
            pushCount(line - sp)
            pushNewline()
            return .stream
        }
        out.append(YAMLLexer.document)
        return parseLineStart()
    }
    mutating func parseLineStart() -> State {
        let ch = charAt(0)
        if ch == unit("-") || ch == unit(".") {
            let m = isMarker(pos)
            if (m.dash || m.dots) && YAMLLexer.isEmpty(charAt(3)) {
                pushCount(3)
                indentValue = 0; indentNext = 0
                return m.dash ? .doc : .stream
            }
        }
        indentValue = pushSpaces(false)
        if indentNext > indentValue && !YAMLLexer.isEmpty(charAt(1)) { indentNext = indentValue }
        return parseBlockStart()
    }
    mutating func parseBlockStart() -> State {
        let c0 = charAt(0), c1 = charAt(1)
        if (c0 == unit("-") || c0 == unit("?") || c0 == unit(":")) && YAMLLexer.isEmpty(c1) {
            let n = pushCount(1) + pushSpaces(true)
            indentNext = indentValue + 1
            indentValue += n
            return .blockStart
        }
        return .doc
    }
    mutating func parseDocument() -> State {
        pushSpaces(true)
        // The line is taken before the indicators, and then read at an offset into it: `end` stays the line's end.
        let end = lineEnd()
        pushIndicators()
        guard pos < end else { pushNewline(); return parseLineStart() }
        switch b[pos] {
        case unit("#"):
            pushCount(end - pos); pushNewline(); return parseLineStart()
        case unit("{"), unit("["):
            pushCount(1); flowKey = false; flowLevel = 1; return .flow
        case unit("}"), unit("]"): pushCount(1); return .doc
        case unit("*"): pushUntil(YAMLLexer.isNotAnchorChar); return .doc
        case unit("\""), unit("'"): return parseQuotedScalar()
        case unit("|"), unit(">"):
            parseBlockScalarHeader()
            pushSpaces(true)
            pushCount(end - pos)
            pushNewline()
            return parseBlockScalar()
        default: return parsePlainScalar()
        }
    }
    mutating func parseFlowCollection() -> State {
        var nl = 0, sp = 0, indent = -1
        repeat {
            nl = pushNewline()
            if nl > 0 { sp = pushSpaces(false); indent = sp; indentValue = sp } else { sp = 0 }
            sp += pushSpaces(true)
        } while nl + sp > 0
        let end = lineEnd()
        let l0 = pos < end ? at(pos) : nil
        let m = isMarker(pos)
        if (indent != -1 && indent < indentNext && l0 != unit("#")) ||
            (indent == 0 && (m.dash || m.dots) && YAMLLexer.isEmpty(pos + 3 < end ? at(pos + 3) : nil)) {
            let atFlowEndMarker = indent == indentNext - 1 && flowLevel == 1 && (l0 == unit("]") || l0 == unit("}"))
            if !atFlowEndMarker {
                flowLevel = 0
                out.append(YAMLLexer.flowEnd)
                return parseLineStart()
            }
        }
        while pos < end, b[pos] == unit(",") { pushCount(1); pushSpaces(true); flowKey = false }
        pushIndicators()
        guard pos < end else { return .flow }
        switch b[pos] {
        case unit("#"): pushCount(end - pos); return .flow
        case unit("{"), unit("["): pushCount(1); flowKey = false; flowLevel += 1; return .flow
        case unit("}"), unit("]"):
            pushCount(1); flowKey = true; flowLevel -= 1
            return flowLevel != 0 ? .flow : .doc
        case unit("*"): pushUntil(YAMLLexer.isNotAnchorChar); return .flow
        case unit("\""), unit("'"): flowKey = true; return parseQuotedScalar()
        case unit(":"):
            let next = charAt(1)
            if flowKey || YAMLLexer.isEmpty(next) || next == unit(",") {
                flowKey = false
                pushCount(1); pushSpaces(true)
                return .flow
            }
        default: break
        }
        flowKey = false
        return parsePlainScalar()
    }
    mutating func parseQuotedScalar() -> State {
        let quote = b[pos]
        var end = indexOf(quote, pos + 1)
        if quote == unit("'") {
            while end != -1 && at(end + 1) == unit("'") { end = indexOf(quote, end + 2) }
        } else {
            while end != -1 {
                var n = 0
                while at(end - 1 - n) == unit("\\") { n += 1 }
                if n % 2 == 0 { break }
                end = indexOf(quote, end + 1)
            }
        }
        // Only newlines within the quotes; without a closing quote there are none to look at (`substring(0, -1)`).
        let limit = max(0, end)
        func newline(_ from: Int) -> Int { let i = indexOf(lineFeed, from); return i != -1 && i < limit ? i : -1 }
        var nl = newline(pos)
        if nl != -1 {
            while nl != -1 {
                let cs = continueScalar(nl + 1)
                if cs == -1 { break }
                nl = newline(cs)
            }
            if nl != -1 { end = nl - (at(nl - 1) == carriageReturn ? 2 : 1) }
        }
        if end == -1 { end = b.count }
        pushToIndex(end + 1, false)
        return flowLevel != 0 ? .flow : .doc
    }
    mutating func parseBlockScalarHeader() {
        blockScalarIndent = -1
        blockScalarKeep = false
        var i = pos
        while true {
            i += 1
            let ch = at(i)
            if ch == unit("+") { blockScalarKeep = true }
            else if let ch, ch > 48 && ch <= 57 { blockScalarIndent = Int(ch) - 48 - 1 }
            else if ch != unit("-") { break }
        }
        pushUntil { YAMLLexer.isEmpty($0) || $0 == unit("#") }
    }
    mutating func parseBlockScalar() -> State {
        var nl = pos - 1
        var indent = 0
        var i = pos
        loop: while let ch = at(i) {
            switch ch {
            case space: indent += 1
            case lineFeed: nl = i; indent = 0
            case carriageReturn: if at(i + 1) != lineFeed { break loop }
            default: break loop
            }
            i += 1
        }
        if indent >= indentNext {
            if blockScalarIndent == -1 { indentNext = indent }
            else { indentNext = blockScalarIndent + (indentNext == 0 ? 1 : indentNext) }
            repeat {
                let cs = continueScalar(nl + 1)
                if cs == -1 { break }
                nl = indexOf(lineFeed, cs)
            } while nl != -1
            if nl == -1 { nl = b.count }
        }
        var j = nl + 1
        while at(j) == space { j += 1 }
        if at(j) == tab {
            while let ch = at(j), ch == tab || ch == space || ch == carriageReturn || ch == lineFeed { j += 1 }
            nl = j - 1
        } else if !blockScalarKeep {
            while true {
                var i = nl - 1
                if at(i) == carriageReturn { i -= 1 }
                let lastChar = i
                while at(i) == space { i -= 1 }
                if at(i) == lineFeed && i >= pos && i + 1 + indent > lastChar { nl = i } else { break }
            }
        }
        out.append(YAMLLexer.scalar)
        pushToIndex(nl + 1, true)
        return parseLineStart()
    }
    mutating func parsePlainScalar() -> State {
        let inFlow = flowLevel > 0
        var end = pos - 1, i = pos
        while var ch = at(i) {
            if ch == unit(":") {
                let next = at(i + 1)
                if YAMLLexer.isEmpty(next) || (inFlow && YAMLLexer.isFlowIndicator(next)) { break }
                end = i
            } else if YAMLLexer.isEmpty(ch) {
                var next = at(i + 1)
                if ch == carriageReturn {
                    if next == lineFeed { i += 1; ch = lineFeed; next = at(i + 1) } else { end = i }
                }
                if next == unit("#") || (inFlow && YAMLLexer.isFlowIndicator(next)) { break }
                if ch == lineFeed {
                    let cs = continueScalar(i + 1)
                    if cs == -1 { break }
                    i = max(i, cs - 2)
                }
            } else {
                if inFlow && YAMLLexer.isFlowIndicator(ch) { break }
                end = i
            }
            i += 1
        }
        out.append(YAMLLexer.scalar)
        pushToIndex(end + 1, true)
        return inFlow ? .flow : .doc
    }
    mutating func pushIndicators() {
        while true {
            switch charAt(0) {
            case unit("!"): pushTag(); pushSpaces(true); continue
            case unit("&"): pushUntil(YAMLLexer.isNotAnchorChar); pushSpaces(true); continue
            case unit("-"), unit("?"), unit(":"):
                let inFlow = flowLevel > 0
                let c1 = charAt(1)
                if YAMLLexer.isEmpty(c1) || (inFlow && YAMLLexer.isFlowIndicator(c1)) {
                    if !inFlow { indentNext = indentValue + 1 } else if flowKey { flowKey = false }
                    pushCount(1); pushSpaces(true)
                    continue
                }
            default: break
            }
            return
        }
    }
    static let tagChars = Set(units("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-#;/?:@&=+$_.!~*'()"))
    static func isHex(_ c: UInt16?) -> Bool { guard let c else { return false }; return (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102) }
    mutating func pushTag() {
        if charAt(1) == unit("<") {
            var i = pos + 2
            while !YAMLLexer.isEmpty(at(i)) && at(i) != unit(">") { i += 1 }
            pushToIndex(at(i) == unit(">") ? i + 1 : i, false)
        } else {
            var i = pos + 1
            while let ch = at(i) {
                if YAMLLexer.tagChars.contains(ch) { i += 1 }
                else if ch == unit("%") && YAMLLexer.isHex(at(i + 1)) && YAMLLexer.isHex(at(i + 2)) { i += 3 }
                else { break }
            }
            pushToIndex(i, false)
        }
    }
}
