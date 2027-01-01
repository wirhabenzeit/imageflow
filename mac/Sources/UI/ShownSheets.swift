import ImageFlowBook
import ImageFlowBookCore

/// The sheets of a book, as the app knows them at once with every edit. `BookWorkspace` has those that a window shows.
public struct ShownSheets: Sendable {
    /// `FollowerBook.number`.
    public let number: Int
    public let revision: BookRevision
    public let state: SheetList
    public let info: BookInfo
    /// The pages of the sheets, for the arrow keys.
    public let pages: PageSteps
    /// The sheets whose pages have a layout each.
    public let split: Set<String>

    public init(number: Int, revision: BookRevision, state: SheetList, info: BookInfo, pages: PageSteps, split: Set<String>) {
        (self.number, self.revision, self.state, self.info, self.pages, self.split) = (number, revision, state, info, pages, split)
    }
}

/// What a window has drawn of one sheet.
public struct SheetPreviewState: Equatable, Sendable {
    /// Where the newest drawing of the book has the sheet; empty for one it does not have.
    public var url = ""
    /// The preview is out of date after an edit, or owes pictures that its template draws. Page numbers and what a template draws can depend on the sheet's place, so that also concerns others than the edited one.
    public var isDirty = false
    /// It lacks a picture that the template draws, or shows that one failed: not one to keep for the next launch.
    public var lacksPictures = false
}

/// The facts of the book that the window shows.
public struct BookInfo: Equatable, Sendable {
    public let title: String
    public let hasCover: Bool
    public var formatLabel: String?
    public var sheetWidthMM: Double?
    public var sheetHeightMM: Double?

    public init(title: String, hasCover: Bool, formatLabel: String? = nil, sheetWidthMM: Double? = nil, sheetHeightMM: Double? = nil) {
        (self.title, self.hasCover, self.formatLabel, self.sheetWidthMM, self.sheetHeightMM) = (title, hasCover, formatLabel, sheetWidthMM, sheetHeightMM)
    }
    public init(_ facts: BookFacts) {
        self.init(title: facts.title, hasCover: facts.hasCover, formatLabel: facts.format?.label, sheetWidthMM: facts.format?.sheetWidth, sheetHeightMM: facts.format?.sheetHeight)
    }
}
