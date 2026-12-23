// Ported from `yaml` 2.9.1 (https://eemeli.org/yaml), `toJS`.
// Copyright Eemeli Aro <eemeli@gmail.com>, ISC licence: the notice is in YAMLReader.swift.

/// Makes JSON of composed values. A value and its aliases become the same object.
final class YAMLValues {
    final class Anchor { let node: YAMLNode; var aliasCount = 0, count = 1; var res: JSON?; init(_ node: YAMLNode) { self.node = node } }
    var anchors: [ExactString: Anchor] = [:]   // the last node with each name, in document order
    let maxAliasCount = 50
    /// Whether there is a value that JSON cannot hold. `null` stands for it, so that the rest is still checked.
    private(set) var isUnsupported = false
    private(set) var collectionKeys: [String] = []

    func value(_ node: YAMLNode?) throws -> JSON {
        guard let node else { return .null }
        if case .alias(let name) = node.kind {
            guard let value = try resolved(name).res else { isUnsupported = true; return .null }   // it contains itself
            return value
        }
        let data = node.anchor.map { name -> Anchor in let a = Anchor(node); anchors[ExactString(name)] = a; return a }
        let res: JSON
        switch node.kind {
        case .alias: res = .null
        case .scalar(let s):
            switch s {
            case .null: res = .null
            case .bool(let b): res = .bool(b)
            case .number(let n): res = .number(n)
            case .string(let s): res = .string(text(s))
            }
        case .seq(let items):
            var keys = Set<YAMLMapKey>()
            res = .array(JArray(try items.map { item in
                let made = try value(item)
                if node.object == "omap", !keys.insert(YAMLMapKey(target(of: item.pairKey))).inserted { throw YAMLUnreadable() }
                return made
            }))
        case .map(let pairs):
            let object = JObject()
            for (key, v) in pairs {
                if key.object == "merge" { try checkMerge(v); continue }
                let name = try name(of: key)
                if sameBytes(name, "__proto__") { isUnsupported = true }
                object[name] = try value(v)
            }
            res = .object(object)
        }
        data?.res = res
        return res
    }
    private func target(of node: YAMLNode) -> YAMLNode {
        if case .alias(let name) = node.kind { return anchors[ExactString(name)]?.node ?? node }
        return node
    }
    /// `Alias.resolve`: what the alias stands for, once it is counted.
    private func resolved(_ name: String) throws -> Anchor {
        guard let found = anchors[ExactString(name)] else { throw YAMLUnreadable() }   // an unresolved alias throws there too
        found.count += 1
        if found.aliasCount == 0 { found.aliasCount = aliasCount(found.node) }
        if found.count * found.aliasCount > maxAliasCount { throw YAMLUnreadable() }
        return found
    }
    /// `stringifyKey`: what a JavaScript object calls the key.
    private func name(of key: YAMLNode) throws -> String {
        switch try value(key) {
        case .null: return ""
        case .bool(let b): return b ? "true" : "false"
        case .number(let n): return scriptText(n)
        case .string(let s): return s
        case .array, .object:
            guard let units = try YAMLKeyText.text(of: key) else { isUnsupported = true; return "" }
            let name = text(units)
            collectionKeys.append(name)
            return name
        }
    }
    /// `addMergeToJSMap`: only mappings can be merged into another one.
    private func checkMerge(_ value: YAMLNode?) throws {
        func target(_ node: YAMLNode?) throws -> YAMLNode? { if case .alias(let name)? = node?.kind { return try resolved(name).node }; return node }
        func check(_ node: YAMLNode?) throws {
            guard let source = try target(node), case .map = source.kind else { throw YAMLUnreadable() }
            if source === node { _ = try self.value(source) }
        }
        guard let source = try target(value), case .seq(let items) = source.kind else { return try check(value) }
        for item in items { try check(item) }
    }
    /// The text; one with half a character, which an escape in quotes can write, does not fit in a Swift string.
    private func text(_ units: UTF16Text) -> String {
        if let text = try? string(units) { return text }
        isUnsupported = true
        return String(decoding: units, as: UTF16.self)
    }
    func aliasCount(_ node: YAMLNode?) -> Int {
        guard let node else { return 1 }
        switch node.kind {
        case .alias(let name): return anchors[ExactString(name)].map { $0.count * $0.aliasCount } ?? 0
        case .seq(let items): return items.map(aliasCount).max() ?? 0
        case .map(let pairs): return pairs.map { max(aliasCount($0.key), aliasCount($0.value)) }.max() ?? 0
        case .scalar: return 1
        }
    }
}

/// A key of an `!!omap`, which is a JavaScript `Map`: scalars are the same when their values are, `.nan` included, and
/// anything else only when it is the same object.
enum YAMLMapKey: Hashable {
    case scalar(YAMLScalar), nan, object(ObjectIdentifier)
    init(_ node: YAMLNode) {
        guard node.object == nil, case .scalar(let scalar) = node.kind else { self = .object(ObjectIdentifier(node)); return }
        if case .number(let number) = scalar, number.isNaN { self = .nan } else { self = .scalar(scalar) }
    }
}
extension YAMLNode {
    /// The key of an item of an `!!omap`: that of its pair, or the item itself.
    var pairKey: YAMLNode {
        guard case .map(let pairs) = kind else { return self }
        return pairs.first?.key ?? YAMLNode(.scalar(.null))
    }
}
