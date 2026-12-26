import CoreGraphics
import Foundation
import Observation

// MARK: - View options

/// The strip's View settings, the native counterpart of src/photo-view.ts's `PhotoView`. Persisted per book.
public struct AssetViewOptions: Codable, Equatable, Sendable {
    public enum PhotoSort: String, Codable, CaseIterable, Sendable { case capture, name, importOrder }
    public enum TextSort: String, Codable, CaseIterable, Sendable { case name, importOrder }
    public enum Grouping: String, Codable, Sendable { case none, day, gap }

    public var photoSort = PhotoSort.capture
    public var textSort = TextSort.importOrder
    public var grouping = Grouping.none
    /// Minutes without a photo that start a new group while grouping by time gap (1…10080).
    public var gapMinutes = 120
    public var showCaptureTime = false
    /// Whether the tiles carry a badge for where an asset comes from (photo-view.ts `showSource`).
    public var showSourceIndicators = true
    /// The height the panel was dragged to; nil until then.
    public var height: Double?

    public static let standard = AssetViewOptions()

    /// A stored value, tolerating keys a later build added or an earlier one lacked.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        photoSort = (try? container.decode(PhotoSort.self, forKey: .photoSort)) ?? .capture
        textSort = (try? container.decode(TextSort.self, forKey: .textSort)) ?? .importOrder
        grouping = (try? container.decode(Grouping.self, forKey: .grouping)) ?? .none
        if let minutes = try? container.decode(Int.self, forKey: .gapMinutes) {
            gapMinutes = min(10080, max(1, minutes))
        }
        showCaptureTime = (try? container.decode(Bool.self, forKey: .showCaptureTime)) ?? false
        showSourceIndicators = (try? container.decode(Bool.self, forKey: .showSourceIndicators)) ?? true
        height = try? container.decode(Double.self, forKey: .height)
        // Earlier builds kept the value of a size slider instead, from tiles of 56 pt to 120 pt.
        if height == nil, let scale = try? decoder.container(keyedBy: Earlier.self).decode(Double.self, forKey: .tileScale), scale.isFinite {
            height = (44 + 56 + 64 * min(1, max(0, scale))).rounded()
        }
    }

    private enum Earlier: String, CodingKey { case tileScale }

    public init() {}
}

// MARK: - Header state and responsive fitting

/// Measured geometry of the asset header controls in the header's own coordinate space (top-left origin),
/// used by the macOS host for popover anchoring and check assertions.
public struct AssetHeaderGeometry: Equatable {
    public var tabs: CGRect = .zero
    public var search: CGRect = .zero
    public var filter: CGRect = .zero
    public var view: CGRect = .zero
    public var newText: CGRect = .zero
    public var importButton: CGRect = .zero
    public var chips: [String: CGRect] = [:]
    public var leadingWidth: CGFloat = 0
    public var trailingWidth: CGFloat = 0

    public init() {}
}

/// Observable state for the Asset panel's header bar and empty state, shared between macOS and iPadOS.
@MainActor @Observable
public final class AssetHeaderState {
    public struct TabCounts: Equatable, Sendable {
        public var shown: Int
        public var total: Int

        public init(shown: Int = 0, total: Int = 0) {
            self.shown = shown
            self.total = total
        }
    }

    /// What the bar gives up as it narrows, one step after another: nothing is ever cut off or truncated.
    /// A button without its title keeps its symbol and its tooltip.
    public enum BarFit: Int, CaseIterable, Sendable {
        case full
        case smallSearch
        case symbols
        case withoutChips
        case withoutCounts
        case tight
    }

    public struct TabItem: Equatable, Identifiable, Sendable {
        public let kind: AssetKind
        public let label: String
        public var id: AssetKind { kind }

        public init(kind: AssetKind, label: String) {
            self.kind = kind
            self.label = label
        }
    }

    public struct ControlDescriptor: Equatable {
        public let name: String
        public let title: String
        public let toolTip: String?
        public let frame: CGRect
        public let isCut: Bool

        public init(name: String, title: String, toolTip: String?, frame: CGRect, isCut: Bool) {
            self.name = name
            self.title = title
            self.toolTip = toolTip
            self.frame = frame
            self.isCut = isCut
        }
    }

    public static let barHeight: CGFloat = 36
    public static let barInset: CGFloat = 12
    public static let fullSearchWidth: CGFloat = 140
    public static let smallSearchWidth: CGFloat = 80
    public static let tightSearchWidth: CGFloat = 34

    public var activeTab: AssetKind = .photo
    public var offersFiles = false
    public var photoCounts = TabCounts()
    public var textCounts = TabCounts()
    public var fileCounts = TabCounts()
    public var tabFiltersActive: [AssetKind: Bool] = [:]
    public var activeFilter: AssetFilter = .all
    public var searchText = ""
    public var viewOptions = AssetViewOptions.standard
    public var multipleSources = false
    public var compact = false

    public var emptyMessage = ""
    public var showsClearButton = false
    public var clearButtonTitle = "Clear Filters"

    public var barWidth: CGFloat = 0 {
        didSet {
            if abs(barWidth - oldValue) > 0.5 { recomputeFit() }
        }
    }
    public var barFit: BarFit = .full
    public var focusSearchTick = 0

    @ObservationIgnored public var geometry = AssetHeaderGeometry()

    @ObservationIgnored public var onSelectTab: ((AssetKind) -> Void)?
    @ObservationIgnored public var onSearchChanged: ((String) -> Void)?
    @ObservationIgnored public var onToggleFilter: (() -> Void)?
    @ObservationIgnored public var onRemoveChip: ((AssetFilter) -> Void)?
    @ObservationIgnored public var onUpdateView: (((inout AssetViewOptions) -> Void) -> Void)?
    @ObservationIgnored public var onCustomGap: (() -> Void)?
    @ObservationIgnored public var onNewText: (() -> Void)?
    @ObservationIgnored public var onImport: (() -> Void)?
    @ObservationIgnored public var onClearEmptyState: (() -> Void)?

    public init() {}

    // MARK: - Derived chrome state

    public func isPast(_ step: BarFit) -> Bool { barFit.rawValue >= step.rawValue }
    public var showsTitles: Bool { !isPast(.symbols) }
    public var showsCounts: Bool { !isPast(.withoutCounts) }
    public var chips: [AssetFilter.Chip] { activeFilter.chips(for: activeTab) }
    public var showsChips: Bool { !isPast(.withoutChips) && !chips.isEmpty }
    public var showsViewMenu: Bool { activeTab != .file }
    public var showsNewText: Bool { activeTab == .text }

    public var searchFieldWidth: CGFloat {
        isPast(.tight) ? Self.tightSearchWidth : isPast(.smallSearch) ? Self.smallSearchWidth : Self.fullSearchWidth
    }

    public var searchPlaceholder: String {
        isPast(.tight) ? "" : "Search"
    }

    public var controlSpacing: CGFloat {
        isPast(.withoutCounts) ? 4 : 8
    }

    public var filterTooltip: String {
        activeFilter.isActive
            ? "Filtered: " + activeFilter.summary(for: activeTab)
            : "Filter by placement, source, rating, flag and color label"
    }

    public var filterAccessibilityValue: String {
        activeFilter.isActive ? activeFilter.summary(for: activeTab) : "None"
    }

    public var tabs: [TabItem] {
        var items = [
            TabItem(kind: .photo, label: tabLabel("Photos", kind: .photo, counts: photoCounts, includeCounts: showsCounts)),
            TabItem(kind: .text, label: tabLabel("Texts", kind: .text, counts: textCounts, includeCounts: showsCounts)),
        ]
        if offersFiles {
            items.append(TabItem(kind: .file, label: tabLabel("Files", kind: .file, counts: fileCounts, includeCounts: showsCounts)))
        }
        return items
    }

    public var tabTitles: [String] { tabs.map(\.label) }
    public var chipTitles: [String] { chips.map { $0.label + "  ×" } }

    public var barButtonTitles: [String] {
        var result: [String] = []
        if showsTitles {
            result.append("Filter")
            if showsNewText { result.append("New Text") }
            result.append("Import…")
        }
        return result
    }

    public func tabLabel(_ name: String, kind: AssetKind, counts: TabCounts, includeCounts: Bool) -> String {
        guard includeCounts else { return name }
        let narrowed = (tabFiltersActive[kind] ?? false) || !searchText.isEmpty
        return narrowed ? "\(name) \(counts.shown)/\(counts.total)" : "\(name) \(counts.total)"
    }

    public func requestSearchFocus() {
        focusSearchTick += 1
    }

    @discardableResult
    public func removeChip(labeled prefix: String) -> Bool {
        guard let chip = chips.first(where: { ($0.label + "  ×").hasPrefix(prefix) }) else { return false }
        onRemoveChip?(chip.remove)
        return true
    }

    // MARK: - Responsive fit

    public func recomputeFit() {
        guard !compact, barWidth > 0 else {
            if barFit != .full { barFit = .full }
            return
        }
        let next = Self.bestFit(
            barWidth: barWidth,
            offersFiles: offersFiles,
            activeTab: activeTab,
            photoLabels: (
                tabLabel("Photos", kind: .photo, counts: photoCounts, includeCounts: true),
                tabLabel("Texts", kind: .text, counts: textCounts, includeCounts: true),
                tabLabel("Files", kind: .file, counts: fileCounts, includeCounts: true)
            ),
            chipLabels: chipTitles
        )
        if barFit != next { barFit = next }
    }

    /// If SwiftUI's measured leading + trailing widths still overflow `barWidth`, step `barFit` down one notch.
    public func refineFitIfOverflowing(leadingWidth: CGFloat, trailingWidth: CGFloat) {
        geometry.leadingWidth = leadingWidth
        geometry.trailingWidth = trailingWidth
        guard !compact, barWidth > 0 else { return }
        let needed = 2 * Self.barInset + leadingWidth + controlSpacing + trailingWidth
        if needed > barWidth + 0.5, let next = BarFit(rawValue: barFit.rawValue + 1) {
            barFit = next
        }
    }

    public static func bestFit(barWidth: CGFloat, offersFiles: Bool, activeTab: AssetKind,
                               photoLabels: (String, String, String), chipLabels: [String]) -> BarFit {
        for fit in BarFit.allCases {
            if estimatedWidth(for: fit, offersFiles: offersFiles, activeTab: activeTab,
                              photoLabels: photoLabels, chipLabels: chipLabels) <= barWidth {
                return fit
            }
        }
        return .tight
    }

    public static func estimatedWidth(for fit: BarFit, offersFiles: Bool, activeTab: AssetKind,
                                      photoLabels: (String, String, String), chipLabels: [String]) -> CGFloat {
        func past(_ step: BarFit) -> Bool { fit.rawValue >= step.rawValue }
        let spacing: CGFloat = past(.withoutCounts) ? 4 : 8
        let tabNames: [String] = past(.withoutCounts)
            ? (offersFiles ? ["Photos", "Texts", "Files"] : ["Photos", "Texts"])
            : (offersFiles ? [photoLabels.0, photoLabels.1, photoLabels.2] : [photoLabels.0, photoLabels.1])
        let maxTabWidth = tabNames.map { CGFloat($0.count) * 7.0 + 20 }.max() ?? 56
        let tabsWidth = maxTabWidth * CGFloat(tabNames.count) + 6
        let searchWidth: CGFloat = past(.tight) ? tightSearchWidth : past(.smallSearch) ? smallSearchWidth : fullSearchWidth
        let visibleChips = past(.withoutChips) ? [] : chipLabels
        let chipsWidth: CGFloat = visibleChips.isEmpty ? 0
            : visibleChips.reduce(CGFloat(0)) { $0 + CGFloat($1.count) * 6.8 + 18 } + CGFloat(max(0, visibleChips.count - 1)) * 4

        var leadingParts = [tabsWidth, searchWidth]
        if chipsWidth > 0 { leadingParts.append(chipsWidth) }
        let leading = leadingParts.reduce(0, +) + CGFloat(leadingParts.count - 1) * spacing

        var trailingParts: [CGFloat] = []
        let titles = !past(.symbols)
        trailingParts.append(titles ? 68 : 30) // Filter
        if activeTab != .file { trailingParts.append(titles ? 74 : 38) } // View menu
        if activeTab == .text { trailingParts.append(titles ? 88 : 30) } // New Text
        trailingParts.append(titles ? 68 : 30) // Import…
        let trailing = trailingParts.reduce(0, +) + CGFloat(trailingParts.count - 1) * spacing

        return 2 * barInset + leading + spacing + trailing
    }

    /// Control descriptors in bar coordinates (top-left origin), for host conversion & checks.
    public func controls() -> [ControlDescriptor] {
        var result: [ControlDescriptor] = []
        let tabsTitle = tabTitles.joined(separator: " ")
        result.append(ControlDescriptor(name: "Tabs", title: tabsTitle, toolTip: nil, frame: geometry.tabs, isCut: false))
        result.append(ControlDescriptor(
            name: "Search",
            title: searchPlaceholder,
            toolTip: "Search by title, file name, text, keywords or caption",
            frame: geometry.search,
            isCut: false
        ))
        result.append(ControlDescriptor(
            name: "Filter",
            title: showsTitles ? "Filter" : "",
            toolTip: filterTooltip,
            frame: geometry.filter,
            isCut: false
        ))
        if showsViewMenu {
            result.append(ControlDescriptor(
                name: "View",
                title: showsTitles ? "View" : "",
                toolTip: "Sort, group, source indicators and capture times",
                frame: geometry.view,
                isCut: false
            ))
        }
        if showsNewText {
            result.append(ControlDescriptor(
                name: "New Text",
                title: showsTitles ? "New Text" : "",
                toolTip: "New Text",
                frame: geometry.newText,
                isCut: false
            ))
        }
        result.append(ControlDescriptor(
            name: "Import",
            title: showsTitles ? "Import…" : "",
            toolTip: "Import photos, Markdown texts and other files into this book",
            frame: geometry.importButton,
            isCut: false
        ))
        if showsChips {
            for chip in chips {
                let title = chip.label + "  ×"
                result.append(ControlDescriptor(
                    name: "Chip",
                    title: title,
                    toolTip: chip.title,
                    frame: geometry.chips[chip.id] ?? .zero,
                    isCut: false
                ))
            }
        }
        return result
    }
}
