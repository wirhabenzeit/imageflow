// Ported from `yaml` 2.9.1 (https://eemeli.org/yaml), parse/parser.js.
// Copyright Eemeli Aro <eemeli@gmail.com>, ISC licence: the notice is in YAMLReader.swift.

/// Puts lexemes together to documents. It never fails: what does not fit becomes an `error` token.
final class YAMLTokenParser {
    var atNewLine = true, atScalar = false, indent = 0, offset = 0, onKeyLine = false
    var stack: [YAMLToken] = [], source: UTF16Text = [], type: YAMLToken.Kind = .newline
    var out: [YAMLToken] = []

    static func parse(_ text: UTF16Text) throws -> [YAMLToken] {
        let p = YAMLTokenParser()
        for lexeme in YAMLLexer.lex(text) {
            p.next(lexeme)
            // What follows calls itself for each level, and no front matter is nested so deeply.
            if p.stack.count > 64 { throw YAMLUnsupported() }
        }
        while !p.stack.isEmpty { p.pop() }
        return p.out
    }
    func next(_ source: UTF16Text) {
        self.source = source
        if atScalar { atScalar = false; step(); offset += source.count; return }
        guard let type = YAMLToken.Kind.of(source) else {
            pop(YAMLToken(.error, offset, 0, source)); offset += source.count; return
        }
        if type == .scalar { atNewLine = false; atScalar = true; self.type = .scalar; return }
        self.type = type
        step()
        switch type {
        case .newline: atNewLine = true; indent = 0
        case .space: if atNewLine && source[0] == space { indent += source.count }
        case .explicitKeyInd, .mapValueInd, .seqItemInd: if atNewLine { indent += source.count }
        case .docMode, .flowErrorEnd: return
        default: atNewLine = false
        }
        offset += source.count
    }
    var sourceToken: YAMLToken { YAMLToken(type, offset, indent, source) }
    func top(_ n: Int = 1) -> YAMLToken? { stack.count >= n ? stack[stack.count - n] : nil }
    func error() -> YAMLToken { YAMLToken(.error, offset, 0, source) }

    func step() {
        let top = self.top()
        if type == .docEnd && top?.type != .docEnd {
            while !stack.isEmpty { pop() }
            stack.append(YAMLToken(.docEnd, offset, 0, source))
            return
        }
        guard let top else { stream(); return }
        switch top.type {
        case .document: document(top)
        case .alias, .scalar, .singleQuoted, .doubleQuoted: scalar(top)
        case .blockScalar: blockScalar(top)
        case .blockMap: blockMap(top)
        case .blockSeq: blockSequence(top)
        case .flowCollection: flowCollection(top)
        case .docEnd: documentEnd(top)
        default: pop()
        }
    }
    func pop(_ error: YAMLToken? = nil) {
        guard let token = error ?? stack.popLast() else { out.append(self.error()); return }
        guard let top = self.top() else { out.append(token); return }
        if token.type == .blockScalar { token.indent = top.type == .document ? 0 : top.indent }
        else if token.type == .flowCollection && top.type == .document { token.indent = 0 }
        if token.type == .flowCollection { fixFlowSeqItems(token) }
        switch top.type {
        case .document: top.value = token
        case .blockScalar: top.props.append(token)
        case .blockMap:
            let it = top.lastItem
            if it.value != nil { top.items.append(YAMLToken.Item(key: token, sep: [])); onKeyLine = true; return }
            else if it.sep != nil { it.value = token }
            else { it.key = token; it.sep = []; onKeyLine = !it.explicitKey; return }
        case .blockSeq:
            let it = top.lastItem
            if it.value != nil { top.items.append(YAMLToken.Item(value: token)) } else { it.value = token }
        case .flowCollection:
            if let it = top.items.last, it.value == nil {
                if it.sep != nil { it.value = token } else { it.key = token; it.sep = [] }
            } else { top.items.append(YAMLToken.Item(key: token, sep: [])) }
            return
        default: pop(); pop(token)
        }
        if [.document, .blockMap, .blockSeq].contains(top.type) && (token.type == .blockMap || token.type == .blockSeq) {
            if let last = token.items.last, last.sep == nil, last.value == nil, !last.start.isEmpty, nonEmptyIndex(last.start) == -1,
               token.indent == 0 || last.start.allSatisfy({ $0.type != .comment || $0.indent < token.indent }) {
                if top.type == .document { top.end = last.start } else { top.items.append(YAMLToken.Item(start: last.start)) }
                token.items.removeLast()
            }
        }
    }
    func fixFlowSeqItems(_ fc: YAMLToken) {
        guard fc.open?.type == .flowSeqStart else { return }
        for it in fc.items {
            if let sep = it.sep, it.value == nil, !includes(it.start, .explicitKeyInd), !includes(sep, .mapValueInd) {
                if it.key != nil { it.value = it.key }
                it.key = nil
                if let v = it.value, v.isFlow { v.end = (v.end ?? []) + sep } else { it.start += sep }
                it.sep = nil
            }
        }
    }
    func stream() {
        switch type {
        case .directive, .byteOrderMark, .space, .comment, .newline: out.append(sourceToken)
        case .docMode, .docStart:
            let doc = YAMLToken(.document, offset, 0)
            if type == .docStart { doc.start.append(sourceToken) }
            stack.append(doc)
        default: out.append(error())
        }
    }
    func document(_ doc: YAMLToken) {
        if doc.value != nil { lineEnd(doc); return }
        switch type {
        case .docStart:
            if nonEmptyIndex(doc.start) != -1 { pop(); step() } else { doc.start.append(sourceToken) }
            return
        case .anchor, .tag, .space, .comment, .newline: doc.start.append(sourceToken); return
        default: break
        }
        if let bv = startBlockValue(doc) { stack.append(bv) } else { out.append(error()) }
    }
    /// `getPrevProps` and `getFirstKeyStartProps` together: takes the properties of a first key off its parent's last ones.
    func takeFirstKeyStartProps(_ parent: YAMLToken?) -> [YAMLToken] {
        guard let parent else { return [] }
        switch parent.type {
        case .document: return split(&parent.start)
        case .blockMap:
            let it = parent.lastItem
            if var sep = it.sep { defer { it.sep = sep }; return split(&sep) }
            return split(&it.start)
        case .blockSeq: return split(&parent.lastItem.start)
        default: return []
        }
    }
    func split(_ prev: inout [YAMLToken]) -> [YAMLToken] {
        if prev.isEmpty { return [] }
        var i = prev.count - 1
        while i >= 0, ![.docStart, .explicitKeyInd, .mapValueInd, .seqItemInd, .newline].contains(prev[i].type) { i -= 1 }
        i += 1
        while i < prev.count, prev[i].type == .space { i += 1 }
        let taken = Array(prev[i...])
        prev.removeSubrange(i...)
        return taken
    }
    func map(_ offset: Int, _ indent: Int, _ item: YAMLToken.Item) -> YAMLToken { let m = YAMLToken(.blockMap, offset, indent); m.items = [item]; return m }
    func scalar(_ scalar: YAMLToken) {
        if type == .mapValueInd {
            let start = takeFirstKeyStartProps(top(2))
            let sep = (scalar.end ?? []) + [sourceToken]
            scalar.end = nil
            onKeyLine = true
            stack[stack.count - 1] = map(scalar.offset, scalar.indent, YAMLToken.Item(start: start, key: scalar, sep: sep))
        } else { lineEnd(scalar) }
    }
    func blockScalar(_ scalar: YAMLToken) {
        switch type {
        case .space, .comment, .newline: scalar.props.append(sourceToken)
        case .scalar: scalar.source = source; atNewLine = true; indent = 0; pop()
        default: pop(); step()
        }
    }
    func blockMap(_ map: YAMLToken) {
        let it = map.lastItem
        switch type {
        case .newline:
            onKeyLine = false
            if let v = it.value {
                if v.end?.last?.type == .comment { v.end?.append(sourceToken) } else { map.items.append(YAMLToken.Item(start: [sourceToken])) }
            } else if it.sep != nil { it.sep?.append(sourceToken) } else { it.start.append(sourceToken) }
            return
        case .space, .comment:
            if it.value != nil { map.items.append(YAMLToken.Item(start: [sourceToken])) }
            else if it.sep != nil { it.sep?.append(sourceToken) }
            else {
                if atIndentedComment(it.start, map.indent), map.items.count >= 2, let prev = map.items[map.items.count - 2].value, prev.end != nil {
                    prev.end?.append(contentsOf: it.start + [sourceToken])
                    map.items.removeLast()
                    return
                }
                it.start.append(sourceToken)
            }
            return
        default: break
        }
        if indent >= map.indent {
            let atMapIndent = !onKeyLine && indent == map.indent
            let atNextItem = atMapIndent && (it.sep != nil || it.explicitKey) && type != .seqItemInd
            var start: [YAMLToken] = []
            if atNextItem, let sep = it.sep, it.value == nil {
                var nl: [Int] = []
                for (i, st) in sep.enumerated() {
                    switch st.type {
                    case .newline: nl.append(i)
                    case .space: break
                    case .comment: if st.indent > map.indent { nl = [] }
                    default: nl = []
                    }
                }
                if nl.count >= 2 { start = Array(sep[nl[1]...]); it.sep?.removeSubrange(nl[1]...) }
            }
            switch type {
            case .anchor, .tag:
                if atNextItem || it.value != nil { map.items.append(YAMLToken.Item(start: start + [sourceToken])); onKeyLine = true }
                else if it.sep != nil { it.sep?.append(sourceToken) }
                else { it.start.append(sourceToken) }
                return
            case .explicitKeyInd:
                if it.sep == nil && !it.explicitKey { it.start.append(sourceToken); it.explicitKey = true }
                else if atNextItem || it.value != nil { map.items.append(YAMLToken.Item(start: start + [sourceToken], explicitKey: true)) }
                else { stack.append(self.map(offset, indent, YAMLToken.Item(start: [sourceToken], explicitKey: true))) }
                onKeyLine = true
                return
            case .mapValueInd:
                if it.explicitKey {
                    if it.sep == nil {
                        if includes(it.start, .newline) { it.key = nil; it.sep = [sourceToken] }
                        else { let s = split(&it.start); stack.append(self.map(offset, indent, YAMLToken.Item(start: s, sep: [sourceToken]))) }
                    } else if it.value != nil { map.items.append(YAMLToken.Item(sep: [sourceToken])) }
                    else if includes(it.sep ?? [], .mapValueInd) { stack.append(self.map(offset, indent, YAMLToken.Item(start: start, sep: [sourceToken]))) }
                    else if let key = it.key, key.isFlow, !includes(it.sep ?? [], .newline) {
                        let s = split(&it.start)
                        let sep = (it.sep ?? []) + [sourceToken]
                        it.key = nil; it.sep = nil
                        stack.append(self.map(offset, indent, YAMLToken.Item(start: s, key: key, sep: sep)))
                    } else { it.sep?.append(contentsOf: start + [sourceToken]) }
                } else {
                    if it.sep == nil { it.key = nil; it.sep = [sourceToken] }
                    else if it.value != nil || atNextItem { map.items.append(YAMLToken.Item(start: start, sep: [sourceToken])) }
                    else if includes(it.sep ?? [], .mapValueInd) { stack.append(self.map(offset, indent, YAMLToken.Item(sep: [sourceToken]))) }
                    else { it.sep?.append(sourceToken) }
                }
                onKeyLine = true
                return
            case .alias, .scalar, .singleQuoted, .doubleQuoted:
                let fs = sourceToken
                if atNextItem || it.value != nil { map.items.append(YAMLToken.Item(start: start, key: fs, sep: [])); onKeyLine = true }
                else if it.sep != nil { stack.append(fs) }
                else { it.key = fs; it.sep = []; onKeyLine = true }
                return
            default:
                if let bv = startBlockValue(map) {
                    if bv.type == .blockSeq {
                        if !it.explicitKey, let sep = it.sep, !includes(sep, .newline) { pop(error()); return }
                    } else if atMapIndent { map.items.append(YAMLToken.Item(start: start)) }
                    stack.append(bv)
                    return
                }
            }
        }
        pop(); step()
    }
    func blockSequence(_ seq: YAMLToken) {
        let it = seq.lastItem
        switch type {
        case .newline:
            if let v = it.value {
                if v.end?.last?.type == .comment { v.end?.append(sourceToken) } else { seq.items.append(YAMLToken.Item(start: [sourceToken])) }
            } else { it.start.append(sourceToken) }
            return
        case .space, .comment:
            if it.value != nil { seq.items.append(YAMLToken.Item(start: [sourceToken])) }
            else {
                if atIndentedComment(it.start, seq.indent), seq.items.count >= 2, let prev = seq.items[seq.items.count - 2].value, prev.end != nil {
                    prev.end?.append(contentsOf: it.start + [sourceToken])
                    seq.items.removeLast()
                    return
                }
                it.start.append(sourceToken)
            }
            return
        case .anchor, .tag:
            if it.value == nil && indent > seq.indent { it.start.append(sourceToken); return }
        case .seqItemInd:
            if indent == seq.indent {
                if it.value != nil || includes(it.start, .seqItemInd) { seq.items.append(YAMLToken.Item(start: [sourceToken])) } else { it.start.append(sourceToken) }
                return
            }
        default: break
        }
        if indent > seq.indent, let bv = startBlockValue(seq) { stack.append(bv); return }
        pop(); step()
    }
    func flowCollection(_ fc: YAMLToken) {
        let it = fc.items.last
        if type == .flowErrorEnd {
            repeat { pop() } while top()?.type == .flowCollection
        } else if fc.end?.isEmpty ?? true {
            switch type {
            case .comma, .explicitKeyInd:
                if let it, it.sep == nil { it.start.append(sourceToken) } else { fc.items.append(YAMLToken.Item(start: [sourceToken])) }
                return
            case .mapValueInd:
                if let it, it.value == nil {
                    if it.sep != nil { it.sep?.append(sourceToken) } else { it.key = nil; it.sep = [sourceToken] }
                } else { fc.items.append(YAMLToken.Item(sep: [sourceToken])) }
                return
            case .space, .comment, .newline, .anchor, .tag:
                if let it, it.value == nil {
                    if it.sep != nil { it.sep?.append(sourceToken) } else { it.start.append(sourceToken) }
                } else { fc.items.append(YAMLToken.Item(start: [sourceToken])) }
                return
            case .alias, .scalar, .singleQuoted, .doubleQuoted:
                let fs = sourceToken
                if let it, it.value == nil {
                    if it.sep != nil { stack.append(fs) } else { it.key = fs; it.sep = [] }
                } else { fc.items.append(YAMLToken.Item(key: fs, sep: [])) }
                return
            case .flowMapEnd, .flowSeqEnd: fc.end = (fc.end ?? []) + [sourceToken]; return
            default: break
            }
            if let bv = startBlockValue(fc) { stack.append(bv) } else { pop(); step() }
        } else {
            let parent = top(2)
            if let parent, parent.type == .blockMap && ((type == .mapValueInd && parent.indent == fc.indent) || (type == .newline && parent.lastItem.sep == nil)) {
                pop(); step()
            } else if type == .mapValueInd && parent?.type != .flowCollection {
                let start = takeFirstKeyStartProps(parent)
                fixFlowSeqItems(fc)
                let sep = Array((fc.end ?? []).dropFirst()) + [sourceToken]
                fc.end = fc.end.map { Array($0.prefix(1)) }
                onKeyLine = true
                stack[stack.count - 1] = map(fc.offset, fc.indent, YAMLToken.Item(start: start, key: fc, sep: sep))
            } else { lineEnd(fc) }
        }
    }
    func startBlockValue(_ parent: YAMLToken) -> YAMLToken? {
        switch type {
        case .alias, .scalar, .singleQuoted, .doubleQuoted: return sourceToken
        case .blockScalarHeader: let t = YAMLToken(.blockScalar, offset, indent); t.props = [sourceToken]; return t
        case .flowMapStart, .flowSeqStart: let t = YAMLToken(.flowCollection, offset, indent); t.open = sourceToken; t.end = []; return t
        case .seqItemInd: let t = YAMLToken(.blockSeq, offset, indent); t.items = [YAMLToken.Item(start: [sourceToken])]; return t
        case .explicitKeyInd:
            onKeyLine = true
            return map(offset, indent, YAMLToken.Item(start: takeFirstKeyStartProps(parent) + [sourceToken], explicitKey: true))
        case .mapValueInd:
            onKeyLine = true
            return map(offset, indent, YAMLToken.Item(start: takeFirstKeyStartProps(parent), sep: [sourceToken]))
        default: return nil
        }
    }
    func atIndentedComment(_ start: [YAMLToken], _ indent: Int) -> Bool {
        type == .comment && self.indent > indent && start.allSatisfy { $0.type == .newline || $0.type == .space }
    }
    func documentEnd(_ docEnd: YAMLToken) {
        if type != .docMode {
            docEnd.end = (docEnd.end ?? []) + [sourceToken]
            if type == .newline { pop() }
        }
    }
    func lineEnd(_ token: YAMLToken) {
        switch type {
        case .comma, .docStart, .docEnd, .flowSeqEnd, .flowMapEnd, .mapValueInd: pop(); step()
        default:
            if type == .newline { onKeyLine = false }
            token.end = (token.end ?? []) + [sourceToken]
            if type == .newline { pop() }
        }
    }
}
