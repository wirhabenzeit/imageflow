import ImageFlowAgents
import ImageFlowBookCore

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
        let editor = AgentFailure.record(fields.compactMap { key, value in value.map { (ExactString(key), Value.text(ExactString($0))) } })
        return AgentFailure("EDIT_IN_PROGRESS", "Finish editing in ImageFlow (\(label)\(place)), then retry. No changes were made. " + meanwhile, ["activeEditor": AgentValue(.record(editor))])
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

/// What a batch changes, as far as an open editor is concerned: `agentFootprint` of src/agent-footprint.ts. Whatever is not known to stay on its sheet is the whole book.
enum EditFootprint: Equatable {
    struct Sheet: Equatable { let spread: String, page: String? }
    case book
    case sheets([Sheet])

    static let cover = ".cover"
    private static let local: Set<String> = ["clear_page", "swap_pages", "switch_layout", "assign_source", "clear_box", "set_crop", "turn_photo"]
    private static let parameters: Set<String> = ["set_parameter", "reset_parameter", "insert_list_item", "update_list_item", "remove_list_item", "move_list_item"]

    init(_ operations: [Value]) {
        self = .book
        var sheets: [Sheet] = []
        for operation in operations {
            guard let fields = operation.record, let name = fields["op"]?.text?.text else { return }
            let places: [Record?]
            if name == "swap_content" { places = [fields["from"]?.record, fields["to"]?.record] }
            else if Self.local.contains(name) || Self.parameters.contains(name) && fields["scope"]?.text != "document" { places = [fields] } else { return }
            for place in places {
                guard let sheet = place.flatMap(Self.sheet) else { return }
                sheets.append(sheet)
            }
        }
        if !sheets.isEmpty { self = .sheets(sheets) }
    }
    /// nil for a place that is none, or a spread the batch itself adds (`$name`).
    private static func sheet(_ place: Record) -> Sheet? {
        if place["spread"] == nil, place["page"] == nil, place["cover"]?.isTrue == true || place["scope"]?.text == "cover" { return Sheet(spread: cover, page: nil) }
        guard let spread = place["spread"]?.text?.text, !spread.isEmpty, !spread.hasPrefix("$") else { return nil }
        guard let page = place["page"] else { return Sheet(spread: spread, page: nil) }
        guard let side = page.text?.text, side == "left" || side == "right" else { return nil }
        return Sheet(spread: spread, page: side)
    }
}
