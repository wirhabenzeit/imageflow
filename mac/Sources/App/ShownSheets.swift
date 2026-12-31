import ImageFlowBook
import ImageFlowBookCore
import ImageFlowMacViews

/// The sheets of a book, as the app knows them at once with every edit.
struct ShownSheets {
    /// `FollowerBook.number`.
    let number: Int
    let revision: BookRevision
    let state: SheetList
    let info: BookInfo
    /// The pages of the sheets, for the arrow keys.
    let pages: PageSteps
    /// The sheets whose pages have a layout each.
    let split: Set<String>
}

/// The facts of the book that the window shows.
struct BookInfo: Equatable {
    let title: String
    let hasCover: Bool
    var formatLabel: String? = nil
    var sheetWidthMM: Double? = nil
    var sheetHeightMM: Double? = nil
}

extension BookInfo {
    init(_ facts: BookFacts) {
        self.init(title: facts.title, hasCover: facts.hasCover, formatLabel: facts.format?.label, sheetWidthMM: facts.format?.sheetWidth, sheetHeightMM: facts.format?.sheetHeight)
    }
}
