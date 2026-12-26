import Foundation
import SwiftUI

/// A Markdown text in blocks, as `MarkdownPreviewView` shows it. It is the system's reading of Markdown: how a text falls on the pages is shown by the book's window.
public struct MarkdownPreview: Equatable, Sendable {
    public struct Block: Equatable, Identifiable, Sendable {
        public enum Kind: Equatable, Sendable {
            case heading(Int), paragraph, code, rule
            /// The words of a row of a table.
            case row(isHeader: Bool)
        }
        public let id: Int, kind: Kind
        /// "•" or "1." for the first block of an item of a list.
        public let marker: String?
        /// How many lists and how many quotes it is in.
        public let lists: Int, quotes: Int
        public fileprivate(set) var cells: [AttributedString]
        public var text: AttributedString { cells.first ?? AttributedString() }
    }
    public private(set) var blocks: [Block] = []

    public init(_ markdown: String) {
        guard let text = try? AttributedString(markdown: markdown, options: .init(allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)) else {
            blocks = [Block(id: 0, kind: .paragraph, marker: nil, lists: 0, quotes: 0, cells: [AttributedString(markdown)])]
            return
        }
        var last: (block: Int, cell: Int?)?, items: Set<Int> = []
        for run in text.runs {
            let intents = run.presentationIntent?.components ?? []
            var kind = Block.Kind.paragraph, marker: String?, cell: Int?, identity = intents.first?.identity ?? -1
            for intent in intents {
                switch intent.kind {
                case .header(let level): kind = .heading(level)
                case .codeBlock: kind = .code
                case .thematicBreak: kind = .rule
                case .tableCell(let column): cell = column
                case .tableHeaderRow: (kind, identity) = (.row(isHeader: true), intent.identity)
                case .tableRow: (kind, identity) = (.row(isHeader: false), intent.identity)
                default: break
                }
            }
            // The innermost item, whose list comes right after it.
            if let at = intents.firstIndex(where: { if case .listItem = $0.kind { return true }; return false }), case .listItem(let ordinal) = intents[at].kind, items.insert(intents[at].identity).inserted {
                marker = intents.dropFirst(at + 1).first?.kind == .orderedList ? "\(ordinal)." : "•"
            }
            var words = AttributedString(text[run.range])
            words.presentationIntent = nil
            if kind == .code, words.characters.last == "\n" { words.characters.removeLast() }
            if let known = last, known.block == identity, let at = blocks.indices.last {
                if known.cell == cell { blocks[at].cells[blocks[at].cells.count - 1] += words } else { blocks[at].cells.append(words) }
            } else {
                blocks.append(Block(id: blocks.count, kind: kind, marker: marker, lists: intents.filter { $0.kind == .orderedList || $0.kind == .unorderedList }.count,
                                    quotes: intents.filter { $0.kind == .blockQuote }.count, cells: [words]))
            }
            last = (identity, cell)
        }
    }
}

extension MarkdownPreview {
    /// Without what comes after so many blocks.
    func beginning(_ count: Int) -> MarkdownPreview {
        var start = self
        start.blocks = Array(blocks.prefix(count))
        return start
    }
}

struct MarkdownPreviewView: View {
    let preview: MarkdownPreview
    /// In a side panel, where it is no more than the look of the text and cannot be selected.
    var isSmall = false

    var body: some View {
        LazyVStack(alignment: .leading, spacing: isSmall ? 6 : 10) {
            ForEach(preview.blocks) { block in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let marker = block.marker { Text(marker).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 16, alignment: .trailing) }
                    else if block.lists > 0 { Color.clear.frame(width: 16, height: 1) }
                    content(block).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, CGFloat(max(0, block.lists - 1)) * 22 + CGFloat(block.quotes) * 14)
                .overlay(alignment: .leading) { if block.quotes > 0 { Capsule().fill(.tertiary).frame(width: 3) } }
            }
        }
        .modifier(Selectable(isOn: !isSmall))
    }
    private struct Selectable: ViewModifier {
        let isOn: Bool
        func body(content: Content) -> some View { if isOn { content.textSelection(.enabled) } else { content } }
    }
    private func heading(_ level: Int) -> Font { isSmall ? (level == 1 ? .headline : .subheadline) : level == 1 ? .title : level == 2 ? .title2 : .title3 }
    @ViewBuilder private func content(_ block: MarkdownPreview.Block) -> some View {
        switch block.kind {
        case .heading(let level):
            Text(block.text).font(heading(level).weight(.semibold)).padding(.top, level < 3 ? 6 : 2).accessibilityAddTraits(.isHeader)
        case .paragraph: Text(block.text).lineSpacing(3)
        case .code: Text(block.text).font(.callout.monospaced()).padding(8).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
        case .rule: Divider()
        case .row(let isHeader):
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                ForEach(block.cells.indices, id: \.self) { Text(block.cells[$0]).fontWeight(isHeader ? .semibold : nil).frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
    }
}
