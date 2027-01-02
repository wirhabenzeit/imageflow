import CoreGraphics
import ImageFlowBookCore
import Observation
import SwiftUI

/// The Asset panel's Filter popover: the filter of the tab on show, and which of its parts there are.
@MainActor @Observable
public final class AssetFilterState {
    private let list: AssetStripModel
    public var kind: AssetKind { list.activeTab }
    public var filter: AssetFilter { list.activeFilter }
    // As they were when it was opened: a button does not go away because it was clicked.
    public private(set) var sources: [SourceProvider] = []
    public private(set) var showsRating = false
    public private(set) var showsFlag = false
    public private(set) var showsColors = false
    public private(set) var showsFavorites = false

    /// The icon of a source, if the platform has one, as that of the app on the Mac.
    @ObservationIgnored public var sourceIcon: ((AssetSource) -> CGImage?)?

    init(_ list: AssetStripModel) { self.list = list }

    public var showsSources: Bool { sources.count > 1 }

    func prepare() {
        let filter = filter, hasMarks = kind == .photo, declared = list.declaredMarks
        sources = list.sources
        showsRating = hasMarks && (declared.contains(.stars) || filter.minRating > 0)
        showsFlag = hasMarks && (declared.contains(.flag) || filter.flag != .any)
        showsColors = hasMarks && (declared.contains(.color) || !filter.colors.isEmpty)
        showsFavorites = hasMarks && (declared.contains(.heart) || filter.favoritesOnly)
    }

    public func apply(_ change: (inout AssetFilter) -> Void) {
        var next = filter
        change(&next)
        list.setFilter(next)
    }

    public func clear() { list.setFilter(.all) }
}

/// Cross-platform SwiftUI Filter popover content for the asset panel.
public struct AssetFilterContentView: View {
    public let state: AssetFilterState
    public init(state: AssetFilterState) { self.state = state }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let noun = state.kind.nounPlural.capitalized

            section("Placement") {
                Picker("Placement", selection: Binding { state.filter.placement } set: { next in state.apply { $0.placement = next } }) {
                    Text("All \(noun)").tag(AssetFilter.Placement.all)
                    Text("Unused").tag(AssetFilter.Placement.unused)
                    Text("Used").tag(AssetFilter.Placement.placed)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Toggle("Needs Attention Only", isOn: Binding { state.filter.needsAttention } set: { next in state.apply { $0.needsAttention = next } })
                    .help("Only \(state.kind.nounPlural) that are missing, cannot be reached or are out of date")
            }

            if state.showsSources {
                section("Source") {
                    HStack(spacing: 6) {
                        ForEach(state.sources, id: \.self) { source in
                            let selected = state.filter.sources.contains(source)
                            Button { state.apply { $0.sources.formSymmetricDifference([source]) } } label: {
                                HStack(spacing: 4) {
                                    sourceBadge(source)
                                    Text(AssetFilter.sourceTitle(source))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12), in: .rect(cornerRadius: 5))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1)
                                }
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .accessibleToggle(AssetFilter.sourceTitle(source), isOn: selected) { state.apply { $0.sources.formSymmetricDifference([source]) } }
                        }
                    }
                }
            }

            if state.showsRating {
                section("Rating") {
                    HStack(spacing: 4) {
                        ForEach(1...5, id: \.self) { value in
                            let filled = value <= state.filter.minRating
                            let current = value == state.filter.minRating
                            let text = value == 1 ? "1 Star or More" : "\(value) Stars or More"
                            Button { state.apply { $0.minRating = $0.minRating == value ? 0 : value } } label: {
                                Image(systemName: filled ? "star.fill" : "star")
                                    .font(.subheadline)
                                    .foregroundStyle(current ? Color.accentColor : filled ? Color.yellow : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibleToggle(text, isOn: current) { state.apply { $0.minRating = $0.minRating == value ? 0 : value } }
                            .help(text + " · click again for any rating")
                        }
                        if state.filter.minRating == 0 {
                            Text("Any rating")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .padding(.leading, 4)
                        }
                    }
                }
            }

            if state.showsFlag {
                section("Flag") {
                    Picker("Flag", selection: Binding { state.filter.flag } set: { next in state.apply { $0.flag = next } }) {
                        Text("Any").tag(AssetFilter.Flag.any)
                        Text("Picked").tag(AssetFilter.Flag.picked)
                        Text("Not Rejected").tag(AssetFilter.Flag.notRejected)
                        Text("Rejected").tag(AssetFilter.Flag.rejected)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }

            if state.showsColors {
                section("Color Label") {
                    HStack(spacing: 4) {
                        ForEach(AssetColorLabel.allCases, id: \.self) { label in
                            let selected = state.filter.colors.contains(label)
                            Button { state.apply { $0.colors.formSymmetricDifference([label]) } } label: {
                                ZStack {
                                    Circle()
                                        .fill(label.color)
                                        .frame(width: 9, height: 9)
                                    if selected {
                                        Circle()
                                            .strokeBorder(label.color, lineWidth: 1.5)
                                            .frame(width: 16, height: 16)
                                    }
                                }
                                .frame(width: 20, height: 20)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibleToggle("\(label.title) label", isOn: selected) { state.apply { $0.colors.formSymmetricDifference([label]) } }
                            .help("\(label.title) label")
                        }
                    }
                }
            }

            if state.showsFavorites {
                Toggle("Favorites Only", isOn: Binding { state.filter.favoritesOnly } set: { next in state.apply { $0.favoritesOnly = next } })
            }

            HStack {
                Spacer(minLength: 0)
                Button("Clear Filters") { state.clear() }
                    .disabled(!state.filter.isActive)
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
        .controlSize(.small)
        .font(.subheadline)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .padding(.horizontal, 14)
        .frame(minWidth: 292, alignment: .leading)
        .background(Color.windowGround)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter \(state.kind.nounPlural)")
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func sourceBadge(_ provider: SourceProvider) -> some View {
        let source = AssetSource(provider: provider)
        return AssetSourceMark(source: source, icon: state.sourceIcon?(source)).frame(width: 14, height: 14)
    }
}
