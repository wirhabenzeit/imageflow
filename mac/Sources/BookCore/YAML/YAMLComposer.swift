// Ported from `yaml` 2.9.1 (https://eemeli.org/yaml), compose/*.js.
// Copyright Eemeli Aro <eemeli@gmail.com>, ISC licence: the notice is in YAMLReader.swift.

/// Makes values of the tokens, and counts what is wrong: the merge asks whether there are errors, never which.
final class YAMLComposer {
    var errors = 0
    /// Whether the text has something whose value JSON cannot hold. It is read to its end all the same, for its errors.
    var isUnsupported = false
    /// Comments, blank lines and tags so far.
    private var extras = 0
    /// What `%TAG` and `%YAML` lines say.
    private var tagPrefixes = ["!!": "tag:yaml.org,2002:"], atDirectives = false, isVersion11 = false
    private struct Props { var hasComment = false, comma: YAMLToken?, found: YAMLToken?, hasNewline = false, anchor: YAMLToken?, tag: YAMLToken?, newlineAfterProp: YAMLToken?, end = 0, start = 0 }
    var atRoot = true

    /// The first document's root, and whether the text has an error or more documents than one.
    func compose(_ tokens: [YAMLToken]) throws -> YAMLNode? {
        var docs: [YAMLNode] = []
        for token in tokens {
            switch token.type {
            case .directive: directive(token)
            case .document:
                docs.append(try composeDoc(token))
                if atDirectives && !includes(token.start, .docStart) { errors += 1 }
                atDirectives = false
            case .byteOrderMark, .space, .comment, .newline: break
            case .docEnd:
                if docs.isEmpty { errors += 1 } else { _ = resolveEnd(token.end, 0, true) }
            default: errors += 1
            }
        }
        if docs.count > 1 || docs.isEmpty && atDirectives { errors += 1 }
        return docs.first
    }
    /// `Directives.add`. Only what comes before the first document counts, as a second one is an error.
    private func directive(_ token: YAMLToken) {
        isUnsupported = true
        atDirectives = true
        let parts = trimmed(String(decoding: token.source, as: UTF16.self)).utf8.split { $0 == 0x20 || $0 == 0x09 }.map { String(Substring($0)) }
        switch parts.first {
        case "%TAG"?:
            if parts.count != 3 { errors += 1 }
            if parts.count >= 3 { tagPrefixes[parts[1]] = parts[2] }
        case "%YAML"?:
            guard parts.count == 2 else { errors += 1; return }
            if parts[1] == "1.1" || parts[1] == "1.2" { isVersion11 = parts[1] == "1.1"; return }
            let numbers = parts[1].utf8.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
            if numbers.count != 2 || !numbers.allSatisfy({ !$0.isEmpty && $0.allSatisfy(isDigit) }) { errors += 1 }
        default: break
        }
    }
    private func composeDoc(_ doc: YAMLToken) throws -> YAMLNode {
        atRoot = true
        let props = resolveProps(doc.start, indicator: .docStart, next: doc.value ?? doc.end?.first, offset: doc.offset, parentIndent: 0, startOnNewline: true)
        if props.found != nil, let v = doc.value, v.type == .blockMap || v.type == .blockSeq, !props.hasNewline { errors += 1 }
        let node = try doc.value.map { try composeNode($0, props) } ?? composeEmptyNode(props.end, doc.start, props)
        _ = resolveEnd(doc.end, node.nodeEnd, false)
        return node
    }
    private func resolveEnd(_ end: [YAMLToken]?, _ offset: Int, _ reqSpace: Bool) -> Int {
        var offset = offset, hasSpace = false
        for token in end ?? [] {
            switch token.type {
            case .space, .newline: hasSpace = true
            case .comment:
                extras += 1
                if reqSpace && !hasSpace { errors += 1 }
            default: errors += 1
            }
            offset += token.source.count
        }
        return offset
    }
    private func resolveProps(_ tokens: [YAMLToken], flow: Bool = false, indicator: YAMLToken.Kind, next: YAMLToken?, offset: Int, parentIndent: Int, startOnNewline: Bool) -> Props {
        var p = Props()
        var atNewline = startOnNewline, hasSpace = startOnNewline, reqSpace = false
        var tab: YAMLToken?, start: Int?
        for token in tokens {
            if reqSpace {
                if token.type != .space && token.type != .newline && token.type != .comma { errors += 1 }
                reqSpace = false
            }
            if tab != nil {
                if atNewline && token.type != .comment && token.type != .newline { errors += 1 }
                tab = nil
            }
            if token.type == indicator && ![.space, .comment, .newline, .anchor, .tag].contains(token.type) {
                if p.anchor != nil || p.tag != nil { errors += 1 }
                if p.found != nil { errors += 1 }
                p.found = token
                atNewline = indicator == .seqItemInd || indicator == .explicitKeyInd
                hasSpace = false
                continue
            }
            switch token.type {
            case .space:
                if !flow && (indicator != .docStart || next?.type != .flowCollection) && token.source.contains(unit("\t")) { tab = token }
                hasSpace = true
            case .comment:
                extras += 1
                p.hasComment = true
                if !hasSpace { errors += 1 }
                atNewline = false
            case .newline:
                if atNewline && (p.found == nil || indicator != .seqItemInd) { extras += 1 }
                atNewline = true
                p.hasNewline = true
                if p.anchor != nil || p.tag != nil { p.newlineAfterProp = token }
                hasSpace = true
            case .anchor:
                if p.anchor != nil { errors += 1 }
                p.anchor = token
                start = start ?? token.offset
                atNewline = false; hasSpace = false; reqSpace = true
            case .tag:
                extras += 1
                if p.tag != nil { errors += 1 }
                p.tag = token
                start = start ?? token.offset
                atNewline = false; hasSpace = false; reqSpace = true
            case .comma where flow:
                if p.comma != nil { errors += 1 }
                p.comma = token
                atNewline = false; hasSpace = false
            default:
                errors += 1
                atNewline = false; hasSpace = false
            }
        }
        p.end = tokens.last.map { $0.offset + $0.source.count } ?? offset
        if reqSpace, let next, next.type != .space, next.type != .newline, next.type != .comma, next.type != .scalar || !next.source.isEmpty { errors += 1 }
        if let tab, (atNewline && tab.indent <= parentIndent) || next?.type == .blockMap || next?.type == .blockSeq { errors += 1 }
        p.start = start ?? p.end
        return p
    }
    private func composeNode(_ token: YAMLToken, _ props: Props) throws -> YAMLNode {
        var node: YAMLNode?
        switch token.type {
        case .alias:
            let name = Array(token.source.dropFirst())
            if name.isEmpty { errors += 1 }
            let n = YAMLNode(.alias(try string(name)))
            n.nodeEnd = resolveEnd(token.end, token.offset + token.source.count, true)
            if props.anchor != nil || props.tag != nil { errors += 1 }
            node = n
        case .scalar, .singleQuoted, .doubleQuoted, .blockScalar:
            node = try composeScalar(token, props.tag)
        case .blockMap, .blockSeq, .flowCollection:
            node = try composeCollection(token, props)
        default: errors += 1
        }
        if let node {
            if let anchor = props.anchor, token.type != .alias { try name(node, anchor) }
            if props.hasComment { node.hasComment = true }
            return node
        }
        return try composeEmptyNode(token.offset, nil, props)
    }
    private func name(_ node: YAMLNode, _ anchor: YAMLToken) throws {
        let name = try string(Array(anchor.source.dropFirst()))
        if name.isEmpty { errors += 1 }
        node.anchor = name
    }
    private func composeEmptyNode(_ offset: Int, _ before: [YAMLToken]?, _ props: Props) throws -> YAMLNode {
        // `emptyScalarPosition`
        var at = offset
        if let before {
            var i = before.count - 1
            while i >= 0 {
                if [.space, .comment, .newline].contains(before[i].type) { at -= before[i].source.count; i -= 1; continue }
                i += 1
                while i < before.count, before[i].type == .space { at += before[i].source.count; i += 1 }
                break
            }
        }
        let node = try composeScalar(YAMLToken(.scalar, at, -1), props.tag)
        if let anchor = props.anchor { try name(node, anchor) }
        node.hasComment = props.hasComment
        return node
    }
    /// The key of a mapping. What stands before it is no part of its name.
    private func composeKey(_ token: YAMLToken?, _ start: [YAMLToken], _ props: Props) throws -> YAMLNode {
        let before = extras
        let node = try token.map { try composeNode($0, props) } ?? composeEmptyNode(props.end, start, props)
        node.hasExtras = extras > before
        return node
    }
    /// `Directives.tagName`.
    private func tagName(_ token: YAMLToken) throws -> String? {
        let s = try string(token.source)
        if s == "!" { return "!" }
        if s.begins(with: "!<") {
            let verbatim = String(s.dropFirst(2).dropLast(1))
            if verbatim == "!" || verbatim == "!!" { errors += 1; return nil }
            if !s.ends(with: ">") { errors += 1 }
            return verbatim.isEmpty ? nil : verbatim   // `!<>`: the empty string is falsy, so the value is read as without a tag
        }
        guard let bang = s.lastIndex(of: "!") else { errors += 1; return nil }
        let handle = s[...bang], suffix = String(s[s.index(after: bang)...])
        if suffix.isEmpty { errors += 1 }
        if let prefix = tagPrefixes[String(handle)] {
            guard let decoded = suffix.removingPercentEncoding else { errors += 1; return nil }
            return prefix + decoded
        }
        if handle == "!" { return s }
        errors += 1
        return nil
    }
    /// The short name of a tag whose value is another object, if this kind of value can have it.
    private func objectTag(_ tag: String, _ names: [String]) -> String? {
        let known = isVersion11 ? nil : names.first { tag == "tag:yaml.org,2002:" + $0 }
        if known != nil { isUnsupported = true }
        return known
    }
    /// `/^\d{4}-\d\d?-\d\d?(?:(?:t|T|[ \t]+)\d\d?:\d\d?:\d\d?(\.\d+)?(?:[ \t]*(Z|[-+][012]?\d(?::\d\d)?))?)?$/`
    private static func isTimestamp(_ text: UTF16Text) -> Bool {
        var rest = text[...]
        func digits(_ least: Int, _ most: Int) -> Bool {
            let count = rest.prefix(most).prefix { $0 >= 48 && $0 <= 57 }.count
            rest = rest.dropFirst(count)
            return count >= least
        }
        func skip(_ characters: String) -> Bool {
            guard let first = rest.first, units(characters).contains(first) else { return false }
            rest = rest.dropFirst()
            return true
        }
        func skipBlanks() -> Bool { let had = skip(" \t"); while skip(" \t") {}; return had }
        guard digits(4, 4), skip("-"), digits(1, 2), skip("-"), digits(1, 2) else { return false }
        if rest.isEmpty { return true }
        guard skip("tT") || skipBlanks(), digits(1, 2), skip(":"), digits(1, 2), skip(":"), digits(1, 2) else { return false }
        if skip("."), !digits(1, .max) { return false }
        if rest.isEmpty { return true }
        _ = skipBlanks()
        if skip("Z") { return rest.isEmpty }
        guard skip("-+") else { return false }
        let hour = rest.prefix { $0 >= 48 && $0 <= 57 }
        guard digits(1, 2), hour.count == 1 || hour.first.map({ $0 <= 50 }) == true else { return false }
        return rest.isEmpty || skip(":") && digits(2, 2) && rest.isEmpty
    }
    private func composeScalar(_ token: YAMLToken, _ tagToken: YAMLToken?) throws -> YAMLNode {
        let value: UTF16Text, node = YAMLNode(.scalar(.null))
        if token.type == .blockScalar { value = resolveBlockScalar(token); node.nodeEnd = token.offset + blockScalarLength(token) }
        else {
            switch token.type {
            case .singleQuoted: value = singleQuotedValue(token.source)
            case .doubleQuoted: value = doubleQuotedValue(token.source)
            default:
                if let c = token.source.first, c == tab || [",", "%", "|", ">", "@", "`"].contains(where: { unit($0) == c }) { errors += 1 }
                value = unfoldLines(token.source)
            }
            node.nodeEnd = resolveEnd(token.end, token.offset + token.source.count, true)
        }
        node.source = value
        node.hasComment = includes((token.end ?? []) + token.props, .comment)
        node.hasTag = tagToken != nil
        switch token.type {
        case .singleQuoted: node.style = .singleQuoted
        case .doubleQuoted: node.style = .doubleQuoted
        case .blockScalar: node.style = .block
        default: break
        }
        func plain() -> YAMLScalar {
            if YAMLCore.isNull(value) { return .null }
            if let b = YAMLCore.bool(value) { return .bool(b) }
            if let n = YAMLCore.number(value) { return .number(n) }
            return .string(value)
        }
        guard let tagToken, let tag = try tagName(tagToken) else {
            node.kind = .scalar(token.type == .scalar ? plain() : .string(value))
            return node
        }
        if let object = objectTag(tag, ["binary", "timestamp", "merge"]) {
            if object == "timestamp" && !Self.isTimestamp(value) { errors += 1 }
            node.object = object
            return node
        }
        let read = plain()
        switch (tag, read) {
        case ("tag:yaml.org,2002:null", .null), ("tag:yaml.org,2002:bool", .bool): node.kind = .scalar(read)
        case ("tag:yaml.org,2002:int", .number) where YAMLCore.isOct(value) || YAMLCore.isInt(value) || YAMLCore.isHex(value): node.kind = .scalar(read)
        case ("tag:yaml.org,2002:float", .number) where YAMLCore.special(value) != nil || YAMLCore.isFloat(value): node.kind = .scalar(read)
        default: node.kind = .scalar(.string(value))   // `!!str`, and an unresolved tag, which is a warning
        }
        return node
    }
    private func composeCollection(_ token: YAMLToken, _ props: Props) throws -> YAMLNode {
        let isMap = token.type == .blockMap || token.type == .flowCollection && token.open?.type == .flowMapStart
        let object = try props.tag.flatMap { try tagName($0) }.flatMap { objectTag($0, isMap ? ["set"] : ["omap", "pairs"]) }
        if token.type == .blockSeq {
            let last = [props.anchor, props.tag].compactMap { $0?.offset }.max()
            if let last, props.newlineAfterProp.map({ $0.offset < last }) ?? true { errors += 1 }
        }
        let node: YAMLNode
        switch token.type {
        case .blockMap: node = try resolveBlockMap(token)
        case .blockSeq: node = try resolveBlockSeq(token)
        default: node = try resolveFlowCollection(token)
        }
        if let object { node.object = object; check(node, as: object) }
        return node
    }
    /// What `!!set`, `!!omap` and `!!pairs` ask of their collection.
    private func check(_ node: YAMLNode, as object: String) {
        switch node.kind {
        case .map(let items):
            func isNull(_ value: YAMLNode?) -> Bool {
                guard let value else { return true }
                if case .scalar(.null) = value.kind { return !value.hasComment && !value.hasTag }
                return false
            }
            if !items.allSatisfy({ isNull($0.value) }) { errors += 1 }
        case .seq(let items):
            var keys = Set<YAMLMapKey>()
            for item in items {
                if case .map(let pairs) = item.kind, pairs.count > 1 { errors += 1 }
                let key = item.pairKey
                // An alias is looked at only when the value is made (`YAMLValues`).
                if object == "omap", case .scalar = key.kind, !keys.insert(YAMLMapKey(key)).inserted { errors += 1 }
            }
        default: break
        }
    }
    private func containsNewline(_ key: YAMLToken?) -> Bool {
        guard let key else { return false }
        switch key.type {
        case .alias, .scalar, .singleQuoted, .doubleQuoted: return key.source.contains(lineFeed) || includes(key.end ?? [], .newline)
        case .flowCollection:
            return key.items.contains { includes($0.start, .newline) || includes($0.sep ?? [], .newline) || containsNewline($0.key) || containsNewline($0.value) }
        default: return true
        }
    }
    /// Counts a key that the mapping has already. Two dates are two objects, so they are never the same key.
    private func check(_ key: YAMLNode, among keys: inout Set<YAMLScalar>) {
        if key.object == nil, case .scalar(let scalar) = key.kind, !keys.insert(scalar).inserted { errors += 1 }
    }
    private func resolveBlockMap(_ bm: YAMLToken) throws -> YAMLNode {
        atRoot = false
        var items: [(key: YAMLNode, value: YAMLNode?)] = [], keys = Set<YAMLScalar>()
        var offset = bm.offset, commentEnd: Int?
        for item in bm.items {
            let key = item.key, sep = item.sep, value = item.value
            let keyProps = resolveProps(item.start, indicator: .explicitKeyInd, next: key ?? sep?.first, offset: offset, parentIndent: bm.indent, startOnNewline: true)
            let implicitKey = keyProps.found == nil
            if implicitKey {
                if let key {
                    if key.type == .blockSeq { errors += 1 } else if key.indent != bm.indent { errors += 1 }
                }
                if keyProps.anchor == nil && keyProps.tag == nil && sep == nil { commentEnd = keyProps.end; continue }
                if keyProps.newlineAfterProp != nil || containsNewline(key) { errors += 1 }
            } else if keyProps.found?.indent != bm.indent { errors += 1 }
            let keyNode = try composeKey(key, item.start, keyProps)
            check(keyNode, among: &keys)
            let valueProps = resolveProps(sep ?? [], indicator: .mapValueInd, next: value, offset: keyNode.nodeEnd, parentIndent: bm.indent,
                                          startOnNewline: key == nil || key?.type == .blockScalar)
            offset = valueProps.end
            if let found = valueProps.found {
                if implicitKey {
                    if value?.type == .blockMap && !valueProps.hasNewline { errors += 1 }
                    if keyProps.start < found.offset - 1024 { errors += 1 }
                }
                let valueNode = try value.map { try composeNode($0, valueProps) } ?? composeEmptyNode(offset, sep, valueProps)
                offset = valueNode.nodeEnd
                items.append((keyNode, valueNode))
            } else {
                if implicitKey { errors += 1 }
                items.append((keyNode, nil))
            }
        }
        if let c = commentEnd, c != 0, c < offset { errors += 1 }
        let node = YAMLNode(.map(items))
        node.nodeEnd = commentEnd ?? offset
        return node
    }
    private func resolveBlockSeq(_ bs: YAMLToken) throws -> YAMLNode {
        atRoot = false
        var items: [YAMLNode] = []
        var offset = bs.offset, commentEnd: Int?
        for item in bs.items {
            let props = resolveProps(item.start, indicator: .seqItemInd, next: item.value, offset: offset, parentIndent: bs.indent, startOnNewline: true)
            if props.found == nil {
                if props.anchor != nil || props.tag != nil || item.value != nil { errors += 1 } else { commentEnd = props.end; continue }
            }
            let node = try item.value.map { try composeNode($0, props) } ?? composeEmptyNode(props.end, item.start, props)
            offset = node.nodeEnd
            items.append(node)
        }
        let node = YAMLNode(.seq(items))
        node.nodeEnd = commentEnd ?? offset
        return node
    }
    private func resolveFlowCollection(_ fc: YAMLToken) throws -> YAMLNode {
        let isMap = fc.open?.type == .flowMapStart
        atRoot = false
        var pairs: [(key: YAMLNode, value: YAMLNode?)] = [], items: [YAMLNode] = [], keys = Set<YAMLScalar>()
        var offset = fc.offset + (fc.open?.source.count ?? 0)
        func isBlock(_ t: YAMLToken?) -> Bool { t?.type == .blockMap || t?.type == .blockSeq }
        for (i, item) in fc.items.enumerated() {
            let key = item.key, sep = item.sep, value = item.value
            let props = resolveProps(item.start, flow: true, indicator: .explicitKeyInd, next: key ?? sep?.first, offset: offset, parentIndent: fc.indent, startOnNewline: false)
            if props.found == nil {
                if props.anchor == nil && props.tag == nil && sep == nil && value == nil {
                    if i == 0 && props.comma != nil { errors += 1 } else if i < fc.items.count - 1 { errors += 1 }
                    offset = props.end
                    continue
                }
                if !isMap && containsNewline(key) { errors += 1 }
            }
            if i == 0 { if props.comma != nil { errors += 1 } } else if props.comma == nil { errors += 1 }
            if !isMap && sep == nil && props.found == nil {
                let node = try value.map { try composeNode($0, props) } ?? composeEmptyNode(props.end, sep, props)
                items.append(node)
                offset = node.nodeEnd
                if isBlock(value) { errors += 1 }
            } else {
                let keyNode = try composeKey(key, item.start, props)
                if isBlock(key) { errors += 1 }
                let valueProps = resolveProps(sep ?? [], flow: true, indicator: .mapValueInd, next: value, offset: keyNode.nodeEnd, parentIndent: fc.indent, startOnNewline: false)
                if let found = valueProps.found {
                    if !isMap && props.found == nil {
                        for st in sep ?? [] { if st === found { break }; if st.type == .newline { errors += 1; break } }
                        if props.start < found.offset - 1024 { errors += 1 }
                    }
                } else if value != nil { errors += 1 }
                let valueNode = try value.map { try composeNode($0, valueProps) } ?? (valueProps.found != nil ? composeEmptyNode(valueProps.end, sep, valueProps) : nil)
                if valueNode != nil && isBlock(value) { errors += 1 }
                if isMap {
                    check(keyNode, among: &keys)
                    pairs.append((keyNode, valueNode))
                } else { items.append(YAMLNode(.map([(keyNode, valueNode)]))) }
                offset = valueNode?.nodeEnd ?? valueProps.end
            }
        }
        var rest = Array((fc.end ?? []).dropFirst())
        var cePos = offset
        if let ce = fc.end?.first, ce.source == [isMap ? unit("}") : unit("]")] { cePos = ce.offset + ce.source.count }
        else { errors += 1; if let ce = fc.end?.first, ce.source.count != 1 { rest.insert(ce, at: 0) } }
        let node = YAMLNode(isMap ? .map(pairs) : .seq(items))
        node.nodeEnd = resolveEnd(rest, cePos, true)
        return node
    }
}
