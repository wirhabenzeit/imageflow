import SwiftUI

/// A photo of the book that a box can show.
public struct PhotoChoice: Identifiable, Equatable, Sendable {
    public let id: String, title: String
    /// Its picture can be had.
    public let isEnabled: Bool
    public init(id: String, title: String, isEnabled: Bool) { (self.id, self.title, self.isEnabled) = (id, title, isEnabled) }

    static func matching(_ words: String, in choices: [PhotoChoice]) -> [PhotoChoice] {
        let words = words.split(whereSeparator: \.isWhitespace)
        return choices.filter { choice in words.allSatisfy { choice.title.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
    }
    /// The one that an arrow key leads to from this one, in rows of `columns`; those that cannot be chosen are passed over.
    static func next(_ key: KeyEquivalent, from current: String?, in choices: [PhotoChoice], columns: Int) -> String? {
        guard let current, let at = choices.firstIndex(where: { $0.id == current }) else { return choices.first(where: \.isEnabled)?.id }
        let step = switch key { case .leftArrow: -1; case .rightArrow: 1; case .upArrow: -columns; case .downArrow: columns; default: 0 }
        var next = at + step
        while step != 0, choices.indices.contains(next) {
            if choices[next].isEnabled { return choices[next].id }
            next += step
        }
        return current
    }
}

/// The photos of the book with their pictures, to choose one from. A click takes it, as Return does with the one that is marked.
struct PhotoPicker: View {
    let title: String, choices: [PhotoChoice]
    let thumbnailPath: (String) -> String?, choose: (String) -> Void
    @State private var search = ""
    @State private var marked: String?
    @FocusState private var isSearching: Bool
    private static let columns = 4

    var body: some View {
        let shown = PhotoChoice.matching(search, in: choices), current = shown.first { $0.id == marked }?.id
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(title, text: $search).textFieldStyle(.plain).focused($isSearching)
                    .onSubmit { if let one = shown.first(where: { $0.id == current && $0.isEnabled }) ?? shown.first(where: \.isEnabled) { choose(one.id) } }
            }
            .padding(10)
            Divider()
            if shown.isEmpty { Text("No matching photos").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) } else {
                ScrollViewReader { reader in
                    ScrollView(.vertical) {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(84), spacing: 8), count: Self.columns), spacing: 10) {
                            ForEach(shown) { choice in
                                Button { choose(choice.id) } label: { PhotoCell(choice: choice, path: thumbnailPath(choice.id), isMarked: choice.id == current) }
                                    .buttonStyle(.plain).disabled(!choice.isEnabled).id(choice.id)
                                    .help(choice.isEnabled ? choice.title : choice.title + " (missing)").accessibilityLabel(choice.title)
                            }
                        }
                        .padding(12)
                    }
                    .onChange(of: current) { if let current { reader.scrollTo(current) } }
                }
            }
        }
        .frame(width: 384, height: 340)
        .onAppear { isSearching = true }
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in
            // Left and right move in what is typed, until a photo is marked.
            if current == nil, !search.isEmpty, press.key == .leftArrow || press.key == .rightArrow { return .ignored }
            marked = PhotoChoice.next(press.key, from: current, in: shown, columns: Self.columns)
            return .handled
        }
    }
}

private struct PhotoCell: View {
    let choice: PhotoChoice, path: String?, isMarked: Bool
    @State private var image: CGImage?

    var body: some View {
        VStack(spacing: 3) {
            PanelThumbnail(image: image, symbol: choice.isEnabled ? "photo" : "exclamationmark.triangle", isWarning: !choice.isEnabled, size: CGSize(width: 84, height: 63))
                .overlay { if isMarked { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 3) } }
            Text(choice.title).font(.caption).lineLimit(1).truncationMode(.tail).foregroundStyle(choice.isEnabled ? .primary : .secondary)
        }
        .frame(width: 84)
        .contentShape(.rect)
        .task(id: path) {
            guard let path else { return image = nil }
            image = await Task.detached { ThumbnailLoader.load(contentsOfFile: path) }.value
        }
    }
}
