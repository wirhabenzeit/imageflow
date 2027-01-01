import ImageFlowBookCore
import SwiftUI

/// The Asset panel's header bar in cross-platform SwiftUI: tabs, search field, active filter chips,
/// Filter button, View menu, New Text button (on Texts), and Import… button.
public struct AssetHeaderContentView: View {
    @Bindable public var state: AssetHeaderState
    @FocusState private var searchFocused: Bool
    public init(state: AssetHeaderState) {
        self.state = state
    }

    /// The first of the steps that fits into the width. Each has controls of its own; the search field, which keeps the focus while the filter and the numbers in the tabs change, and the popover
    /// of the filter, which stays open, lie over the place that the step has for them.
    public var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(state.fits, id: \.self) { fit in
                HStack(spacing: 0) {
                    leadingControls(at: fit)
                    Spacer(minLength: fit.spacing)
                    trailingControls(at: fit)
                }
                .padding(.horizontal, fit.inset)
            }
        }
        .frame(height: AssetHeaderState.barHeight)
        .overControlPlaces { row, places in
            let fit = AssetHeaderState.BarFit(rawValue: row) ?? .full
            if let place = places["Search"] { searchControl(at: fit).placed(at: place) }
            if let place = places["Filter"] {
                // It stays open while filters combine; a click outside closes it.
                PopoverPlace().popover(isPresented: Binding { state.showsFilter } set: { state.showFilter($0) }, arrowEdge: .top) { AssetFilterContentView(state: state.filter) }.placed(at: place)
            }
            Color.clear.allowsHitTesting(false).onChange(of: places, initial: true) { state.shown = (fit, places) }
        }
        .onChange(of: state.focusSearchTick) { _, _ in
            searchFocused = true
        }
    }

    // MARK: - Leading controls

    private func leadingControls(at fit: AssetHeaderState.BarFit) -> some View {
        HStack(spacing: fit.spacing) {
            Picker("", selection: Binding(
                get: { state.list.activeTab },
                set: { state.list.setTab($0) }
            )) {
                ForEach(state.tabs(at: fit)) { tab in
                    Text(tab.label).tag(tab.kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .controlPlace("Tabs", row: fit.rawValue)

            Color.clear.frame(width: fit.searchFieldWidth, height: 22).controlPlace("Search", row: fit.rawValue)

            if fit.showsChips, !state.chips.isEmpty {
                HStack(spacing: 4) {
                    ForEach(state.chips) { chip in
                        AssetChipButton(chip: chip) { state.list.setFilter(chip.remove) }.controlPlace("Chip:" + chip.id, row: fit.rawValue)
                    }
                }
            }
        }
    }

    private func searchControl(at fit: AssetHeaderState.BarFit) -> some View {
        let tight = fit == .tight
        return HStack(spacing: tight ? 2 : 4) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            // Also in the narrowest bar there is a field, for ⌘F and a click.
            TextField(
                fit.searchPlaceholder,
                text: Binding(
                    get: { state.list.searchText },
                    set: { state.list.setSearch($0) }
                )
            )
            .textFieldStyle(.plain)
            .font(.subheadline)
            .frame(minWidth: 0, maxWidth: .infinity)
            .focused($searchFocused)
            .accessibilityLabel("Search assets")

            if !state.list.searchText.isEmpty {
                Button {
                    state.list.setSearch("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, tight ? 4 : 6)
        .frame(width: fit.searchFieldWidth, height: 22)
        .background(Color.fieldGround, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.hairline, lineWidth: 0.5)
        )
        .help("Search by title, file name, text, keywords or caption")
        .accessibilityLabel("Search assets")
        .onTapGesture { searchFocused = true }
    }

    // MARK: - Trailing controls

    private func trailingControls(at fit: AssetHeaderState.BarFit) -> some View {
        HStack(spacing: fit.spacing) {
            Button {
                state.showFilter(!state.showsFilter)
            } label: {
                let symbol = state.list.activeFilter.isActive
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
                if fit.showsTitles {
                    Label("Filter", systemImage: symbol)
                } else {
                    Image(systemName: symbol)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(state.list.activeFilter.isActive ? .accentColor : nil)
            .fixedSize()
            .help(state.filterTooltip)
            .accessibilityLabel("Filter")
            .accessibilityValue(state.filterAccessibilityValue)
            .controlPlace("Filter", row: fit.rawValue)

            if state.showsViewMenu {
                Menu {
                    viewMenuItems
                } label: {
                    if fit.showsTitles {
                        Label("View", systemImage: "rectangle.grid.1x2")
                    } else {
                        Image(systemName: "rectangle.grid.1x2")
                    }
                }
                .menuStyle(.button)
                .menuIndicator(fit == .tight ? .hidden : .automatic)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .help("Sort, group, source indicators and capture times")
                .accessibilityLabel("View")
                .controlPlace("View", row: fit.rawValue)
            }

            if state.showsFilesMenu {
                Menu {
                    Button("Locate Folder…") { state.onCommand?(.locateFolder, []) }.disabled(state.isReadOnly || !state.list.hasMissingFiles)
                    if !state.list.outsideFiles.isEmpty { Button(state.copyFilesTitle) { state.onCommand?(.copyIntoBook, state.list.outsideFiles) }.disabled(state.isReadOnly) }
                    Divider()
                    Button("Manage Assets…") { state.onCommand?(.manage, []) }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.bordered).controlSize(.small).fixedSize()
                .help("More for the files of this book")
                .accessibilityLabel("More")
            }

            if state.showsNewText {
                Button {
                    state.onCommand?(.newText, [])
                } label: {
                    if fit.showsTitles {
                        Label("New Text", systemImage: "plus")
                    } else {
                        Image(systemName: "plus")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(state.isReadOnly)
                .help("New Text")
                .accessibilityLabel("New Text")
                .controlPlace("New Text", row: fit.rawValue)
            }

            Button {
                state.onCommand?(.importFiles, [])
            } label: {
                if fit.showsTitles {
                    Text("Import…")
                } else {
                    Image(systemName: "square.and.arrow.down")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .disabled(state.isReadOnly)
            .help("Import photos, Markdown texts and other files into this book")
            .accessibilityLabel("Import")
            .controlPlace("Import", row: fit.rawValue)
        }
    }

    @ViewBuilder
    private var viewMenuItems: some View {
        let sections = state.viewMenuSections()
        ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
            if index > 0 && section.heading == nil {
                Divider()
            }
            if let heading = section.heading {
                Section(heading) {
                    sectionButtons(section.items)
                }
            } else {
                sectionButtons(section.items)
            }
        }
    }

    @ViewBuilder
    private func sectionButtons(_ items: [AssetViewMenuItem]) -> some View {
        ForEach(items) { item in
            Button {
                state.performViewMenuAction(item.action)
            } label: {
                if item.isChecked {
                    Label(item.title, systemImage: "checkmark")
                } else {
                    Text(item.title)
                }
            }
        }
    }
}

/// The Asset panel's empty state overlay when no assets match the active tab, search, or filters.
public struct AssetEmptyStateView: View {
    let model: AssetStripModel

    public init(model: AssetStripModel) { self.model = model }

    public var body: some View {
        if !model.emptyMessage.isEmpty {
            VStack(spacing: 6) {
                Text(model.emptyMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                if let title = model.clearTitle, !model.isCompact {
                    Button(title) { model.clear() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

private struct AssetChipButton: View {
    let chip: AssetFilter.Chip
    let onRemove: () -> Void

    var body: some View {
        Button(action: onRemove) {
            Text(chip.label + "  ×")
                .font(.subheadline)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .background(Color.primary.opacity(0.08), in: Capsule())
        .fixedSize()
        .help(chip.title)
        .accessibilityLabel("Remove filter: " + chip.title)
    }
}
