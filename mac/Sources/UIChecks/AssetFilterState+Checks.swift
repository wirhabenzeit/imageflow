// What tests and window checks read of the panes and sheets, and how they press their controls. It is no module of the app: the tests of the package have it as ImageFlowUIChecks, and the app
// compiles these files into itself, but not into a release (mac/Config/Release.xcconfig).
#if !IMAGEFLOW_RELEASE
import ImageFlowBookCore
import ImageFlowUI

public extension AssetFilterState {
    /// Every control's title in popover order, a state-checked one with a leading "✓ ", a disabled one in
    /// brackets — what a check reads back, and what `choose(titled:)` runs.
    func controlTitles() -> [String] {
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
    func choose(titled wanted: String) -> Bool {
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
#endif
