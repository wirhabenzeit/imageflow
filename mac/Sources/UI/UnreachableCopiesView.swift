import SwiftUI

/// The originals that Copy into Book cannot read now, by where they are, in the words of its sheet.
public struct UnreachableCopies: Equatable, Sendable {
    public enum Place: Hashable, Sendable { case library(String), folder(String) }
    public struct Original: Equatable, Sendable {
        public let name: String, place: Place
        public init(name: String, place: Place) { (self.name, self.place) = (name, place) }
    }
    public struct Group: Equatable, Sendable, Identifiable {
        public let place: Place, names: [String]
        public var id: Place { place }
        public var title: String { switch place { case .library(let name), .folder(let name): name } }
        var symbol: String { switch place { case .library: "photo.on.rectangle"; case .folder: "folder" } }
        /// A handful of the names, and how many more there are.
        public var examples: String {
            let shown = names.count > 5 ? 4 : names.count, more = names.count - shown
            return names.prefix(shown).joined(separator: ", ") + (more > 0 ? " and \(more.formatted()) more" : "")
        }
    }
    public let count: Int, others: Int
    /// The place with the most of them first.
    public let groups: [Group]

    /// `others`: how many of what is to be copied can be read.
    public init(_ originals: [Original], others: Int) {
        (count, self.others) = (originals.count, others)
        groups = Dictionary(grouping: originals, by: \.place).map { Group(place: $0.key, names: $0.value.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }) }
            .sorted { ($1.names.count, $0.title) < ($0.names.count, $1.title) }
    }

    public var title: String {
        if others == 0 { return count == 1 ? "The original cannot be read right now" : "None of the \(count.formatted()) originals can be read right now" }
        return "\(count.formatted()) of \((count + others).formatted()) originals cannot be read right now"
    }
    public var detail: String { "Nothing was copied. " + (count == 1 ? "It stays where it is and keeps its" : "They stay where they are and keep their") + " place in the book." }
    var hasFolder: Bool { groups.contains { if case .folder = $0.place { true } else { false } } }
    /// All of them, for the pasteboard.
    public var list: String { groups.map { ([$0.title] + $0.names.map { "\t" + $0 }).joined(separator: "\n") }.joined(separator: "\n\n") }
}

@MainActor @Observable
public final class UnreachableCopiesState {
    public enum Answer: Sendable { case locateFolder, copyOthers, cancel }
    public let originals: UnreachableCopies
    @ObservationIgnored public var onAnswer: ((Answer) -> Void)?
    @ObservationIgnored public var onCopyList: ((String) -> Void)?
    public init(_ originals: UnreachableCopies) { self.originals = originals }

    static let copyList = "Copy List", locateFolder = "Locate Folder…", cancel = "Cancel"
    var copyOthers: String { "Copy the Other \(originals.others == 1 ? "One" : originals.others.formatted())…" }

    // What a check reads and presses.
    public var texts: [String] { [originals.title, originals.detail] + originals.groups.flatMap { [$0.title, $0.examples] } }
    public var buttonTitles: [String] { [Self.copyList, Self.cancel] + (originals.hasFolder ? [Self.locateFolder] : []) + (originals.others > 0 ? [copyOthers] : []) }
    public func press(title: String) -> Bool {
        guard buttonTitles.contains(title) else { return false }
        switch title {
        case Self.copyList: onCopyList?(originals.list)
        case Self.locateFolder: onAnswer?(.locateFolder)
        case Self.cancel: onAnswer?(.cancel)
        default: onAnswer?(.copyOthers)
        }
        return true
    }
}

/// Instead of the question before Copy into Book, while some of the originals cannot be read.
public struct UnreachableCopiesView: View {
    let state: UnreachableCopiesState
    public init(state: UnreachableCopiesState) { self.state = state }

    public var body: some View {
        let originals = state.originals
        VStack(alignment: .leading, spacing: 12) {
            Text(originals.title).font(.headline)
            Text(originals.detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(originals.groups) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Label(group.title, systemImage: group.symbol).lineLimit(1).truncationMode(.middle).help(group.title)
                                Spacer(minLength: 8)
                                Text(group.names.count.formatted()).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(.subheadline.weight(.medium))
                            Text(group.examples).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 260)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
            HStack(spacing: 8) {
                button(UnreachableCopiesState.copyList).help("Copies the names of all of them, to paste elsewhere.")
                Spacer(minLength: 0)
                button(UnreachableCopiesState.cancel).keyboardShortcut(.cancelAction)
                if originals.others > 0 { button(state.copyOthers) }
                if originals.hasFolder { button(UnreachableCopiesState.locateFolder).keyboardShortcut(.defaultAction) }
            }
        }
        .padding(20)
        .frame(width: 500, alignment: .leading)
    }
    private func button(_ title: String) -> some View { Button(title) { _ = state.press(title: title) } }
}
