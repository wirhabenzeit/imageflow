// The pages of a book and how they fit its print format (`pageSequence` of src/format.ts).

struct PageSequence {
    struct Entry: Equatable {
        /// What the sheet is drawn as: a page layout takes the side its place asks for, a spread layout stays a spread.
        let shown: Position
        /// Its page numbers, from left to right.
        let pages: [Int]
        /// `pageLabel`: "3–4" or "3".
        var label: String { pages.map(String.init).joined(separator: "–") }
    }
    struct Issue: Equatable {
        enum Kind: String {
            /// The format does not take this number of pages.
            case count
            /// A single opening or closing page is missing, as while a book grows.
            case end
            /// A layout of the wrong kind or side for the format.
            case layout
        }
        let kind: Kind, text: String
    }
    let entries: [Entry]
    /// Of all pages.
    let count: Int
    let issues: [Issue]
    /// nil for a number of pages the format takes.
    let shortfall: PrintFormat.PageCount.Shortfall?
}

extension PrintFormat.PageCount {
    /// The pages to add to reach the next number the format takes, and those to remove to reach the one before; each only
    /// where there is such a number.
    struct Shortfall: Equatable { var add: Int?, remove: Int? }

    /// `isAllowedPageCount`
    func allows(_ count: Int) -> Bool { count >= min && count <= max && (count - min) % step == 0 }
    /// `pageCountShortfall`
    func shortfall(of count: Int) -> Shortfall? {
        if allows(count) { return nil }
        if count < min { return Shortfall(add: min - count) }
        let last = max - (max - min) % step
        if count > last { return Shortfall(remove: count - last) }
        let over = (count - min) % step
        return Shortfall(add: step - over, remove: over)
    }
}

extension PrintFormat {
    /// The page numbers of each spread.
    func pageNumbers(_ sheets: [Sheet]) -> [[Int]] { pageNumbers(sheets.map(\.footprint)) }
    private func pageNumbers(_ footprints: [Sheet.Footprint]) -> [[Int]] {
        var count = 0
        return footprints.enumerated().map { index, footprint in
            let pages = shown(footprint, at: index, of: footprints.count) == .spread ? 2 : 1
            count += pages
            return Array(count - pages + 1...count)
        }
    }
    private func shown(_ footprint: Sheet.Footprint, at index: Int, of count: Int) -> Position {
        footprint.span == .spread && hasFacingPages ? .spread : position(index, of: count)
    }

    /// `pageSequence`
    func pageSequence(_ footprints: [Sheet.Footprint]) -> PageSequence {
        let total = footprints.count
        let entries = zip(footprints, pageNumbers(footprints)).enumerated().map { index, item in
            PageSequence.Entry(shown: shown(item.0, at: index, of: total), pages: item.1)
        }
        let count = entries.last?.pages.last ?? 0
        var issues: [PageSequence.Issue] = []
        for (index, footprint) in footprints.enumerated() {
            if let issue = issue(footprint, at: index, of: total, page: entries[index].pages[0]) { issues.append(issue) }
        }
        // One spread may open the book as it should, but cannot close it too.
        if hasSingleEnds && total == 1 && entries[0].shown == .end(.right) {
            issues.append(.init(kind: .end, text: "The book has only its opening page, but \(label) requires it to close on a single left page. Add a page layout that allows the left side at the end."))
        }
        let shortfall = structure.pageCount?.shortfall(of: count)
        if let rule = structure.pageCount, let shortfall {
            func pages(_ n: Int) -> String { "\(n)" + (n == 1 ? " page" : " pages") }
            let removal = shortfall.remove.map { pages($0) + " to remove" }
            let todo = shortfall.add.map { pages($0) + " to fill before export" + (removal.map { ", or " + $0 } ?? "") } ?? (removal ?? "") + " before export"
            issues.append(.init(kind: .count, text: "Page count is \(count). \(label) requires \(rule.min)–\(rule.max) pages" + (rule.step > 1 ? " in steps of \(rule.step)" : "") + ": " + todo + "."))
        }
        return PageSequence(entries: entries, count: count, issues: issues, shortfall: shortfall)
    }

    /// Why a layout does not fit where it stands.
    private func issue(_ footprint: Sheet.Footprint, at index: Int, of count: Int, page: Int) -> PageSequence.Issue? {
        let number = "Spread \(index + 1)"
        switch (position(index, of: count), footprint.span) {
        case (.page, .page), (.spread, .spread): return nil
        case (.page, .spread):
            return .init(kind: .layout, text: "Page \(page) uses a spread layout, but \(label) has no facing pages. Switch it to a single-page layout.")
        case (.spread, .page):
            return .init(kind: .layout, text: number + " uses a single-page layout without being shown as pages. Choose a spread layout or split it into page layouts.")
        case (.end(let side), .page):
            guard let sides = footprint.sides, !sides.contains(side) else { return nil }
            return .init(kind: .layout, text: number + " requires a single \(side.rawValue) page, but this layout allows only the " + sides.map(\.rawValue).joined(separator: " and ") + " side. Choose a page layout that allows \(side.rawValue).")
        case (.end(let side), .spread):
            return .init(kind: .end, text: number + " is a full spread, but \(label) requires the book to " + (side == .right ? "open on a single right" : "close on a single left")
                + " page. Switch it to a page layout that allows the \(side.rawValue) side.")
        }
    }
}
