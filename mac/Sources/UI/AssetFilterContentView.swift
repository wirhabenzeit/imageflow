import CoreGraphics
import Observation
import SwiftUI

/// Observable state for the Asset panel's Filter popover, shared between macOS and iPadOS.
@MainActor @Observable
public final class AssetFilterState {
    public var kind: AssetKind = .photo
    public var filter: AssetFilter = .all
    public var sources: [String] = []
    public var showsRating = false
    public var showsFlag = false
    public var showsColors = false
    public var showsFavorites = false

    @ObservationIgnored public var onFilter: ((AssetFilter) -> Void)?
    /// Optional platform-provided icon for a source pill (e.g. app icon on macOS).
    @ObservationIgnored public var sourceIcon: ((String) -> CGImage?)?

    public init() {}

    public var showsSources: Bool { sources.count > 1 }

    public func configure(kind: AssetKind, filter: AssetFilter, sources: [String], declared: (String) -> Bool) {
        self.kind = kind
        self.filter = filter
        self.sources = sources
        showsRating = kind == .photo && (declared("stars") || filter.minRating > 0)
        showsFlag = kind == .photo && (declared("flag") || filter.flag != .any)
        showsColors = kind == .photo && (declared("color") || !filter.colors.isEmpty)
        showsFavorites = kind == .photo && (declared("heart") || filter.favoritesOnly)
    }

    public func refresh(_ filter: AssetFilter) {
        if self.filter != filter { self.filter = filter }
    }

    public func apply(_ change: (inout AssetFilter) -> Void) {
        var next = filter
        change(&next)
        filter = next
        onFilter?(next)
    }

    public func clear() {
        filter = .all
        onFilter?(.all)
    }

    /// Every control's title in popover order, a state-checked one with a leading "✓ ", a disabled one in
    /// brackets — what a check reads back, and what `choose(titled:)` runs.
    public func controlTitles() -> [String] {
        var titles: [String] = []
        let all = "All \(kind.nounPlural.capitalized)"
        titles.append((filter.placement == .all ? "✓ " : "") + all)
        titles.append((filter.placement == .unused ? "✓ " : "") + "Unused")
        titles.append((filter.placement == .placed ? "✓ " : "") + "Used")
        titles.append((filter.needsAttention ? "✓ " : "") + "Needs Attention Only")
        if showsSources {
            for source in sources {
                titles.append((filter.sources.contains(source) ? "✓ " : "") + AssetFilter.sourceTitle(source))
            }
        }
        if showsRating {
            titles.append("Rating")
            for stars in 1...5 {
                let text = stars == 1 ? "1 Star or More" : "\(stars) Stars or More"
                titles.append((filter.minRating == stars ? "✓ " : "") + text)
            }
        }
        if showsFlag {
            titles.append("Flag")
            let flags: [AssetFilter.Flag] = [.any, .picked, .notRejected, .rejected]
            for (index, name) in ["Any", "Picked", "Not Rejected", "Rejected"].enumerated() {
                titles.append((filter.flag == flags[index] ? "✓ " : "") + name)
            }
        }
        if showsColors {
            titles.append("Color Label")
            for label in AssetColorLabel.allCases {
                titles.append((filter.colors.contains(label) ? "✓ " : "") + "\(label.title) Label")
            }
        }
        if showsFavorites {
            titles.append((filter.favoritesOnly ? "✓ " : "") + "Favorites Only")
        }
        titles.append(filter.isActive ? "Clear Filters" : "[Clear Filters]")
        return titles
    }

    /// Runs the control whose title `controlTitles` lists, as a click on it would.
    @discardableResult
    public func choose(titled wanted: String) -> Bool {
        let title = wanted.hasPrefix("✓ ") ? String(wanted.dropFirst(2)) : wanted
        let noun = kind.nounPlural.capitalized
        if title == "All \(noun)" { apply { $0.placement = .all }; return true }
        if title == "Unused" { apply { $0.placement = .unused }; return true }
        if title == "Used" { apply { $0.placement = .placed }; return true }
        if title == "Needs Attention Only" { apply { $0.needsAttention.toggle() }; return true }
        if let index = sources.firstIndex(where: { AssetFilter.sourceTitle($0) == title }) {
            apply { $0.sources.formSymmetricDifference([sources[index]]) }
            return true
        }
        if let stars = Int(title.prefix(1)), title.contains("Star") {
            apply { $0.minRating = $0.minRating == stars ? 0 : stars }
            return true
        }
        if let index = ["Any", "Picked", "Not Rejected", "Rejected"].firstIndex(of: title) {
            let flags: [AssetFilter.Flag] = [.any, .picked, .notRejected, .rejected]
            apply { $0.flag = flags[index] }
            return true
        }
        if let label = AssetColorLabel.allCases.first(where: { title == "\($0.title) Label" }) {
            apply { $0.colors.formSymmetricDifference([label]) }
            return true
        }
        if title == "Favorites Only" { apply { $0.favoritesOnly.toggle() }; return true }
        if title == "Clear Filters" { clear(); return true }
        return false
    }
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
                            .help(text + " · click again for any rating")
                            .accessibilityLabel(text)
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
                                        .fill(swatchColor(label))
                                        .frame(width: 9, height: 9)
                                    if selected {
                                        Circle()
                                            .strokeBorder(swatchColor(label), lineWidth: 1.5)
                                            .frame(width: 16, height: 16)
                                    }
                                }
                                .frame(width: 20, height: 20)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .help("\(label.title) label")
                            .accessibilityLabel("\(label.title) label")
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
        .background(popoverBackground)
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

    @ViewBuilder private func sourceBadge(_ source: String) -> some View {
        if let cg = state.sourceIcon?(source) {
            Image(decorative: cg, scale: 2)
                .resizable()
                .scaledToFit()
                .frame(width: 14, height: 14)
        } else {
            Image(systemName: sourceSymbol(source))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func sourceSymbol(_ source: String) -> String {
        switch source {
        case "package": "book.closed"
        case "linked": "link"
        case "lightroom": "camera.aperture"
        case "photos": "photo.on.rectangle"
        default: "folder"
        }
    }

    private func swatchColor(_ label: AssetColorLabel) -> Color {
        switch label {
        case .red: .red
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        }
    }

    private var popoverBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
}
