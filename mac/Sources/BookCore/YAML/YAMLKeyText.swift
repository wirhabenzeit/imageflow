// Ported from `yaml` 2.9.1 (https://eemeli.org/yaml), nodes/addPairToJSMap.js, stringify/stringifyCollection.js and stringifyPair.js.
// Copyright Eemeli Aro <eemeli@gmail.com>, ISC licence: the notice is in YAMLReader.swift.

/// What a JavaScript object calls a key that is a collection: its YAML in flow style, so `{ date }` for the key in `{{date}}`.
enum YAMLKeyText {
    /// nil where the name would show a comment, a blank line, a tag or a number in an unusual form, which are not ported.
    static func text(of key: YAMLNode) throws -> UTF16Text? {
        if case .alias(let name) = key.kind { return [unit("*")] + (try checked(name)) }
        if key.hasExtras { return nil }
        do { return try body(key, YAMLContext(inFlow: true)) } catch is YAMLUnsupported { return nil }
    }
    /// `stringify(item, ctx)`. Like the original it leaves the width of an anchor in the caller's context.
    private static func node(_ node: YAMLNode, _ ctx: inout YAMLContext) throws -> UTF16Text {
        if case .alias(let name) = node.kind { return [unit("*")] + (try checked(name)) + (ctx.implicitKey ? [space] : []) }
        guard let name = node.anchor, !name.isEmpty else { return try body(node, ctx) }
        let anchor = try checked(name)
        ctx.indentAtStart = (ctx.indentAtStart ?? 0) + anchor.count + 2
        return [unit("&")] + anchor + [space] + (try body(node, ctx))
    }
    /// `anchorIsValid`, which an alias is asked too.
    private static func checked(_ anchor: String) throws -> UTF16Text {
        let name = units(anchor)
        if name.contains(where: { $0 <= 0x19 || jsSpaces.contains(UInt32($0)) || YAMLLexer.isFlowIndicator($0) }) { throw YAMLUnreadable() }
        return name
    }
    private static func body(_ node: YAMLNode, _ ctx: YAMLContext) throws -> UTF16Text {
        var itemCtx = ctx
        switch node.kind {
        case .alias: return []
        case .scalar(let scalar): return try text(of: scalar, node, ctx)
        case .seq(let items):
            itemCtx.indent += units("    ")
            var lines: [UTF16Text] = []
            for item in items { lines.append(try self.node(item, &itemCtx)) }
            return collection(lines, open: "[", close: "]", ctx.indent)
        case .map(let pairs):
            itemCtx.indent += units("  ")
            let hasNoValues = pairs.allSatisfy { $0.value == nil }
            return collection(try pairs.map { try pair($0.key, $0.value, hasNoValues: hasNoValues, itemCtx) }, open: "{", close: "}", ctx.indent)
        }
    }
    /// `stringifyFlowCollection`
    private static func collection(_ items: [UTF16Text], open: Unicode.Scalar, close: Unicode.Scalar, _ indent: UTF16Text) -> UTF16Text {
        guard let last = items.last else { return [unit(open), unit(close)] }
        let lines = items.dropLast().map { $0 + [unit(",")] } + [last]
        let width = lines.reduce(2) { $0 + $1.count + 2 }
        if width <= YAMLFold.lineWidth && !lines.contains(where: { $0.contains(lineFeed) }) {
            var line: UTF16Text = [unit(open)]
            for item in lines { line.append(space); line += item }
            return line + [space, unit(close)]
        }
        let start: UTF16Text = [lineFeed, space, space] + indent
        var text: UTF16Text = [unit(open)]
        for item in lines { text += start; text += item }
        text.append(lineFeed)
        text += indent
        text.append(unit(close))
        return text
    }
    /// `stringifyPair`
    private static func pair(_ key: YAMLNode, _ value: YAMLNode?, hasNoValues: Bool, _ outer: YAMLContext) throws -> UTF16Text {
        let isExplicit: Bool
        if case .scalar = key.kind { isExplicit = key.style == .block } else { isExplicit = true }
        var ctx = outer
        ctx.implicitKey = !isExplicit && !hasNoValues
        ctx.indent += [space, space]
        let name = try node(key, &ctx)
        guard let value else { return name.isEmpty ? [unit("?")] : isExplicit ? units("? ") + name : name }
        var start = name
        if isExplicit { start = units("? ") + name; start.append(lineFeed); start += outer.indent }
        start.append(unit(":"))
        ctx.implicitKey = false
        var isCollection = false
        switch value.kind {
        case .scalar: if !isExplicit { ctx.indentAtStart = start.count + 1 }
        case .map, .seq: isCollection = true
        case .alias: break
        }
        let text = try node(value, &ctx)
        if isCollection && !isExplicit, let lineEnd = text.firstIndex(of: lineFeed) {
            let hasAnchorLine = text.first == unit("&") && (text.firstIndex(of: space).map { lineEnd < $0 } ?? true)
            if hasAnchorLine { start.append(space) } else { start.append(lineFeed); start += ctx.indent }
        } else if !text.isEmpty && text.first != lineFeed { start.append(space) }
        return start + text
    }
    private static func text(of scalar: YAMLScalar, _ node: YAMLNode, _ ctx: YAMLContext) throws -> UTF16Text {
        switch scalar {
        case .null, .bool: return node.source
        case .string(let value): return YAMLStringWriter.stringify(value, ctx, style: node.style)
        case .number(let number):
            if number.isNaN { return units(".nan") }
            if number.isInfinite { return units(number < 0 ? "-.inf" : ".inf") }
            if YAMLCore.isHex(node.source) || YAMLCore.isOct(node.source) {
                guard let whole = Int(exactly: number), whole < 1 << 53 else { throw YAMLUnsupported() }
                return YAMLCore.isHex(node.source) ? units("0x" + String(whole, radix: 16)) : units("0o" + String(whole, radix: 8))
            }
            if node.source.contains(unit("e")) || node.source.contains(unit("E")) { throw YAMLUnsupported() }
            var text = units(number == 0 && number.sign == .minus ? "-0" : JSONText.number(number))
            // `minFractionDigits`: zeros at the end stay.
            guard let point = node.source.firstIndex(of: unit(".")), node.source.last == unit("0"), !text.contains(unit("e")) else { return text }
            if !text.contains(unit(".")) { text.append(unit(".")) }
            let digits = text.count - 1 - (text.firstIndex(of: unit(".")) ?? 0), wanted = node.source.count - point - 1
            return text + Array(repeating: unit("0"), count: max(0, wanted - digits))
        }
    }
}
