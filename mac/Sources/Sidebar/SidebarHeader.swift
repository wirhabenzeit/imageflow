import Observation
import SwiftUI


/// What stands above the sheets in the sidebar.
@MainActor @Observable
final class SidebarHeaderModel {
    var title = ""
    var counts = ""
    var isBusy = false
    /// The sidebar is a rail, of thumbnails alone.
    var isCompact = false
    /// What the selected sheet allows.
    var actions = SidebarSheetActions.none
    @ObservationIgnored var perform: (Action) -> Void = { _ in }

    enum Action: CaseIterable {
        case add, duplicate, up, down, delete
        var label: String {
            switch self { case .add: "New Spread"; case .duplicate: "Duplicate Spread"; case .up: "Move Spread Up"; case .down: "Move Spread Down"; case .delete: "Delete Spread" }
        }
        var symbol: String {
            switch self { case .add: "plus"; case .duplicate: "plus.square.on.square"; case .up: "chevron.up"; case .down: "chevron.down"; case .delete: "trash" }
        }
        var help: String {
            switch self {
            case .add: "Add a spread after the selected one (⇧⌘N)"
            case .duplicate: "Duplicate the selected spread (⌘D)"
            case .up: "Move the selected spread up (⌥⌘↑)"
            case .down: "Move the selected spread down (⌥⌘↓)"
            case .delete: "Delete the selected spread"
            }
        }
    }
    func allows(_ action: Action) -> Bool {
        switch action { case .add: actions.add; case .duplicate: actions.duplicate; case .up: actions.up; case .down: actions.down; case .delete: actions.delete }
    }
}

/// The sidebar: the book, its settings, and the list of its sheets.
struct SidebarView: View {
    let header: SidebarHeaderModel
    let settings: BookSettings
    let list: NSView

    var body: some View {
        VStack(spacing: 0) {
            if !header.isCompact {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            PanelLabel(header.title).font(.headline).help(header.title)
                            PanelLabel(header.counts).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if header.isBusy { ProgressView().controlSize(.small).accessibilityLabel("Updating sheets") }
                    }
                    .padding(.horizontal, PanelMetrics.inset)
                    .padding(.top, 2)
                    .padding(.bottom, 8)
                    BookSettingsView(model: settings)
                    SpreadsHeader(model: header).padding(.leading, PanelMetrics.inset).padding(.trailing, PanelMetrics.inset - 5)
                }
                Divider()
            }
            SheetList(view: list)
        }
        // Plain colours, as those of the labels in the list.
        .environment(\.backgroundMaterial, nil)
    }
}

/// The heading of the sheets, and what can be done with the selected one: all of it where there is room, and otherwise the most common with the others in a menu.
private struct SpreadsHeader: View {
    let model: SidebarHeaderModel

    var body: some View {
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

private struct SheetList: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}
