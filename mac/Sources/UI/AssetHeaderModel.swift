import CoreGraphics
import Foundation
import Observation

// MARK: - View options

/// The strip's View settings, the native counterpart of src/photo-view.ts's `PhotoView`. Persisted per book.
public struct AssetViewOptions: Codable, Equatable, Sendable {
    public enum PhotoSort: String, Codable, CaseIterable, Sendable { case capture, name, importOrder }
    public enum TextSort: String, Codable, CaseIterable, Sendable { case name, importOrder }
    public enum Grouping: String, Codable, Sendable { case none, day, gap }
    /// What a photo has from its library, by the names that its provider declares (src/source-properties.ts).
    public enum Mark: String, Codable, CaseIterable, Sendable {
        case stars, flag, color, heart
        public var title: String { switch self { case .stars: "Show Stars"; case .flag: "Show Flags"; case .color: "Show Color Labels"; case .heart: "Show Favorites" } }
    }

    public var photoSort = PhotoSort.capture
    public var textSort = TextSort.importOrder
    public var grouping = Grouping.none
    /// Minutes without a photo that start a new group while grouping by time gap (1…10080).
    public var gapMinutes = 120
    public var showCaptureTime = false
    /// Whether the tiles carry a badge for where an asset comes from (photo-view.ts `showSource`).
    public var showSourceIndicators = true
    /// The marks that the tiles do not show.
    public var hiddenMarks: Set<Mark> = []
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
        hiddenMarks = Set(((try? container.decode([String].self, forKey: .hiddenMarks)) ?? []).compactMap(Mark.init))
        height = try? container.decode(Double.self, forKey: .height)
        // Earlier builds kept the value of a size slider instead, from tiles of 56 pt to 120 pt.
        if height == nil, let scale = try? decoder.container(keyedBy: Earlier.self).decode(Double.self, forKey: .tileScale), scale.isFinite {
            height = (44 + 56 + 64 * min(1, max(0, scale))).rounded()
        }
    }

    private enum Earlier: String, CodingKey { case tileScale }

    public init() {}
}

// MARK: - Shared View menu model

/// One action in the Asset panel's View menu, shared between SwiftUI `AssetHeaderContentView`
/// and AppKit `TestControl` menu inspection so both exercise the exact same items and handlers.
public enum AssetViewMenuAction: Equatable, Sendable {
    case photoSort(AssetViewOptions.PhotoSort)
    case textSort(AssetViewOptions.TextSort)
    case grouping(AssetViewOptions.Grouping)
    case gapMinutes(Int)
    case customGap
    case toggleCaptureTime
    case toggleSourceIndicators
    case toggleMark(AssetViewOptions.Mark)
}

public struct AssetViewMenuItem: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let isChecked: Bool
    public let action: AssetViewMenuAction

    public init(id: String, title: String, isChecked: Bool, action: AssetViewMenuAction) {
        self.id = id
        self.title = title
        self.isChecked = isChecked
        self.action = action
    }
}

public struct AssetViewMenuSection: Equatable, Identifiable, Sendable {
    public let id: String
    public let heading: String?
    public let items: [AssetViewMenuItem]

    public init(id: String, heading: String?, items: [AssetViewMenuItem]) {
        self.id = id
        self.heading = heading
        self.items = items
    }
}

// MARK: - Header state and responsive fitting

/// Measured geometry of the asset header controls in the header's own coordinate space (top-left origin),
/// used by the macOS host for popover anchoring, measured responsive fitting, and `isCut` checks.
public struct AssetHeaderGeometry: Equatable {
    public var tabs: CGRect = .zero
    public var search: CGRect = .zero
    public var filter: CGRect = .zero
    public var view: CGRect = .zero
    public var newText: CGRect = .zero
    public var importButton: CGRect = .zero
    public var chips: [String: CGRect] = [:]
    /// Unconstrained natural width of each control (keyed by control name or `"Chip:<id>"`), so `controls()`
    /// can honestly report `isCut` whenever a control is squeezed below its natural width.
    public var idealWidths: [String: CGFloat] = [:]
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
    public static func inset(at fit: BarFit) -> CGFloat { fit == .tight ? 8 : barInset }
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
    /// Nothing can be added to a book that is open for reading only.
    public var isReadOnly = false
    /// The marks that the libraries of the book's photos have.
    public var declaredMarks: Set<AssetViewOptions.Mark> = []
    /// How many of the files have their original outside the book, and whether one is missing that a folder may have.
    public var outsideFiles = 0
    public var hasMissingFiles = false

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
    /// True once SwiftUI has reported at least one real layout measurement for this bar.
    @ObservationIgnored private var hasLiveMeasurements = false
    /// The step on show when the widths in `geometry` were measured.
    @ObservationIgnored private var measuredFit = BarFit.full
    /// What was in the bar then.
    @ObservationIgnored private var measuredContent: [String] = []

    @ObservationIgnored public var onSelectTab: ((AssetKind) -> Void)?
    @ObservationIgnored public var onSearchChanged: ((String) -> Void)?
    @ObservationIgnored public var onToggleFilter: (() -> Void)?
    @ObservationIgnored public var onRemoveChip: ((AssetFilter) -> Void)?
    @ObservationIgnored public var onUpdateView: (((inout AssetViewOptions) -> Void) -> Void)?
    @ObservationIgnored public var onCustomGap: (() -> Void)?
    @ObservationIgnored public var onNewText: (() -> Void)?
    @ObservationIgnored public var onLocateFolder: (() -> Void)?
    @ObservationIgnored public var onCopyFiles: (() -> Void)?
    @ObservationIgnored public var onManage: (() -> Void)?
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
    /// The files have no other order or grouping; the menu there is for what is done with all of them.
    public var showsFilesMenu: Bool { activeTab == .file && onManage != nil }
    public var copyFilesTitle: String { outsideFiles == 1 ? "Copy 1 File into Book…" : "Copy All \(outsideFiles) Files into Book…" }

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

    // MARK: - Shared View menu

    public func viewMenuSections() -> [AssetViewMenuSection] {
        let options = viewOptions
        var sections: [AssetViewMenuSection] = []
        switch activeTab {
        case .photo:
            sections.append(AssetViewMenuSection(id: "sort", heading: "Sort Photos By", items: [
                AssetViewMenuItem(id: "sort.capture", title: "Capture Time", isChecked: options.photoSort == .capture, action: .photoSort(.capture)),
                AssetViewMenuItem(id: "sort.name", title: "Name", isChecked: options.photoSort == .name, action: .photoSort(.name)),
                AssetViewMenuItem(id: "sort.import", title: "Import Order", isChecked: options.photoSort == .importOrder, action: .photoSort(.importOrder)),
            ]))
            sections.append(AssetViewMenuSection(id: "group", heading: "Group Photos", items: [
                AssetViewMenuItem(id: "group.none", title: "None", isChecked: options.grouping == .none, action: .grouping(.none)),
                AssetViewMenuItem(id: "group.day", title: "By Day", isChecked: options.grouping == .day, action: .grouping(.day)),
                AssetViewMenuItem(id: "group.30", title: "30 Minutes", isChecked: options.grouping == .gap && options.gapMinutes == 30, action: .gapMinutes(30)),
                AssetViewMenuItem(id: "group.120", title: "2 Hours", isChecked: options.grouping == .gap && options.gapMinutes == 120, action: .gapMinutes(120)),
                AssetViewMenuItem(id: "group.360", title: "6 Hours", isChecked: options.grouping == .gap && options.gapMinutes == 360, action: .gapMinutes(360)),
                AssetViewMenuItem(id: "group.custom", title: "Custom…", isChecked: options.grouping == .gap && ![30, 120, 360].contains(options.gapMinutes), action: .customGap),
            ]))
            var toggles = [
                AssetViewMenuItem(id: "show.captureTime", title: "Show Capture Time", isChecked: options.showCaptureTime, action: .toggleCaptureTime),
            ]
            if multipleSources {
                toggles.append(AssetViewMenuItem(id: "show.sources", title: "Show Source Indicators", isChecked: options.showSourceIndicators, action: .toggleSourceIndicators))
            }
            for mark in AssetViewOptions.Mark.allCases where declaredMarks.contains(mark) {
                toggles.append(AssetViewMenuItem(id: "show." + mark.rawValue, title: mark.title, isChecked: !options.hiddenMarks.contains(mark), action: .toggleMark(mark)))
            }
            sections.append(AssetViewMenuSection(id: "toggles", heading: nil, items: toggles))
        case .text:
            sections.append(AssetViewMenuSection(id: "sort", heading: "Sort Texts By", items: [
                AssetViewMenuItem(id: "sort.name", title: "Name", isChecked: options.textSort == .name, action: .textSort(.name)),
                AssetViewMenuItem(id: "sort.import", title: "Import Order", isChecked: options.textSort == .importOrder, action: .textSort(.importOrder)),
            ]))
            if multipleSources {
                sections.append(AssetViewMenuSection(id: "toggles", heading: nil, items: [
                    AssetViewMenuItem(id: "show.sources", title: "Show Source Indicators", isChecked: options.showSourceIndicators, action: .toggleSourceIndicators),
                ]))
            }
        case .file:
            break
        }
        return sections
    }

    public func performViewMenuAction(_ action: AssetViewMenuAction) {
        switch action {
        case .photoSort(let sort): onUpdateView? { $0.photoSort = sort }
        case .textSort(let sort): onUpdateView? { $0.textSort = sort }
        case .grouping(let grouping): onUpdateView? { $0.grouping = grouping }
        case .gapMinutes(let minutes): onUpdateView? { $0.grouping = .gap; $0.gapMinutes = minutes }
        case .customGap: onCustomGap?()
        case .toggleCaptureTime: onUpdateView? { $0.showCaptureTime.toggle() }
        case .toggleSourceIndicators: onUpdateView? { $0.showSourceIndicators.toggle() }
        case .toggleMark(let mark): onUpdateView? { $0.hiddenMarks.formSymmetricDifference([mark]) }
        }
    }

    // MARK: - Responsive fit

    public func recomputeFit() {
        guard !compact, barWidth > 0 else {
            if barFit != .full { barFit = .full }
            return
        }
        if hasLiveMeasurements {
            // In a live window, start from `.full` so real measured SwiftUI widths (via `refineFitIfOverflowing`)
            // decide whether any step-down is actually needed rather than relying on character-count guesses.
            // SwiftUI measures anew only if a control gets another width. A narrower bar alone changes none, so what was measured of the same content decides at once: what
            // does not fit at one step fits at none before it.
            let next = content == measuredContent && overflows ? step(after: measuredFit) : .full
            if barFit != next { barFit = next }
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

    /// Steps `barFit` down whenever SwiftUI's real measured leading + trailing widths exceed `barWidth`.
    /// `fit`: the step they were measured at.
    public func refineFitIfOverflowing(leadingWidth: CGFloat, trailingWidth: CGFloat, at fit: BarFit) {
        hasLiveMeasurements = true
        (measuredFit, measuredContent) = (fit, content)
        geometry.leadingWidth = leadingWidth
        geometry.trailingWidth = trailingWidth
        guard !compact, overflows else { return }
        let next = step(after: fit)
        if next.rawValue > barFit.rawValue { barFit = next }
    }
    /// What the widths depend on, besides the step.
    private var content: [String] {
        [activeTab.rawValue, tabLabel("", kind: .photo, counts: photoCounts, includeCounts: true), tabLabel("", kind: .text, counts: textCounts, includeCounts: true),
         offersFiles ? tabLabel("", kind: .file, counts: fileCounts, includeCounts: true) : "-"] + chipTitles
    }
    private var overflows: Bool {
        guard barWidth > 0, geometry.leadingWidth > 0, geometry.trailingWidth > 0 else { return false }
        let spacing: CGFloat = measuredFit.rawValue >= BarFit.withoutCounts.rawValue ? 4 : 8
        return 2 * Self.inset(at: measuredFit) + geometry.leadingWidth + spacing + geometry.trailingWidth > barWidth + 0.5
    }
    /// The next step that gives a control another width: one that changes nothing is not measured, and the stepping would end there.
    private func step(after fit: BarFit) -> BarFit {
        let next = BarFit(rawValue: fit.rawValue + 1) ?? .tight
        return next == .withoutChips && chips.isEmpty ? .withoutCounts : next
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

        return 2 * inset(at: fit) + leading + spacing + trailing
    }

    /// Control descriptors in bar coordinates (top-left origin), reporting honest `isCut` from real measured
    /// widths vs. natural unconstrained widths and bar bounds.
    public func controls() -> [ControlDescriptor] {
        func cut(_ frame: CGRect, key: String) -> Bool {
            guard frame.width > 0 else { return false }
            if let ideal = geometry.idealWidths[key], ideal > 0, frame.width < ideal - 1 { return true }
            if barWidth > 0 && (frame.minX < -0.5 || frame.maxX > barWidth + 0.5) { return true }
            return false
        }

        var result: [ControlDescriptor] = []
        let tabsTitle = tabTitles.joined(separator: " ")
        result.append(ControlDescriptor(name: "Tabs", title: tabsTitle, toolTip: nil, frame: geometry.tabs, isCut: cut(geometry.tabs, key: "Tabs")))
        result.append(ControlDescriptor(
            name: "Search",
            title: searchPlaceholder,
            toolTip: "Search by title, file name, text, keywords or caption",
            frame: geometry.search,
            isCut: barWidth > 0 && geometry.search.width > 0 && (geometry.search.minX < -0.5 || geometry.search.maxX > barWidth + 0.5)
        ))
        result.append(ControlDescriptor(
            name: "Filter",
            title: showsTitles ? "Filter" : "",
            toolTip: filterTooltip,
            frame: geometry.filter,
            isCut: cut(geometry.filter, key: "Filter")
        ))
        if showsViewMenu {
            result.append(ControlDescriptor(
                name: "View",
                title: showsTitles ? "View" : "",
                toolTip: "Sort, group, source indicators and capture times",
                frame: geometry.view,
                isCut: cut(geometry.view, key: "View")
            ))
        }
        if showsNewText {
            result.append(ControlDescriptor(
                name: "New Text",
                title: showsTitles ? "New Text" : "",
                toolTip: "New Text",
                frame: geometry.newText,
                isCut: cut(geometry.newText, key: "New Text")
            ))
        }
        result.append(ControlDescriptor(
            name: "Import",
            title: showsTitles ? "Import…" : "",
            toolTip: "Import photos, Markdown texts and other files into this book",
            frame: geometry.importButton,
            isCut: cut(geometry.importButton, key: "Import")
        ))
        if showsChips {
            for chip in chips {
                let title = chip.label + "  ×"
                let frame = geometry.chips[chip.id] ?? .zero
                result.append(ControlDescriptor(
                    name: "Chip",
                    title: title,
                    toolTip: chip.title,
                    frame: frame,
                    isCut: cut(frame, key: "Chip:" + chip.id)
                ))
            }
        }
        return result
    }
}
