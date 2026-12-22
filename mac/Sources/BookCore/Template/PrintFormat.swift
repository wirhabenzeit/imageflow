/// A print format, as far as it decides what may stand where (src/format.ts).
public struct PrintFormat: Sendable {
    public let label: String
    /// Whether two pages face each other in a sheet.
    public let hasFacingPages: Bool
    /// The book opens on a single right page and closes on a single left one.
    public let hasSingleEnds: Bool

    init(_ json: JSON?) throws {
        guard let format = json?.object, let structure = format.object("structure") else { throw TemplateError(problem: "the print format has no structure") }
        label = format.string("label") ?? ""
        hasFacingPages = structure["facingPages"]?.bool != false
        hasSingleEnds = hasFacingPages && structure.string("delivery") == "pages" && structure.string("ends") == "single-pages"
    }
}

/// What a position in the book holds (`PrintSide`): a full spread, a single page at an end of the book, or a page of a
/// book without facing pages.
enum Position: Equatable {
    case spread, end(PageSide), page
    var side: PageSide? { if case .end(let side) = self { return side }; return nil }
    /// As the messages name it.
    var name: String {
        switch self {
        case .spread: return "spread"
        case .page: return "page"
        case .end(let side): return side.rawValue
        }
    }
}

extension PrintFormat {
    /// `spanRequiredAt`: with single ends, the first unit is a single right page and the last a single left one.
    func position(_ index: Int, of count: Int) -> Position {
        if !hasFacingPages { return .page }
        if !hasSingleEnds { return .spread }
        return index == 0 ? .end(.right) : index == count - 1 ? .end(.left) : .spread
    }
    /// `spanFits`: page layouts fit both kinds of format, spread layouts only facing pages.
    func fits(_ span: Span) -> Bool { span == .page || hasFacingPages }

    /// `spanAllowedAt`
    func allows(_ span: Span, sides: [PageSide]?, at index: Int, of count: Int) -> Bool {
        switch position(index, of: count) {
        case .spread: return span == .spread
        case .page: return span == .page
        case .end(let side): return span == .page && sides?.contains(side) ?? true
        }
    }
}
