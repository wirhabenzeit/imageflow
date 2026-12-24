/// What the sheets are called in the list. The label of its layout names a sheet, unless its template has a name for it (`title`), which only a drawn sheet can tell: that comes
/// later than the sheet itself. Until then a sheet keeps the name it had, as long as it has the same layout.
struct SheetNames {
    struct Row: Equatable {
        let id: String
        let layout: String?
        /// Of its layout, or of those of both pages: it tells two sheets shown as pages apart whose right pages differ.
        let label: String
    }
    private var known: [String: (row: Row, name: String)] = [:]
    private var told: (number: Int, names: [String: String])?
    private var listed: (number: Int, rows: [Row]) = (0, [])

    /// The names of the sheets of a book, by its number.
    mutating func names(of rows: [Row], number: Int) -> [String] {
        listed = (number, rows)
        learn()
        return shown
    }
    /// The names that the sheets of a book have, by the ids of the sheets. Whether the sheets listed last are called otherwise now.
    mutating func take(_ names: [String: String], number: Int) -> Bool {
        let before = shown
        told = (number, names)
        learn()
        return shown != before
    }

    private var shown: [String] { listed.rows.map { row in known[row.id].flatMap { $0.row == row ? $0.name : nil } ?? row.label } }
    /// Only names of the very book that is listed say which layout they go with.
    private mutating func learn() {
        guard let told, told.number == listed.number else { return }
        for row in listed.rows { if let name = told.names[row.id] { known[row.id] = (row, name) } }
    }
}
