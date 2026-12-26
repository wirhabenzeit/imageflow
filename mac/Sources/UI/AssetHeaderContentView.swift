import SwiftUI

/// The Asset panel's header bar in cross-platform SwiftUI: tabs, search field, active filter chips,
/// Filter button, View menu, New Text button (on Texts), and Import… button.
public struct AssetHeaderContentView: View {
    @Bindable public var state: AssetHeaderState
    @FocusState private var searchFocused: Bool
    private let spaceName = "imageflow.assetBar"

    public init(state: AssetHeaderState) {
        self.state = state
    }

    public var body: some View {
        HStack(spacing: state.controlSpacing) {
            leadingControls
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    state.refineFitIfOverflowing(leadingWidth: width, trailingWidth: state.geometry.trailingWidth)
                }

            Spacer(minLength: 0)

            trailingControls
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    state.refineFitIfOverflowing(leadingWidth: state.geometry.leadingWidth, trailingWidth: width)
                }
        }
        .padding(.horizontal, AssetHeaderState.barInset)
        .frame(height: AssetHeaderState.barHeight)
        .coordinateSpace(name: spaceName)
        .onChange(of: state.focusSearchTick) { _, _ in
            searchFocused = true
        }
    }

    // MARK: - Leading controls

    private var leadingControls: some View {
        HStack(spacing: state.controlSpacing) {
            Picker("", selection: Binding(
                get: { state.activeTab },
                set: { state.onSelectTab?($0) }
            )) {
                ForEach(state.tabs) { tab in
                    Text(tab.label).tag(tab.kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .measureBar(in: spaceName) { state.geometry.tabs = $0 }

            searchControl
                .measureBar(in: spaceName) { state.geometry.search = $0 }

            if state.showsChips {
                HStack(spacing: 4) {
                    ForEach(state.chips) { chip in
                        AssetChipButton(chip: chip, spaceName: spaceName, onRemove: {
                            state.onRemoveChip?(chip.remove)
                        }, onMeasure: { rect in
                            state.geometry.chips[chip.id] = rect
                        })
                    }
                }
            }
        }
    }

    private var searchControl: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            if !state.isPast(.tight) || !state.searchText.isEmpty {
                TextField(
                    state.searchPlaceholder,
                    text: Binding(
                        get: { state.searchText },
                        set: { state.onSearchChanged?($0) }
                    )
                )
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .focused($searchFocused)
                .accessibilityLabel("Search assets")
            }
            if !state.searchText.isEmpty {
                Button {
                    state.onSearchChanged?("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 6)
        .frame(width: state.searchFieldWidth, height: 22)
        .background(searchBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(searchBorder, lineWidth: 0.5)
        )
        .help("Search by title, file name, text, keywords or caption")
        .accessibilityLabel("Search assets")
        .onTapGesture { searchFocused = true }
    }

    private var searchBackground: Color {
        #if os(macOS)
        Color(nsColor: .textBackgroundColor)
        #else
        Color(uiColor: .tertiarySystemFill)
        #endif
    }

    private var searchBorder: Color {
        #if os(macOS)
        Color(nsColor: .separatorColor)
        #else
        Color(uiColor: .separator)
        #endif
    }

    // MARK: - Trailing controls

    private var trailingControls: some View {
        HStack(spacing: state.controlSpacing) {
            Button {
                state.onToggleFilter?()
            } label: {
                let symbol = state.activeFilter.isActive
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
                if state.showsTitles {
                    Label("Filter", systemImage: symbol)
                } else {
                    Image(systemName: symbol)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(state.activeFilter.isActive ? .accentColor : nil)
            .fixedSize()
            .help(state.filterTooltip)
            .accessibilityLabel("Filter")
            .accessibilityValue(state.filterAccessibilityValue)
            .measureBar(in: spaceName) { state.geometry.filter = $0 }

            if state.showsViewMenu {
                Menu {
                    viewMenuItems
                } label: {
                    if state.showsTitles {
                        Label("View", systemImage: "rectangle.grid.1x2")
                    } else {
                        Image(systemName: "rectangle.grid.1x2")
                    }
                }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .help("Sort, group, source indicators and capture times")
                .accessibilityLabel("View")
                .measureBar(in: spaceName) { state.geometry.view = $0 }
            }

            if state.showsNewText {
                Button {
                    state.onNewText?()
                } label: {
                    if state.showsTitles {
                        Label("New Text", systemImage: "plus")
                    } else {
                        Image(systemName: "plus")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .help("New Text")
                .accessibilityLabel("New Text")
                .measureBar(in: spaceName) { state.geometry.newText = $0 }
            }

            Button {
                state.onImport?()
            } label: {
                if state.showsTitles {
                    Text("Import…")
                } else {
                    Image(systemName: "square.and.arrow.down")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .help("Import photos, Markdown texts and other files into this book")
            .accessibilityLabel("Import")
            .measureBar(in: spaceName) { state.geometry.importButton = $0 }
        }
    }

    @ViewBuilder
    private var viewMenuItems: some View {
        let options = state.viewOptions
        switch state.activeTab {
        case .photo:
            Section("Sort Photos By") {
                viewMenuItem("Capture Time", checked: options.photoSort == .capture) {
                    state.onUpdateView? { $0.photoSort = .capture }
                }
                viewMenuItem("Name", checked: options.photoSort == .name) {
                    state.onUpdateView? { $0.photoSort = .name }
                }
                viewMenuItem("Import Order", checked: options.photoSort == .importOrder) {
                    state.onUpdateView? { $0.photoSort = .importOrder }
                }
            }
            Section("Group Photos") {
                viewMenuItem("None", checked: options.grouping == .none) {
                    state.onUpdateView? { $0.grouping = .none }
                }
                viewMenuItem("By Day", checked: options.grouping == .day) {
                    state.onUpdateView? { $0.grouping = .day }
                }
                viewMenuItem("30 Minutes", checked: options.grouping == .gap && options.gapMinutes == 30) {
                    state.onUpdateView? { $0.grouping = .gap; $0.gapMinutes = 30 }
                }
                viewMenuItem("2 Hours", checked: options.grouping == .gap && options.gapMinutes == 120) {
                    state.onUpdateView? { $0.grouping = .gap; $0.gapMinutes = 120 }
                }
                viewMenuItem("6 Hours", checked: options.grouping == .gap && options.gapMinutes == 360) {
                    state.onUpdateView? { $0.grouping = .gap; $0.gapMinutes = 360 }
                }
                viewMenuItem("Custom…", checked: options.grouping == .gap && ![30, 120, 360].contains(options.gapMinutes)) {
                    state.onCustomGap?()
                }
            }
            Divider()
            viewMenuItem("Show Capture Time", checked: options.showCaptureTime) {
                state.onUpdateView? { $0.showCaptureTime.toggle() }
            }
            if state.multipleSources {
                viewMenuItem("Show Source Indicators", checked: options.showSourceIndicators) {
                    state.onUpdateView? { $0.showSourceIndicators.toggle() }
                }
            }
        case .text:
            Section("Sort Texts By") {
                viewMenuItem("Name", checked: options.textSort == .name) {
                    state.onUpdateView? { $0.textSort = .name }
                }
                viewMenuItem("Import Order", checked: options.textSort == .importOrder) {
                    state.onUpdateView? { $0.textSort = .importOrder }
                }
            }
            if state.multipleSources {
                Divider()
                viewMenuItem("Show Source Indicators", checked: options.showSourceIndicators) {
                    state.onUpdateView? { $0.showSourceIndicators.toggle() }
                }
            }
        case .file:
            EmptyView()
        }
    }

    private func viewMenuItem(_ title: String, checked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if checked {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}

/// The Asset panel's empty state overlay when no assets match the active tab, search, or filters.
public struct AssetEmptyStateView: View {
    public let state: AssetHeaderState

    public init(state: AssetHeaderState) {
        self.state = state
    }

    public var body: some View {
        if !state.emptyMessage.isEmpty {
            VStack(spacing: 6) {
                Text(state.emptyMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                if state.showsClearButton && !state.compact {
                    Button(state.clearButtonTitle) {
                        state.onClearEmptyState?()
                    }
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
    let spaceName: String
    let onRemove: () -> Void
    let onMeasure: (CGRect) -> Void

    var body: some View {
        Button(action: onRemove) {
            Text(chip.label + "  ×")
                .font(.system(size: 11))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .background(Color.primary.opacity(0.08), in: Capsule())
        .fixedSize()
        .help(chip.title)
        .accessibilityLabel("Remove filter: " + chip.title)
        .measureBar(in: spaceName, onMeasure)
    }
}

private extension View {
    func measureBar(in space: String, _ report: @escaping (CGRect) -> Void) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { report($0) }
    }
}
