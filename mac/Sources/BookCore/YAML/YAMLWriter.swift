// Ported from `yaml` 2.9.1 (https://eemeli.org/yaml), stringify/*.js.
// Copyright Eemeli Aro <eemeli@gmail.com>, ISC licence: the notice is in YAMLReader.swift.

/// Where in the text a value is written.
struct YAMLContext { var indent: UTF16Text = [], implicitKey = false, inFlow = false, indentAtStart: Int? }

/// `stringify(value)` with its default options for plain data: block collections, 80 columns, plain strings where they can
/// be plain, and an anchor and aliases for an object that occurs more than once, which happens only where the source had
/// an alias. What `stringify(value)` never reaches is left out: comments, tags, flow collections and options.
enum YAMLWriter {
    static func text(for value: JSON) -> String {
        var writer = Writer()
        writer.findRepeated(value)
        var context = YAMLContext()
        return String(decoding: writer.node(value, &context) + [lineFeed], as: UTF16.self)
    }
}

private struct Writer {
    var seen = Set<ObjectIdentifier>(), anchors: [ObjectIdentifier: UTF16Text] = [:], written = Set<ObjectIdentifier>()

    static func identity(_ v: JSON) -> ObjectIdentifier? {
        switch v { case .object(let o): return ObjectIdentifier(o); case .array(let a): return ObjectIdentifier(a); default: return nil }
    }
    /// `createNode` with `aliasDuplicateObjects`: the second time an object is met it gets the next anchor.
    mutating func findRepeated(_ v: JSON) {
        guard let id = Writer.identity(v) else { return }
        if !seen.insert(id).inserted { if anchors[id] == nil { anchors[id] = units("a\(anchors.count + 1)") }; return }
        if let o = v.object { for item in o.allValues { findRepeated(item) } }
        if let a = v.array { for item in a.items { findRepeated(item) } }
    }
    /// `stringify(item, ctx)`. Like the original it leaves the width of an anchor in the caller's context.
    mutating func node(_ v: JSON, _ ctx: inout YAMLContext) -> UTF16Text {
        var props: UTF16Text = []
        if let id = Writer.identity(v), let anchor = anchors[id] {
            if written.contains(id) { return [unit("*")] + anchor }
            written.insert(id)
            props = [unit("&")] + anchor
            ctx.indentAtStart = (ctx.indentAtStart ?? 0) + props.count + 1
        }
        let str: UTF16Text
        switch v {
        case .null: str = units("null")
        case .bool(let b): str = units(b ? "true" : "false")
        case .number(let n): str = units(n == 0 && n.sign == .minus ? "-0" : n.isNaN ? ".nan" : n.isInfinite ? (n < 0 ? "-.inf" : ".inf") : JSONText.number(n))
        case .string(let s): str = YAMLStringWriter.stringify(units(s), ctx)
        case .object(let o): str = o.isEmpty ? units("{}") : collection(o.entries.map { ($0.key, $0.value) }, ctx)
        case .array(let a): str = a.items.isEmpty ? units("[]") : collection(a.items.map { (nil, $0) }, ctx)
        }
        if props.isEmpty { return str }
        return str.first == unit("{") || str.first == unit("[") ? props + [space] + str : props + [lineFeed] + ctx.indent + str
    }
    mutating func collection(_ items: [(String?, JSON)], _ ctx: YAMLContext) -> UTF16Text {
        let isMap = items.first?.0 != nil
        var itemCtx = ctx
        if !isMap { itemCtx.indent += [space, space] }
        var lines: [UTF16Text] = []
        for (key, value) in items { lines.append(key.map { pair($0, value, itemCtx) } ?? [unit("-"), space] + node(value, &itemCtx)) }
        var str = lines[0]
        for line in lines.dropFirst() {
            str.append(lineFeed)
            if !line.isEmpty { str += ctx.indent; str += line }
        }
        return str
    }
    mutating func pair(_ key: String, _ value: JSON, _ outer: YAMLContext) -> UTF16Text {
        var ctx = outer
        ctx.implicitKey = true
        ctx.indent += [space, space]
        var str = YAMLStringWriter.stringify(units(key), ctx)
        let explicitKey = str.count > 1024
        str = explicitKey ? [unit("?"), space] + str + [lineFeed] + outer.indent + [unit(":")] : str + [unit(":")]
        ctx.implicitKey = false
        let id = Writer.identity(value)
        if !explicitKey && id == nil { ctx.indentAtStart = str.count + 1 }
        let isAlias = id.map { anchors[$0] != nil && written.contains($0) } ?? false
        let valueStr = node(value, &ctx)
        var ws: UTF16Text = [space]
        if !explicitKey && id != nil && !isAlias {
            let nl0 = valueStr.firstIndex(of: lineFeed)
            let empty = value.object?.isEmpty ?? value.array?.items.isEmpty ?? true
            if nl0 != nil || !empty {
                var hasPropsLine = false
                if let nl0, valueStr.first == unit("&") { hasPropsLine = valueStr.firstIndex(of: space).map { nl0 < $0 } ?? true }
                if !hasPropsLine { ws = [lineFeed] + ctx.indent }
            }
        } else if valueStr.isEmpty || valueStr.first == lineFeed { ws = [] }
        return str + ws + valueStr
    }
}
