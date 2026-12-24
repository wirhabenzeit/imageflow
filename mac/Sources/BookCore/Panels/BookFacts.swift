/// The book as a whole, as the window's title, its export menu and the zoom to print size need it (`bookInfo` of the document
/// service).
public struct BookFacts: Equatable, Sendable {
    public struct Format: Equatable, Sendable {
        public let label: String
        /// Of a sheet with its bleed, in millimetres.
        public let sheetWidth: Double, sheetHeight: Double
    }
    public let title: String
    /// Whether the book has an exterior cover: the one its format brings, or a saved one, which a book keeps in a format that has none.
    public let hasCover: Bool
    /// nil for a format that cannot be printed.
    public let format: Format?
}

extension LiveBook {
    public var facts: BookFacts {
        let format = context.template.format
        return BookFacts(title: title.text, hasCover: context.completed(cover) != nil,
                         format: format.geometry.map { .init(label: format.label, sheetWidth: $0.sheetWidth, sheetHeight: $0.height) })
    }
}
