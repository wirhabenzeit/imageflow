import Foundation

/// What the asset strip shows: the project's photos, its text clips, or the files of file parameters.
public enum AssetKind: String, Codable, Equatable, Sendable {
    case photo
    case text
    case file

    /// The noun the strip's empty state and chips name the tab's assets by.
    public var nounPlural: String {
        switch self {
        case .photo: "photos"
        case .text: "texts"
        case .file: "files"
        }
    }
}

/// The Lightroom colour labels, in the order the Electron filter lists them.
public enum AssetColorLabel: String, CaseIterable, Codable, Sendable {
    case red, yellow, green, blue, purple

    public var title: String { rawValue.capitalized }
}

/// The strip's filter, the native counterpart of src/photo-filter.ts's `PhotoFilter`: placement and source
/// for photos and texts alike, curation marks for photos.
public struct AssetFilter: Equatable, Codable, Sendable {
    public enum Placement: String, Codable, CaseIterable, Sendable { case all, unused, placed }
    public enum Flag: String, Codable, CaseIterable, Sendable { case any, picked, notRejected, rejected }

    public var placement: Placement
    /// Minimum star rating; 0 for none.
    public var minRating: Int
    public var flag: Flag
    /// Any of these colour labels; empty for none.
    public var colors: Set<AssetColorLabel>
    public var favoritesOnly: Bool
    /// Providers whose assets show; empty shows all.
    public var sources: Set<String>

    public init(placement: Placement = .all, minRating: Int = 0, flag: Flag = .any,
                colors: Set<AssetColorLabel> = [], favoritesOnly: Bool = false, sources: Set<String> = []) {
        (self.placement, self.minRating, self.flag, self.colors, self.favoritesOnly, self.sources) =
            (placement, minRating, flag, colors, favoritesOnly, sources)
    }

    public static let all = AssetFilter()
    public static let unused = AssetFilter(placement: .unused)
    public static let placed = AssetFilter(placement: .placed)

    /// What highlights the Filter button and enables Clear Filters.
    public var isActive: Bool { self != .all }

    public func matchesPlacement(unused: Bool) -> Bool {
        switch placement {
        case .all: true
        case .unused: unused
        case .placed: !unused
        }
    }

    public func matchesSource(_ provider: String?) -> Bool {
        sources.isEmpty || sources.contains(provider ?? "")
    }

    /// The source names the Electron filter's pills use.
    public static func sourceTitle(_ source: String) -> String {
        switch source {
        case "package": "In Book"
        case "linked": "Linked"
        case "lightroom": "Lightroom Classic"
        case "photos": "Apple Photos"
        default: "Other"
        }
    }

    /// The distinct sources among `providers`, in the Electron pills' order (photo-filter.ts `orderedSources`).
    public static func orderedSources(_ providers: [String?]) -> [String] {
        let order = ["package", "linked", "lightroom", "photos"]
        let rank = { (source: String) in order.firstIndex(of: source) ?? order.count }
        return Set(providers.compactMap { $0 }).sorted { (rank($0), $0) < (rank($1), $1) }
    }

    /// A short description of what is in effect, for the Filter button's tooltip and accessibility value.
    public func summary(for kind: AssetKind) -> String {
        var parts: [String] = []
        switch placement {
        case .all: break
        case .unused: parts.append("Unused")
        case .placed: parts.append("Used")
        }
        if !sources.isEmpty { parts.append(Self.orderedSources(Array(sources)).map(Self.sourceTitle).joined(separator: ", ")) }
        if kind == .photo {
            if minRating > 0 { parts.append(String(repeating: "★", count: minRating) + (minRating < 5 ? "+" : "")) }
            switch flag {
            case .any: break
            case .picked: parts.append("Picked")
            case .rejected: parts.append("Rejected")
            case .notRejected: parts.append("Not Rejected")
            }
            if !colors.isEmpty {
                parts.append(AssetColorLabel.allCases.filter(colors.contains).map(\.title).joined(separator: ", "))
            }
            if favoritesOnly { parts.append("Favorites") }
        }
        return parts.joined(separator: " · ")
    }

    /// One removable chip of the bar, the native counterpart of a photo-filter.ts `FilterChip`.
    public struct Chip: Equatable, Identifiable, Sendable {
        public let key: String
        public var id: String { key }
        public let label: String
        public let title: String
        /// The sources the chip's mark belongs to, for the leading badges; nil for the chip itself.
        public let origins: [String]?
        public let remove: AssetFilter
        public init(key: String, label: String, title: String, origins: [String]?, remove: AssetFilter) {
            (self.key, self.label, self.title, self.origins, self.remove) = (key, label, title, origins, remove)
        }
    }

    /// The chips of this filter, in the popover's order (photo-filter.ts `filterChips`).
    public func chips(for kind: AssetKind) -> [Chip] {
        var chips: [Chip] = []
        switch placement {
        case .all: break
        case .unused:
            chips.append(Chip(key: "placement", label: "Unused", title: "Only \(kind.nounPlural) not placed in the book",
                              origins: nil, remove: AssetFilter(placement: .all, minRating: minRating, flag: flag,
                                colors: colors, favoritesOnly: favoritesOnly, sources: sources)))
        case .placed:
            chips.append(Chip(key: "placement", label: "Used", title: "Only \(kind.nounPlural) placed in the book",
                              origins: nil, remove: AssetFilter(placement: .all, minRating: minRating, flag: flag,
                                colors: colors, favoritesOnly: favoritesOnly, sources: sources)))
        }
        if !sources.isEmpty {
            let ordered = Self.orderedSources(Array(sources))
            chips.append(Chip(key: "sources", label: ordered.map(Self.sourceTitle).joined(separator: ", "),
                              title: "Only \(kind.nounPlural) from " + ordered.map(Self.sourceTitle).joined(separator: ", "),
                              origins: ordered,
                              remove: AssetFilter(placement: placement, minRating: minRating, flag: flag,
                                colors: colors, favoritesOnly: favoritesOnly, sources: [])))
        }
        if kind == .photo {
            if minRating > 0 {
                chips.append(Chip(key: "rating", label: String(repeating: "★", count: minRating) + (minRating < 5 ? "+" : ""),
                                  title: "Photos with \(minRating) star\(minRating == 1 ? "" : "s")\(minRating < 5 ? " or more" : "")",
                                  origins: nil, remove: AssetFilter(placement: placement, minRating: 0, flag: flag,
                                    colors: colors, favoritesOnly: favoritesOnly, sources: sources)))
            }
            if flag != .any {
                let label = flag == .picked ? "Picked" : flag == .rejected ? "Rejected" : "Not Rejected"
                chips.append(Chip(key: "flag", label: label,
                                  title: "Only \(flag == .picked ? "picked" : flag == .rejected ? "rejected" : "not rejected") photos",
                                  origins: nil, remove: AssetFilter(placement: placement, minRating: minRating, flag: .any,
                                    colors: colors, favoritesOnly: favoritesOnly, sources: sources)))
            }
            if !colors.isEmpty {
                let names = AssetColorLabel.allCases.filter(colors.contains)
                chips.append(Chip(key: "colors", label: names.map(\.title).joined(separator: ", "),
                                  title: "Photos with a \(names.map(\.title).joined(separator: " or ").lowercased()) label",
                                  origins: nil, remove: AssetFilter(placement: placement, minRating: minRating, flag: flag,
                                    colors: [], favoritesOnly: favoritesOnly, sources: sources)))
            }
            if favoritesOnly {
                chips.append(Chip(key: "favorites", label: "Favorites", title: "Favorite photos only",
                                  origins: nil, remove: AssetFilter(placement: placement, minRating: minRating, flag: flag,
                                    colors: colors, favoritesOnly: false, sources: sources)))
            }
        }
        return chips
    }
}
