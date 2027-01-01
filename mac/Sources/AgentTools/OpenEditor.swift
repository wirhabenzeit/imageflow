import ImageFlowAgents
import ImageFlowBookCheck
import ImageFlowBookCore
import ImageFlowEditing

/// What the window of a book says when an agent wants to edit it.
public enum WindowState: Sendable {
    case free
    /// With something that ends by itself.
    case busy(String)
    case editing(OpenEditor)
}

/// Where the user is in the middle of an edit: `ActiveBookEditor` of src/desktop.ts.
public struct OpenEditor: Equatable, Sendable {
    public let label: String
    /// The spread or the cover (`.cover`), and which of its pages; nil for an editor that is about no sheet, or no known one.
    public let spread: String?, page: String?
    public let field: String?
    public init(label: String, spread: String? = nil, page: String? = nil, field: String? = nil) { (self.label, self.spread, self.page, self.field) = (label, spread, page, field) }

    /// A crop shows the photo of its box as it will be, so nothing goes on beside it.
    private var keepsBook: Bool { spread == nil || label == "crop editor" }
    private var isOnCover: Bool { spread == EditFootprint.cover }

    /// `agentLease` of desktop/document-session.ts.
    var failure: AgentFailure {
        var place = field.map { " for " + $0 } ?? ""
        if isOnCover { place += " on the cover" } else if let spread { place += " on spread " + spread + (page.map { " (\($0) page)" } ?? "") }
        let kept = isOnCover ? "the cover" : page != nil ? "that page" : "that spread"
        let meanwhile = keepsBook ? "Nothing can be saved while it is open."
            : "Changes that leave \(kept) and book-wide settings alone (no title, format, document parameters, photo metadata, or inserting, moving or removing spreads) can be saved meanwhile."
        let fields: [(String, String?)] = [("label", label), ("spread", spread), ("page", page), ("field", field)]
        let editor = Record(fields.compactMap { key, value in value.map { (ExactString(key), Value.string($0)) } })
        return AgentFailure("EDIT_IN_PROGRESS", "Finish editing in ImageFlow (\(label)\(place)), then retry. No changes were made. " + meanwhile, ["activeEditor": .record(editor)])
    }

    func allows(_ footprint: EditFootprint) -> Bool {
        guard !keepsBook, case .sheets(let sheets) = footprint else { return false }
        return sheets.allSatisfy { sheet in
            if sheet.spread != spread { return true }
            guard let other = sheet.page, let page else { return false }
            return other != page
        }
    }
}

/// What a batch changes, as far as an open editor is concerned. Whatever is not known to stay on its sheet is the whole book.
enum EditFootprint: Equatable {
    struct Sheet: Equatable { let spread: String, page: String? }
    case book
    case sheets([Sheet])

    static let cover = coverID.text
    init(_ operations: [EditOperation]) {
        self = .book
        var sheets: [Sheet] = []
        for operation in operations {
            guard let places = Self.places(operation) else { return }
            for (sheet, page) in places {
                // A spread that the batch itself adds.
                if sheet.text.hasPrefix("$") { return }
                sheets.append(Sheet(spread: sheet.text, page: page?.rawValue))
            }
        }
        if !sheets.isEmpty { self = .sheets(sheets) }
    }
    /// nil for an operation that may change more than these.
    private static func places(_ operation: EditOperation) -> [(ExactString, PageSide?)]? {
        switch operation {
        case .setParameter(let at, _), .resetParameter(let at), .insertListItem(_, let at, _), .updateListItem(_, let at, _), .removeListItem(_, let at), .moveListItem(_, let at, _): at.sheet.map { [($0, at.page)] }
        case .clearPage(let spread, let page): [(spread, page)]
        case .swapPages(let spread): [(spread, nil)]
        case .switchLayout(let sheet, let page, _): [(sheet, page)]
        case .assignSource(_, let at), .clearBox(let at), .setCrop(let at, _, _, _), .turnPhoto(let at, _): [(at.sheet, at.page)]
        case .swapContent(let one, let other): [(one.sheet, one.page), (other.sheet, other.page)]
        default: nil
        }
    }
}
