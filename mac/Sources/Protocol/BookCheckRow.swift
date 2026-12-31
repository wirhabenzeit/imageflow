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
