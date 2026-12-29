import Observation
import SwiftUI

/// Which quick actions may run on the currently selected spread.
public struct SidebarActionAvailability: Equatable, Sendable {
    public var add: Bool
    public var duplicate: Bool
    public var delete: Bool
    public var up: Bool
    public var down: Bool
    public var start: Bool
    public var end: Bool

    public static let none = SidebarActionAvailability(add: false, duplicate: false, delete: false, up: false, down: false, start: false, end: false)

    public init(add: Bool, duplicate: Bool, delete: Bool, up: Bool, down: Bool, start: Bool, end: Bool) {
        (self.add, self.duplicate, self.delete, self.up, self.down, self.start, self.end) = (add, duplicate, delete, up, down, start, end)
    }
}

/// What stands above the sheets in the sidebar.
@MainActor @Observable
public final class SidebarHeaderModel {
    public var title = ""
    /// The name of the book's file, without its extension.
    public var fileName = ""
    /// Whether the title can be changed now.
    public var canRename = false
    /// What is being typed for the title; nil while nobody does.
    public var draft: String?
    public var counts = ""
    /// The sidebar is a rail, of thumbnails alone.
    public var isCompact = false
    /// What the selected sheet allows.
    public var actions = SidebarActionAvailability.none
    /// The book is open for reading only, whatever a sheet would allow.
    public var isReadOnly = false
    @ObservationIgnored public var perform: (Action) -> Void = { _ in }
    @ObservationIgnored public var rename: (String) -> Void = { _ in }

    public init() {}

    var shownTitle: String { BookTitle.shown(title, file: fileName) }
    /// A title that was never set apart from the name the Finder gave the file can be made the same again.
    public var offersFileName: Bool { draft != nil && !fileName.isEmpty && fileName != title.trimmingCharacters(in: .whitespacesAndNewlines) }
    public func beginRenaming() { if canRename, draft == nil { draft = shownTitle } }
    /// An emptied title keeps the book's name, and so does one that came while the book cannot be edited.
    public func finishRenaming(_ title: String? = nil) {
        guard let draft else { return }
        self.draft = nil
        let next = String((title ?? draft).trimmingCharacters(in: .whitespacesAndNewlines).prefix(BookTitle.longest))
        if canRename, !next.isEmpty, next != self.title { rename(next) }
    }

    public enum Action: CaseIterable, Sendable {
        case add, duplicate, up, down, delete
        public var label: String {
            switch self { case .add: "New Spread"; case .duplicate: "Duplicate Spread"; case .up: "Move Spread Up"; case .down: "Move Spread Down"; case .delete: "Delete Spread" }
        }
        public var symbol: String {
            switch self { case .add: "plus"; case .duplicate: "plus.square.on.square"; case .up: "chevron.up"; case .down: "chevron.down"; case .delete: "trash" }
        }
        public var help: String {
            switch self {
            case .add: "Add a spread after the selected one (⇧⌘N)"
            case .duplicate: "Duplicate the selected spread (⌘D)"
            case .up: "Move the selected spread up (⌥⌘↑)"
            case .down: "Move the selected spread down (⌥⌘↓)"
            case .delete: "Delete the selected spread"
            }
        }
    }
    public func allows(_ action: Action) -> Bool {
        guard !isReadOnly else { return false }
        return switch action { case .add: actions.add; case .duplicate: actions.duplicate; case .up: actions.up; case .down: actions.down; case .delete: actions.delete }
    }
}

/// What stands above the sheets: the book, its settings, and what can be done with the selected sheet. A rail has none of it.
public struct SidebarHeaderView: View {
    public let header: SidebarHeaderModel
    public let settings: BookSettings

    public init(header: SidebarHeaderModel, settings: BookSettings) { (self.header, self.settings) = (header, settings) }

    public var body: some View {
        if !header.isCompact {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            BookTitleField(model: header)
                            PanelLabel(header.counts).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, PanelMetrics.inset)
                    .padding(.top, 2)
                    .padding(.bottom, 8)
                    BookSettingsView(model: settings)
                    SpreadsHeader(model: header).padding(.leading, PanelMetrics.inset).padding(.trailing, PanelMetrics.inset - 5)
                }
                Divider()
            }
        }
    }
}

/// The sidebar in SwiftUI: the header above a list of sheets that the platform provides. On the Mac `ThumbnailSidebar` stacks the two in AppKit instead, as its list is an `NSTableView`.
public struct SidebarView<ListContent: View>: View {
    public let header: SidebarHeaderModel
    public let settings: BookSettings
    @ViewBuilder public let list: () -> ListContent

    public init(header: SidebarHeaderModel, settings: BookSettings, @ViewBuilder list: @escaping () -> ListContent) {
        self.header = header
        self.settings = settings
        self.list = list
    }

    public var body: some View {
        VStack(spacing: 0) {
            SidebarHeaderView(header: header, settings: settings)
            list()
        }
        // Plain colours, as those of the labels in the list.
        .environment(\.backgroundMaterial, nil)
    }
}

/// The book's title, renamed in place (src/BookTitle.tsx).
struct BookTitleField: View {
    @Bindable var model: SidebarHeaderModel
    @FocusState private var hasFocus: Bool

    var body: some View {
        if model.draft != nil {
            VStack(alignment: .leading, spacing: 4) {
                TextField("Book title", text: Binding { model.draft ?? "" } set: { if model.draft != nil { model.draft = $0 } })
                    .textFieldStyle(.roundedBorder).focused($hasFocus)
                    .onSubmit { model.finishRenaming() }
                    .onKeyPress(.escape) { model.draft = nil; return .handled }
                    .onChange(of: hasFocus) { if !hasFocus { model.finishRenaming() } }
                    .onAppear { hasFocus = true }
                if model.offersFileName { Button("Use File Name “\(model.fileName)”") { model.finishRenaming(model.fileName) }.buttonStyle(.plain).foregroundStyle(.tint).font(.footnote).lineLimit(1) }
            }
        } else {
            Button { model.beginRenaming() } label: { PanelLabel(model.shownTitle).font(.headline).contentShape(.rect) }
                .buttonStyle(.plain).disabled(!model.canRename)
                .help((model.canRename ? "Rename book" : model.shownTitle) + (model.fileName.isEmpty || model.fileName == model.shownTitle ? "" : " · stored as “\(model.fileName).imageflow”"))
                .accessibilityHint(model.canRename ? "Renames the book" : "")
        }
    }
}

/// The heading of the sheets, and what can be done with the selected one: all of it where there is room, and otherwise the most common with the others in a menu.
public struct SpreadsHeader: View {
    public let model: SidebarHeaderModel
    public init(model: SidebarHeaderModel) { self.model = model }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            row { ForEach(SidebarHeaderModel.Action.allCases, id: \.self) { button($0) } }
            row {
                button(.add)
                Menu {
                    ForEach(SidebarHeaderModel.Action.allCases.dropFirst(), id: \.self) { action in
                        if action == .delete { Divider() }
                        Button(action.label, systemImage: action.symbol) { model.perform(action) }.disabled(!model.allows(action))
                    }
                } label: { icon("ellipsis") }
                    .menuStyle(.button).menuIndicator(.hidden).fixedSize().help("Duplicate, move or delete the selected spread").accessibilityLabel("More")
            }
        }
        .buttonStyle(.borderless)
        .frame(height: 30)
    }
    private func row(@ViewBuilder _ buttons: () -> some View) -> some View {
        HStack(spacing: 0) {
            PanelHeading("Spreads").fixedSize()
            Spacer(minLength: 8)
            buttons()
        }
    }
    private func button(_ action: SidebarHeaderModel.Action) -> some View {
        Button { model.perform(action) } label: { icon(action.symbol) }
            .disabled(!model.allows(action)).help(action.help).accessibilityLabel(action.label)
    }
    private func icon(_ symbol: String) -> some View { Image(systemName: symbol).frame(width: 24, height: 22).contentShape(.rect) }
}
