/// What the sheets are called in the list. The label of its layout names a sheet, unless its template has a name for it (`title`), which only the page can tell: that comes
/// later than the sheet itself. Until then a sheet keeps the name it had, as long as it has the same layout.
public struct SheetNames {
    public struct Row: Equatable {
        public let id: String
        public let layout: String?
        /// Of its layout, or of those of both pages: it tells two sheets shown as pages apart whose right pages differ.
        public let label: String

        public init(id: String, layout: String?, label: String) {
            self.id = id
            self.layout = layout
            self.label = label
        }
    }
    private var known: [String: (row: Row, name: String)] = [:]
    private var told: (revision: String, names: [String: String])?
    private var listed: (revision: String, rows: [Row]) = ("", [])

    public init() {}

    /// The names of the sheets of a book, by its revision.
    public mutating func names(of rows: [Row], revision: String) -> [String] {
        listed = (revision, rows)
        learn()
        return shown
    }
    /// The names that the sheets of a book have, by the ids of the sheets; one that is not among them could not be named, and keeps what it has. Whether the sheets listed last are called otherwise now.
    public mutating func take(_ names: [String: String], revision: String) -> Bool {
        let before = shown
        told = (revision, names)
        learn()
        return shown != before
    }

    private var shown: [String] { listed.rows.map { row in known[row.id].flatMap { $0.row == row ? $0.name : nil } ?? row.label } }
    /// Only names of the very book that is listed say which layout they go with.
    private mutating func learn() {
        guard let told, told.revision == listed.revision else { return }
        for row in listed.rows { if let name = told.names[row.id] { known[row.id] = (row, name) } }
    }
}
