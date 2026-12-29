import ImageFlowBookCore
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
        let fit = state.barFit
        return HStack(spacing: 0) {
            leadingControls
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    state.refineFitIfOverflowing(leadingWidth: width, trailingWidth: state.geometry.trailingWidth, at: fit)
                }

            Spacer(minLength: state.controlSpacing)

            trailingControls
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    state.refineFitIfOverflowing(leadingWidth: state.geometry.leadingWidth, trailingWidth: width, at: fit)
                }
        }
        .padding(.horizontal, AssetHeaderState.inset(at: fit))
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
                get: { state.list.activeTab },
                set: { state.list.setTab($0) }
            )) {
                ForEach(state.tabs) { tab in
                    Text(tab.label).tag(tab.kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .measureBarControl("Tabs", in: spaceName, geometry: { state.geometry.tabs = $0 }, ideal: { state.geometry.idealWidths["Tabs"] = $0 })

            searchControl
                .measureBar(in: spaceName) { state.geometry.search = $0 }

            if state.showsChips {
                HStack(spacing: 4) {
                    ForEach(state.chips) { chip in
                        AssetChipButton(chip: chip, spaceName: spaceName, onRemove: {
                            state.list.setFilter(chip.remove)
                        }, onMeasure: { rect in
                            state.geometry.chips[chip.id] = rect
                        }, onMeasureIdeal: { width in
                            state.geometry.idealWidths["Chip:" + chip.id] = width
                        })
                    }
                }
            }
        }
    }

    private var searchControl: some View {
        let tight = state.isPast(.tight)
        return HStack(spacing: tight ? 2 : 4) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            // Keep the TextField mounted at every fit tier (including `.tight`) so ⌘F and click-to-type always focus it.
            TextField(
                state.searchPlaceholder,
                text: Binding(
                    get: { state.list.searchText },
                    set: { state.list.setSearch($0) }
                )
            )
            .textFieldStyle(.plain)
            .font(.system(size: 11))
            .frame(minWidth: 0, maxWidth: .infinity)
            .focused($searchFocused)
            .accessibilityLabel("Search assets")

            if !state.list.searchText.isEmpty {
                Button {
                    state.list.setSearch("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, tight ? 4 : 6)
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
                state.showFilter(!state.showsFilter)
            } label: {
                let symbol = state.list.activeFilter.isActive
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
            .tint(state.list.activeFilter.isActive ? .accentColor : nil)
            .fixedSize()
            .help(state.filterTooltip)
            .accessibilityLabel("Filter")
            .accessibilityValue(state.filterAccessibilityValue)
            .measureBarControl("Filter", in: spaceName, geometry: { state.geometry.filter = $0 }, ideal: { state.geometry.idealWidths["Filter"] = $0 })
            // It stays open while filters combine; a click outside closes it.
            .popover(isPresented: Binding { state.showsFilter } set: { state.showFilter($0) }, arrowEdge: .top) {
                AssetFilterContentView(state: state.filter)
            }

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
                .menuIndicator(state.isPast(.tight) ? .hidden : .automatic)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .help("Sort, group, source indicators and capture times")
                .accessibilityLabel("View")
                .measureBarControl("View", in: spaceName, geometry: { state.geometry.view = $0 }, ideal: { state.geometry.idealWidths["View"] = $0 })
            }

            if state.showsFilesMenu {
                Menu {
                    Button("Locate Folder…") { state.onLocateFolder?() }.disabled(state.isReadOnly || !state.list.hasMissingFiles)
                    if !state.list.outsideFiles.isEmpty { Button(state.copyFilesTitle) { state.onCopyFiles?() }.disabled(state.isReadOnly) }
                    Divider()
                    Button("Manage Assets…") { state.onManage?() }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.bordered).controlSize(.small).fixedSize()
                .help("More for the files of this book")
                .accessibilityLabel("More")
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
                .disabled(state.isReadOnly)
                .help("New Text")
                .accessibilityLabel("New Text")
                .measureBarControl("New Text", in: spaceName, geometry: { state.geometry.newText = $0 }, ideal: { state.geometry.idealWidths["New Text"] = $0 })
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
            .disabled(state.isReadOnly)
            .help("Import photos, Markdown texts and other files into this book")
            .accessibilityLabel("Import")
            .measureBarControl("Import", in: spaceName, geometry: { state.geometry.importButton = $0 }, ideal: { state.geometry.idealWidths["Import"] = $0 })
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
                    .font(.system(size: 12))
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
    let spaceName: String
    let onRemove: () -> Void
    let onMeasure: (CGRect) -> Void
    let onMeasureIdeal: (CGFloat) -> Void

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
        .measureBarControl("Chip:" + chip.id, in: spaceName, geometry: onMeasure, ideal: onMeasureIdeal)
    }
}

private extension View {
    func measureBar(in space: String, _ report: @escaping (CGRect) -> Void) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { report($0) }
    }

    /// `ideal`: the width the control has where nothing squeezes it, from a copy that is not drawn. Only the checks ask for it (`isCut`), so there is no copy otherwise.
    func measureBarControl(_ key: String, in space: String, geometry: @escaping (CGRect) -> Void, ideal: @escaping (CGFloat) -> Void) -> some View {
        self
            .measureBar(in: space, geometry)
            .background {
                if CheckMode.isOn {
                    self.fixedSize()
                        .hidden()
                        .allowsHitTesting(false)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ideal($0) }
                }
            }
    }
}
