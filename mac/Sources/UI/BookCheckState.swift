import CoreGraphics
import Foundation
import Observation

/// One problem of the book with every place it occurs at, as src/check-panel.ts makes it from the shared grouping (src/issue-groups.ts).
public struct BookCheckRow: Decodable, Equatable, Sendable {
    /// `info` is only good to know: it is listed last and counted nowhere.
    public enum Level: String, Decodable, Sendable { case error, warning, info }

    /// The photo, text or file a place is about, under its name.
    public struct Source: Decodable, Equatable, Sendable {
        public var kind: String, id: String, name: String
        public init(kind: String, id: String, name: String) { (self.kind, self.id, self.name) = (kind, id, name) }
    }

    public struct Item: Decodable, Equatable, Sendable {
        /// Which finding it is, across checks: not its place in the list.
        public var key: String
        public var spread: String?, cover: Bool?, page: String?, box: String?, element: String?
        public var source: Source?
        /// What tells this place from the others of its row: "170 ppi, needs 180".
        public var text: String?
        /// What Copy Message puts on the clipboard.
        public var copy: String
        /// The line of the template that is at fault, where it could be told.
        public var path: String?, line: Int?, column: Int?

        public init(key: String, spread: String? = nil, cover: Bool? = nil, page: String? = nil, box: String? = nil, element: String? = nil,
                    source: Source? = nil, text: String? = nil, copy: String = "", path: String? = nil, line: Int? = nil, column: Int? = nil) {
            (self.key, self.spread, self.cover, self.page, self.box, self.element) = (key, spread, cover, page, box, element)
            (self.source, self.text, self.copy, self.path, self.line, self.column) = (source, text, copy, path, line, column)
        }

        /// The sheet it is on: a spread's ID, or ".cover".
        public var target: String? { cover == true ? ".cover" : spread }
        /// "template/index.tsx:12:5"
        public var file: String? { path.map { ([$0] + [line, column].compactMap { $0.map(String.init) }).joined(separator: ":") } }
    }

    public var key: String
    public var level: Level
    public var title: String
    public var detail: String?, fix: String?
    public var messages: [String]
    /// Why originals are elsewhere (src/away-originals.ts).
    public var away: String?
    /// The title of such a row when only one sheet's places are listed, by sheet.
    public var scoped: [String: String]?
    public var items: [Item]

    public init(key: String, level: Level, title: String, detail: String? = nil, fix: String? = nil, messages: [String] = [],
                away: String? = nil, scoped: [String: String]? = nil, items: [Item]) {
        (self.key, self.level, self.title, self.detail, self.fix) = (key, level, title, detail, fix)
        (self.messages, self.away, self.scoped, self.items) = (messages, away, scoped, items)
    }

    /// What an opened row says before its places: the message, if the row has just one, what it means and what to do.
    public var sentence: String { [messages.count == 1 ? messages[0] : nil, detail, fix].compactMap { $0 }.joined(separator: " ") }
    /// A problem without places or words of its own has nothing to open.
    public var opens: Bool { items.contains { $0.target != nil || $0.source != nil || $0.file != nil } || detail != nil || fix != nil || !messages.isEmpty }
    /// Whether an opened row lists its places: not where the one there is says nothing.
    public var listsPlaces: Bool {
        guard items.count == 1, let item = items.first else { return true }
        return item.target != nil || item.source != nil || item.file != nil || messages.count > 1
    }
    /// Whether Locate Folder… may help: the originals are on another Mac, or printed from their copies.
    public var canBeLocated: Bool { away == "other-mac" || away == "mirror" }
}

extension BookCheckRow {
    /// A finding the app made itself, of a book that no page has drawn: a template that does not compile, say.
    public struct Plain: Sendable {
        public var level: Level, code: String?, message: String, fix: String?
        public var places: [Item]
        public init(level: Level, code: String?, message: String, fix: String? = nil, places: [Item] = []) {
            (self.level, self.code, self.message, self.fix, self.places) = (level, code, message, fix, places)
        }
    }

    /// Rows of such findings, one per problem, worded as src/issue-groups.ts words a problem it has no text for.
    public static func grouped(_ findings: [Plain]) -> [BookCheckRow] {
        var rows: [BookCheckRow] = []
        for (number, finding) in findings.enumerated() {
            let title = finding.code.map { code in
                let words = code.replacingOccurrences(of: "template:", with: "").replacingOccurrences(of: "-", with: " ")
                return words.prefix(1).uppercased() + words.dropFirst()
            } ?? String(finding.message.hasSuffix(".") ? finding.message.dropLast() : finding.message[...])
            let key = "\(finding.level.rawValue) \(finding.code ?? finding.message)"
            let places = finding.places.isEmpty ? [Item(key: "")] : finding.places
            let items = places.enumerated().map { index, place in
                var item = place
                item.key = "\(key) \(number) \(index)"
                item.text = finding.message
                item.copy = finding.message + (item.file.map { " (\($0))" } ?? "")
                return item
            }
            if let at = rows.firstIndex(where: { $0.key == key }) {
                rows[at].items += items
                if !rows[at].messages.contains(finding.message) { rows[at].messages.append(finding.message) }
            } else {
                rows.append(BookCheckRow(key: key, level: finding.level, title: title, fix: finding.fix, messages: [finding.message], items: items))
            }
        }
        // A message that the row says once is not said again at each place.
        for index in rows.indices where rows[index].messages.count < 2 {
            for item in rows[index].items.indices { rows[index].items[item].text = nil }
        }
        return rows.sorted { $0.level.rank < $1.level.rank }
    }
}

extension BookCheckRow.Level {
    fileprivate var rank: Int { self == .error ? 0 : self == .warning ? 1 : 2 }
}

extension Array where Element == BookCheckRow {
    /// These rows, of an export, with what it says nothing of from an `earlier` check of the same book: the places on the cover, and
    /// the template's type errors, which have a line and no spread.
    public func keeping(_ earlier: [BookCheckRow]) -> [BookCheckRow] {
        var rows = self
        for var row in earlier {
            row.items = row.items.filter { $0.cover == true || ($0.path != nil && $0.spread == nil) }
            if row.items.isEmpty { continue }
            guard let at = rows.firstIndex(where: { $0.key == row.key }) else { rows.append(row); continue }
            rows[at].items += row.items.filter { item in !rows[at].items.contains { $0.key == item.key } }
        }
        let rank = { (level: BookCheckRow.Level) in level == .error ? 0 : level == .warning ? 1 : 2 }
        // Stable: rows of one level stay in their order.
        return rows.enumerated().sorted { (rank($0.element.level), $0.offset) < (rank($1.element.level), $1.offset) }.map(\.element)
    }
    /// Every place of the rows of one level: what the badge and the heading count.
    public func count(_ level: BookCheckRow.Level) -> Int { reduce(0) { $0 + ($1.level == level ? $1.items.count : 0) } }
    /// The sheets with an error or a warning, by their IDs, and the worse of the two: what their dots show.
    public var marks: [String: BookCheckRow.Level] {
        var found: [String: BookCheckRow.Level] = [:]
        for row in self where row.level != .info {
            for sheet in row.items.compactMap(\.target) where found[sheet] != .error { found[sheet] = row.level }
        }
        return found
    }
    /// "2 errors · 3 warnings", or "No issues".
    public var countsText: String {
        let parts = [(count(.error), "error"), (count(.warning), "warning")].compactMap { number, word in number > 0 ? "\(number) \(word)\(number == 1 ? "" : "s")" : nil }
        return parts.isEmpty ? "No issues" : parts.joined(separator: " · ")
    }
}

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
