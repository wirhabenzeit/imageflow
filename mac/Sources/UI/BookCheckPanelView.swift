import ImageFlowPageChannel
import SwiftUI

/// The Book check's panel: one row per problem, with its places as pictures, and ‹ › through every place.
public struct BookCheckPanelView: View {
    public let state: BookCheckState
    public init(state: BookCheckState) { self.state = state }

    /// One line of the list. An opened row's places are lines of their own, so that hundreds of them are made as they are scrolled to.
    private enum Line: Identifiable {
        case head(BookCheckRow), strip(BookCheckRow), words(BookCheckRow), place(BookCheckRow, BookCheckRow.Item)
        var id: String {
            switch self {
            case .head(let row): "head " + row.key
            case .strip(let row): "strip " + row.key
            case .words(let row): "words " + row.key
            case .place(_, let item): "place " + item.key
            }
        }
    }

    private var lines: [Line] {
        state.visibleRows.flatMap { row -> [Line] in
            if state.opened.contains(row.key) {
                return [.head(row)] + (row.sentence.isEmpty ? [] : [.words(row)]) + (row.listsPlaces ? row.items.map { .place(row, $0) } : [])
            }
            return row.level != .info && !state.strip(of: row).shown.isEmpty ? [.head(row), .strip(row)] : [.head(row)]
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let text = state.emptyText {
                Text(text)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: state.visibleRows.isEmpty ? .infinity : nil)
                    .padding(.vertical, 12)
            }
            if !state.visibleRows.isEmpty {
                ScrollViewReader { scroller in
                    List(lines) { line in
                        view(line).listRowSeparator(separator(line))
                    }
                    .listStyle(.plain)
                    .onChange(of: state.current?.key) { _, key in reveal(key, scroller) }
                }
            }
        }
        .frame(minWidth: 320, minHeight: 240)
    }

    private func reveal(_ key: String?, _ scroller: ScrollViewProxy) {
        guard let key, let row = state.visibleRows.first(where: { $0.items.contains { $0.key == key } }) else { return }
        let line = state.opened.contains(row.key) ? (row.listsPlaces ? "place " + key : "head " + row.key) : "strip " + row.key
        scroller.scrollTo(line)
    }

    private func separator(_ line: Line) -> Visibility {
        if case .head = line { return .visible }
        return .hidden
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(state.heading).font(.headline).lineLimit(1)
            if state.scope != nil {
                Button("Show All") { state.showAll() }.buttonStyle(.borderless)
            }
            if state.checking { ProgressView().controlSize(.small).help("Checking…") }
            Spacer(minLength: 0)
            if !state.stops.isEmpty {
                Button { state.step(forward: false) } label: { Image(systemName: "chevron.left") }
                    .disabled(!state.canStepBack)
                    .help("Previous finding")
                    .accessibilityLabel("Previous finding")
                Text(state.positionText)
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                Button { state.step(forward: true) } label: { Image(systemName: "chevron.right") }
                    .disabled(!state.canStepForward)
                    .help("Next finding")
                    .accessibilityLabel("Next finding")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder private func view(_ line: Line) -> some View {
        switch line {
        case .head(let row): head(row)
        case .strip(let row): strip(row)
        case .words(let row):
            Text(row.sentence)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 24)
                .textSelection(.enabled)
        case .place(let row, let item): place(row, item)
        }
    }

    private func head(_ row: BookCheckRow) -> some View {
        let shown = state.opened.contains(row.key)
        let count = row.level != .info && row.items.count > 1 ? row.items.count : 0
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button { state.toggle(row.key) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    icon(row.level)
                    Text(row.title)
                        .font(row.level == .info ? .body : .body.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                    if count > 0 { Text("\(count)").font(.callout).monospacedDigit().foregroundStyle(.secondary) }
                    Spacer(minLength: 0)
                    if row.opens {
                        Image(systemName: shown ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!row.opens)
            .accessibilityLabel(row.level == .info ? row.title : "\(row.level == .error ? "Error" : "Warning"): \(row.title)" + (count > 0 ? ", \(count)" : ""))
            .accessibilityAddTraits(shown ? .isSelected : [])
            if row.canBeLocated, state.canLocate {
                Button("Locate Folder…") { state.onLocateFolder() }.controlSize(.small)
            }
        }
        .padding(.vertical, 2)
        .contextMenu { menu(row.items) }
    }

    @ViewBuilder private func icon(_ level: BookCheckRow.Level) -> some View {
        switch level {
        case .error: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .info: Image(systemName: "info.circle").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func menu(_ items: [BookCheckRow.Item]) -> some View {
        if let first = items.first(where: { $0.target != nil }) {
            Button(first.cover == true ? "Go to Cover" : "Go to Spread") { state.visit(first) }
        }
        Button("Copy Message") { state.copy(items) }
    }

    private func strip(_ row: BookCheckRow) -> some View {
        let strip = state.strip(of: row)
        return HStack(alignment: .top, spacing: 6) {
            ForEach(strip.shown, id: \.key) { item in
                let current = state.current?.key == item.key
                Button { state.visit(item) } label: {
                    VStack(spacing: 2) {
                        picture(item)
                        Text(state.pages(of: item) ?? "")
                            .font(.caption2).monospacedDigit().foregroundStyle(current ? Color.accentColor : .secondary)
                            .lineLimit(1)
                    }
                    .padding(2)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(current ? Color.accentColor : .clear, lineWidth: 2))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help([item.source?.name, state.pageText(of: item)].compactMap { $0 }.joined(separator: ", "))
                .accessibilityLabel([item.source?.name, state.pageText(of: item)].compactMap { $0 }.joined(separator: ", "))
                .contextMenu { menu([item]) }
            }
            if strip.rest > 0 {
                Button("+\(strip.rest)") { state.toggle(row.key) }
                    .buttonStyle(.borderless)
                    .frame(height: Self.pictureSize.height)
                    .accessibilityLabel("Show all \(row.items.count)")
            }
        }
        .padding(.leading, 22)
    }

    private static let pictureSize = CGSize(width: 40, height: 30)

    private func picture(_ item: BookCheckRow.Item) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3).fill(.quaternary)
            if let source = item.source, source.kind == "photo", let image = state.thumbnails[source.id] {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: glyph(item)).foregroundStyle(.secondary)
            }
        }
        .frame(width: Self.pictureSize.width, height: Self.pictureSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .task(id: item.source?.id) {
            if let source = item.source, source.kind == "photo" { state.onNeedsThumbnail(source.id) }
        }
    }

    private func glyph(_ item: BookCheckRow.Item) -> String {
        switch item.source?.kind {
        case "text": "textformat"
        case "photo": "photo"
        case "file": "doc"
        default: item.file != nil ? "chevron.left.forwardslash.chevron.right" : "book.pages"
        }
    }

    private func place(_ row: BookCheckRow, _ item: BookCheckRow.Item) -> some View {
        let current = state.current?.key == item.key && row.level != .info
        let name = state.name(of: item), note = state.note(of: item), page = item.source == nil ? nil : state.pageText(of: item)
        return Button { state.visit(item) } label: {
            HStack(spacing: 8) {
                picture(item)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).lineLimit(2)
                    if let note {
                        Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if let page { Text(page).font(.callout).monospacedDigit().foregroundStyle(.secondary) }
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 5).fill(current ? Color.accentColor.opacity(0.18) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, 18)
        .accessibilityLabel([name, page, note].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(current ? .isSelected : [])
        .contextMenu { menu([item]) }
    }
}
