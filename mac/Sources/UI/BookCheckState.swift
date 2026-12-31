import CoreGraphics
import Foundation
import ImageFlowPageChannel
import Observation

/// What the Book check's panel shows and where its stepper is. It stays while the book changes; the app gives it each new report.
@MainActor @Observable
public final class BookCheckState {
    /// The finding being looked at, with its place among the stops: after a fix it is gone, and Next goes on from there.
    public struct Current: Equatable, Sendable { public var key: String; public var index: Int }
    /// So many places of a row that is not opened are shown.
    public nonisolated static let shownPlaces = 6

    public private(set) var rows: [BookCheckRow] = []
    public private(set) var checking = false
    public private(set) var hasReport = false
    /// Only this sheet's findings are listed.
    public private(set) var scope: String?
    public private(set) var opened: Set<String> = []
    public private(set) var current: Current?
    /// The page numbers of each spread's sheet, as the sidebar says them: "2–3".
    public var pageNumbers: [String: String] = [:]
    /// The sheet that is selected in the book.
    public var selectedSheet: String?
    /// Locate Folder… can be offered: the book can change.
    public var canLocate = false
    /// The pictures of the photos the list shows, as they are read.
    public var thumbnails: [String: CGImage] = [:]

    /// The finding whose box is outlined in the book.
    @ObservationIgnored private var outlined: String?
    @ObservationIgnored public var onGo: (BookCheckRow.Item) -> Void = { _ in }
    /// No finding is looked at any more: nothing is to be outlined.
    @ObservationIgnored public var onClear: () -> Void = {}
    @ObservationIgnored public var onCopy: (String) -> Void = { _ in }
    @ObservationIgnored public var onLocateFolder: () -> Void = {}
    /// A row shows the photo of this ID: `thumbnails` wants it.
    @ObservationIgnored public var onNeedsThumbnail: (String) -> Void = { _ in }

    public init() {}

    // MARK: What is listed

    /// The rows of the whole book, or those of one sheet with their places on it.
    public var visibleRows: [BookCheckRow] {
        guard let scope else { return rows }
        return rows.compactMap { row in
            var own = row
            own.items = row.items.filter { $0.target == scope }
            // Of originals that are elsewhere, those of this sheet only.
            if let title = row.scoped?[scope] { own.title = title }
            return own.items.isEmpty ? nil : own
        }
    }
    /// What Previous and Next go through: every place of every problem, in the order of the rows.
    public var stops: [BookCheckRow.Item] { visibleRows.filter { $0.level != .info }.flatMap(\.items) }

    private var at: Int? { current.flatMap { current in stops.firstIndex { $0.key == current.key } } }
    private var nextIndex: Int { at.map { $0 + 1 } ?? current.map { min($0.index, stops.count) } ?? 0 }
    private var previousIndex: Int { at.map { $0 - 1 } ?? current.map { min($0.index, stops.count) - 1 } ?? stops.count - 1 }
    public var canStepForward: Bool { nextIndex < stops.count }
    public var canStepBack: Bool { previousIndex >= 0 }
    public var positionText: String { at.map { "\($0 + 1) of \(stops.count)" } ?? "" }

    /// Beside the title: what is listed, or how much there is.
    public var heading: String {
        if scope == ".cover" { return "This cover" }
        if scope != nil { return "This spread" }
        return hasReport ? rows.countsText : "Checking book…"
    }
    /// Said instead of problems.
    public var emptyText: String? {
        guard !visibleRows.contains(where: { $0.level != .info }) else { return nil }
        return checking || !hasReport ? "Checking book…" : "No issues found."
    }

    /// The pages a place is on, as printed: "9", "8–9" or "Cover".
    public func pages(of item: BookCheckRow.Item) -> String? {
        if item.cover == true { return "Cover" }
        guard let spread = item.spread, let label = pageNumbers[spread], !label.isEmpty else { return nil }
        let both = label.components(separatedBy: "–")
        if both.count == 2, let page = item.page { return page == "right" ? both[1] : both[0] }
        return label
    }
    /// "Page 9", "Pages 8–9", "Cover".
    public func pageText(of item: BookCheckRow.Item) -> String? {
        pages(of: item).map { $0.first?.isNumber == true ? ($0.contains("–") ? "Pages " : "Page ") + $0 : $0 }
    }
    /// What a place is called in an opened row.
    public func name(of item: BookCheckRow.Item) -> String {
        item.source?.name ?? pageText(of: item) ?? item.file ?? "Whole book"
    }
    /// What stands under its name.
    public func note(of item: BookCheckRow.Item) -> String? {
        let parts = [item.text, item.file == name(of: item) ? nil : item.file].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    /// The places a closed row shows: the first few on a sheet, or those around the one being looked at. `rest`: how many are not shown.
    public func strip(of row: BookCheckRow) -> (shown: [BookCheckRow.Item], rest: Int) {
        let located = row.items.filter { $0.target != nil }
        let seen = current.flatMap { current in located.firstIndex { $0.key == current.key } } ?? -1
        let start = max(0, min(seen - Self.shownPlaces + 2, located.count - Self.shownPlaces))
        let shown = Array(located[start..<min(located.count, start + Self.shownPlaces)])
        return (shown, shown.isEmpty ? 0 : row.items.count - shown.count)
    }

    // MARK: Changes

    /// What the newest check says. A finding that was fixed is outlined no more once the check has ended.
    public func update(rows: [BookCheckRow], checking: Bool, hasReport: Bool) {
        if self.rows != rows { self.rows = rows }
        if self.checking != checking { self.checking = checking }
        if self.hasReport != hasReport { self.hasReport = hasReport }
        if let outlined, !checking, !rows.contains(where: { $0.items.contains { $0.key == outlined } }) { clearOutline() }
    }

    /// The panel is asked for: of one sheet or of the book.
    public func open(scope: String?) {
        self.scope = scope
        current = nil
        clearOutline()
    }
    public func showAll() { scope = nil }
    public func close() {
        current = nil
        clearOutline()
    }
    public func toggle(_ row: String) {
        if opened.remove(row) == nil { opened.insert(row) }
    }

    /// Goes to a place. One of an informational row is none of the stops: Previous and Next go on from where they were.
    public func visit(_ item: BookCheckRow.Item) {
        guard item.target != nil else { return }
        if let index = stops.firstIndex(where: { $0.key == item.key }) { current = Current(key: item.key, index: index) }
        outlined = item.key
        onGo(item)
    }
    public func step(forward: Bool) {
        let all = stops, index = forward ? nextIndex : previousIndex
        guard all.indices.contains(index) else { return }
        current = Current(key: all[index].key, index: index)
        outlined = all[index].key
        // One that is not on a sheet (the template, the whole book) is only marked in the list.
        if all[index].target != nil { onGo(all[index]) } else { onClear() }
    }
    /// Copy Message of a row or a place.
    public func copy(_ items: [BookCheckRow.Item]) { onCopy(items.map(\.copy).joined(separator: "\n")) }

    private func clearOutline() {
        outlined = nil
        onClear()
    }
}
