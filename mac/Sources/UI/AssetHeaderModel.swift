import CoreGraphics
import Foundation
import Observation

// MARK: - View options

/// The strip's View settings. Persisted per book.
public struct AssetViewOptions: Codable, Equatable, Sendable {
    public enum PhotoSort: String, Codable, CaseIterable, Sendable { case capture, name, importOrder }
    public enum TextSort: String, Codable, CaseIterable, Sendable { case name, importOrder }
    public enum Grouping: String, Codable, Sendable { case none, day, gap }
    /// What a photo has from its library, by the names that its provider declares.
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
    /// Whether the tiles carry a badge for where an asset comes from.
    public var showSourceIndicators = true
    /// The marks that the tiles do not show.
    public var hiddenMarks: Set<Mark> = []
    /// The height of the panel as the betas of 1.2 kept it, with the book. It is the window's now (`BookWindowLayout.assetsHeight`), and this one is for a window without a height of its
    /// own. It stays as it is, until the user drags the panel in some window.
    public private(set) var earlierHeight: Double?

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
        earlierHeight = (try? container.decode(Double.self, forKey: .earlierHeight)).flatMap { $0.isFinite ? $0 : nil }
        // Earlier builds kept the value of a size slider instead, from tiles of 56 pt to 120 pt.
        if earlierHeight == nil, let scale = try? decoder.container(keyedBy: Earlier.self).decode(Double.self, forKey: .tileScale), scale.isFinite {
            earlierHeight = (44 + 56 + 64 * min(1, max(0, scale))).rounded()
        }
    }

    private enum CodingKeys: String, CodingKey {
        case photoSort, textSort, grouping, gapMinutes, showCaptureTime, showSourceIndicators, hiddenMarks, earlierHeight = "height"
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

/// The Asset panel's header bar: how its controls fit into its width, its menus, and what they do. What is listed is `AssetStripModel`'s.
@MainActor @Observable
public final class AssetHeaderState {
    /// What the bar gives up as it narrows, one step after another: nothing is ever cut off or truncated.
    /// A button without its title keeps its symbol and its tooltip. `AssetHeaderContentView` shows the first step that fits.
    public enum BarFit: Int, CaseIterable, Sendable {
        case full
        case smallSearch
        case symbols
        case withoutChips
        case withoutCounts
        case tight

        private func isPast(_ step: BarFit) -> Bool { rawValue >= step.rawValue }
        public var showsTitles: Bool { !isPast(.symbols) }
        public var showsChips: Bool { !isPast(.withoutChips) }
        public var showsCounts: Bool { !isPast(.withoutCounts) }
        public var searchFieldWidth: CGFloat { isPast(.tight) ? 34 : isPast(.smallSearch) ? 80 : 140 }
        public var searchPlaceholder: String { isPast(.tight) ? "" : "Search" }
        public var spacing: CGFloat { isPast(.withoutCounts) ? 4 : 8 }
        public var inset: CGFloat { isPast(.tight) ? 8 : 12 }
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

    public let list: AssetStripModel
    public let filter: AssetFilterState
    public private(set) var showsFilter = false
    /// Nothing can be added to a book that is open for reading only.
    public var isReadOnly = false

    public var focusSearchTick = 0

    /// The step on show and where its controls stand in it, from the top left corner, by their names. The bar tells it for `controls(in:)`.
    @ObservationIgnored public var shown: (fit: BarFit, places: [String: CGRect]) = (.full, [:])

    @ObservationIgnored public var onCustomGap: (() -> Void)?
    /// New Text, Import…, and what the menu of the files has.
    @ObservationIgnored public var onCommand: AssetCommand.Handler? {
        didSet { if hasActions != (onCommand != nil) { hasActions = onCommand != nil } }
    }
    /// Whether there is `onCommand`, which itself is not observed.
    public private(set) var hasActions = false

    public init(_ list: AssetStripModel) {
        self.list = list
        filter = AssetFilterState(list)
    }

    // MARK: - Derived chrome state

    private var activeTab: AssetKind { list.activeTab }
    private var activeFilter: AssetFilter { list.activeFilter }
    private var outsideFiles: Int { list.outsideFiles.count }

    public var chips: [AssetFilter.Chip] { activeFilter.chips(for: activeTab) }
    /// Without chips there is nothing in leaving them out.
    public var fits: [BarFit] { chips.isEmpty ? BarFit.allCases.filter { $0 != .withoutChips } : BarFit.allCases }
    public var showsViewMenu: Bool { activeTab != .file }
    public var showsNewText: Bool { activeTab == .text }
    /// The files have no other order or grouping; the menu there is for what is done with all of them.
    public var showsFilesMenu: Bool { activeTab == .file && hasActions }
    public var copyFilesTitle: String { outsideFiles == 1 ? "Copy 1 File into Book…" : "Copy All \(outsideFiles) Files into Book…" }

    /// Opens the filter's popover, or closes it.
    public func showFilter(_ shows: Bool) {
        if shows, !showsFilter { filter.prepare() }
        if showsFilter != shows { showsFilter = shows }
    }

    public var filterTooltip: String {
        activeFilter.isActive
            ? "Filtered: " + activeFilter.summary(for: activeTab)
            : "Filter by placement, source, rating, flag and color label"
    }

    public var filterAccessibilityValue: String {
        activeFilter.isActive ? activeFilter.summary(for: activeTab) : "None"
    }

    public func tabs(at fit: BarFit) -> [TabItem] {
        [(AssetKind.photo, "Photos"), (.text, "Texts"), (.file, "Files")].filter { $0.0 != .file || list.state.offersFiles }
            .map { TabItem(kind: $0.0, label: tabLabel($0.1, kind: $0.0, includeCounts: fit.showsCounts)) }
    }

    public var chipTitles: [String] { chips.map { $0.label + "  ×" } }

    func tabLabel(_ name: String, kind: AssetKind, includeCounts: Bool) -> String {
        guard includeCounts else { return name }
        let narrowed = list.filter(of: kind).isActive || !list.searchText.isEmpty, total = list.totalCount(of: kind)
        return narrowed ? "\(name) \(list.shownCount(of: kind))/\(total)" : "\(name) \(total)"
    }

    public func requestSearchFocus() {
        focusSearchTick += 1
    }

    @discardableResult
    public func removeChip(labeled prefix: String) -> Bool {
        guard let chip = chips.first(where: { ($0.label + "  ×").hasPrefix(prefix) }) else { return false }
        list.setFilter(chip.remove)
        return true
    }

    // MARK: - Shared View menu

    public func viewMenuSections() -> [AssetViewMenuSection] {
        let options = list.viewOptions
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
            if list.hasMultipleSources {
                toggles.append(AssetViewMenuItem(id: "show.sources", title: "Show Source Indicators", isChecked: options.showSourceIndicators, action: .toggleSourceIndicators))
            }
            for mark in AssetViewOptions.Mark.allCases where list.declaredMarks.contains(mark) {
                toggles.append(AssetViewMenuItem(id: "show." + mark.rawValue, title: mark.title, isChecked: !options.hiddenMarks.contains(mark), action: .toggleMark(mark)))
            }
            sections.append(AssetViewMenuSection(id: "toggles", heading: nil, items: toggles))
        case .text:
            sections.append(AssetViewMenuSection(id: "sort", heading: "Sort Texts By", items: [
                AssetViewMenuItem(id: "sort.name", title: "Name", isChecked: options.textSort == .name, action: .textSort(.name)),
                AssetViewMenuItem(id: "sort.import", title: "Import Order", isChecked: options.textSort == .importOrder, action: .textSort(.importOrder)),
            ]))
            if list.hasMultipleSources {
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
        case .photoSort(let sort): list.updateView { $0.photoSort = sort }
        case .textSort(let sort): list.updateView { $0.textSort = sort }
        case .grouping(let grouping): list.updateView { $0.grouping = grouping }
        case .gapMinutes(let minutes): list.updateView { $0.grouping = .gap; $0.gapMinutes = minutes }
        case .customGap: onCustomGap?()
        case .toggleCaptureTime: list.updateView { $0.showCaptureTime.toggle() }
        case .toggleSourceIndicators: list.updateView { $0.showSourceIndicators.toggle() }
        case .toggleMark(let mark): list.updateView { $0.hiddenMarks.formSymmetricDifference([mark]) }
        }
    }

    // MARK: - For checks

    /// The controls of the step on show, in a bar of this width.
    public func controls(in width: CGFloat) -> [ControlDescriptor] {
        let fit = shown.fit
        func control(_ name: String, _ title: String, _ toolTip: String? = nil, key: String? = nil) -> ControlDescriptor {
            let place = shown.places[key ?? name] ?? .zero
            // No control is offered less than it needs, so one that is cut is beyond the edge.
            return ControlDescriptor(name: name, title: title, toolTip: toolTip, frame: place, isCut: place.minX < -0.5 || place.maxX > width + 0.5)
        }
        func title(_ title: String) -> String { fit.showsTitles ? title : "" }
        return [control("Tabs", tabs(at: fit).map(\.label).joined(separator: " ")),
                control("Search", fit.searchPlaceholder, "Search by title, file name, text, keywords or caption"),
                control("Filter", title("Filter"), filterTooltip)]
            + (showsViewMenu ? [control("View", title("View"), "Sort, group, source indicators and capture times")] : [])
            + (showsNewText ? [control("New Text", title("New Text"), "New Text")] : [])
            + [control("Import", title("Import…"), "Import photos, Markdown texts and other files into this book")]
            + (fit.showsChips ? chips.map { control("Chip", $0.label + "  ×", $0.title, key: "Chip:" + $0.id) } : [])
    }
}
