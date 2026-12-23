// Ported from `yaml` 2.9.1 (https://eemeli.org/yaml), parse/cst.js.
// Copyright Eemeli Aro <eemeli@gmail.com>, ISC licence: the notice is in YAMLReader.swift.

/// `parse/cst.d.ts`: a lexeme, or a collection of them.
final class YAMLToken {
    enum Kind {
        case byteOrderMark, docMode, flowErrorEnd, scalar, docStart, docEnd, newline, seqItemInd, explicitKeyInd, mapValueInd
        case flowMapStart, flowMapEnd, flowSeqStart, flowSeqEnd, comma, space, comment, alias, anchor, tag, singleQuoted, doubleQuoted, blockScalarHeader
        case error, directive, document, blockScalar, blockMap, blockSeq, flowCollection
        static func of(_ s: UTF16Text) -> Kind? {
            if s.isEmpty { return .newline }
            if s.count == 1 {
                switch s[0] {
                case YAMLLexer.byteOrderMark: return .byteOrderMark
                case 0x02: return .docMode
                case 0x18: return .flowErrorEnd
                case 0x1F: return .scalar
                case lineFeed: return .newline
                case unit("-"): return .seqItemInd
                case unit("?"): return .explicitKeyInd
                case unit(":"): return .mapValueInd
                case unit("{"): return .flowMapStart
                case unit("}"): return .flowMapEnd
                case unit("["): return .flowSeqStart
                case unit("]"): return .flowSeqEnd
                case unit(","): return .comma
                default: break
                }
            }
            if s == [carriageReturn, lineFeed] { return .newline }
            if s == units("---") { return .docStart }
            if s == units("...") { return .docEnd }
            switch s[0] {
            case unit(" "), tab: return .space
            case unit("#"): return .comment
            case unit("*"): return .alias
            case unit("&"): return .anchor
            case unit("!"): return .tag
            case unit("'"): return .singleQuoted
            case unit("\""): return .doubleQuoted
            case unit("|"), unit(">"): return .blockScalarHeader
            case unit("%"): return .directive
            default: return nil
            }
        }
    }
    /// One entry of a collection, with what stands before its key and its value.
    final class Item {
        var start: [YAMLToken], key: YAMLToken?, sep: [YAMLToken]?, value: YAMLToken?, explicitKey = false
        init(start: [YAMLToken] = [], key: YAMLToken? = nil, sep: [YAMLToken]? = nil, value: YAMLToken? = nil, explicitKey: Bool = false) {
            self.start = start; self.key = key; self.sep = sep; self.value = value; self.explicitKey = explicitKey
        }
    }

    let type: Kind
    let offset: Int
    var indent: Int
    var source: UTF16Text
    var end: [YAMLToken]?
    /// Of a block scalar: its header and what follows that on the line.
    var props: [YAMLToken] = []
    /// Of a collection.
    var items: [Item] = []
    /// Of a flow collection: its `{` or `[`.
    var open: YAMLToken?
    /// Of a document: what stands before its value.
    var start: [YAMLToken] = []
    var value: YAMLToken?

    init(_ type: Kind, _ offset: Int, _ indent: Int, _ source: UTF16Text = []) { self.type = type; self.offset = offset; self.indent = indent; self.source = source }
    var isFlow: Bool { [.alias, .scalar, .singleQuoted, .doubleQuoted, .flowCollection].contains(type) }
    /// A block collection has one item at least.
    var lastItem: Item {
        if let last = items.last { return last }
        let item = Item()
        items.append(item)
        return item
    }
}

func includes(_ list: [YAMLToken], _ type: YAMLToken.Kind) -> Bool { list.contains { $0.type == type } }
func nonEmptyIndex(_ list: [YAMLToken]) -> Int { list.firstIndex { ![.space, .comment, .newline].contains($0.type) } ?? -1 }
