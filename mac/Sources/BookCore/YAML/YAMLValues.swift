// Ported from `yaml` 2.9.1 (https://eemeli.org/yaml), `toJS`.
// Copyright Eemeli Aro <eemeli@gmail.com>, ISC licence: the notice is in YAMLReader.swift.

/// Makes JSON of composed values. A value and its aliases become the same object.
final class YAMLValues {
    final class Anchor { let node: YAMLNode; var aliasCount = 0, count = 1; var res: JSON?; init(_ node: YAMLNode) { self.node = node } }
    struct TooManyAliases: Error {}
    var anchors: [ExactString: Anchor] = [:]   // the last node with each name, in document order
    let maxAliasCount = 50

    func value(_ node: YAMLNode?) throws -> JSON {
        guard let node else { return .null }
        let data = node.anchor.map { name -> Anchor in let a = Anchor(node); anchors[ExactString(name)] = a; return a }
        let res: JSON
        switch node.kind {
        case .alias(let name):
            guard let found = anchors[ExactString(name)] else { throw TooManyAliases() }   // an unresolved alias throws there too
            guard let value = found.res else { throw YAMLUnsupported() }   // it contains itself
            found.count += 1
            if found.aliasCount == 0 { found.aliasCount = aliasCount(found.node) }
            if found.count * found.aliasCount > maxAliasCount { throw TooManyAliases() }
            return value
        case .scalar(let s):
            switch s {
            case .null: res = .null
            case .bool(let b): res = .bool(b)
            case .number(let n): res = .number(n)
            case .string(let s): res = .string(try string(s))
            }
        case .seq(let items): res = .array(JArray(try items.map(value)))
        case .map(let pairs):
            let object = JObject()
            for (key, v) in pairs {
                let name: String
                switch try value(key) {
                case .null: name = ""
                case .bool(let b): name = b ? "true" : "false"
                case .number(let n): name = scriptText(n)
                case .string(let s): name = s
                default: throw YAMLUnsupported()
                }
                if sameBytes(name, "__proto__") { throw YAMLUnsupported() }
                object[name] = try value(v)
            }
            res = .object(object)
        }
        data?.res = res
        return res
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
