import Foundation
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowPageChannel

extension EditRequest.StaleRule {
    /// How an edit of the page meets a book that is newer than the page's (`requestEdit` of src/page-protocol.ts). Undo is of whatever came last. An edit says what the
    /// page showed, and may mean another box than there is now, unless what changed since is elsewhere, or the page says what it means. nil for an expectation that says
    /// nothing a book could hold.
    public init?(_ request: AppAsksRequestEdit) {
        guard request.history == nil else { self = .apply; return }
        guard let basis = request.expects else { self = .applyBeside; return }
        var values: [EditRequest.Expectation.Held] = []
        for held in basis.values ?? [] {
            var value: Value?
            if let text = held.value {
                guard let json = try? JSONParser.parse(text) else { return nil }
                value = Value(json)
            }
            switch (held.parameter, held.photo, held.field) {
            case (let path?, nil, nil): values.append(.parameter(path, value))
            case (nil, let photo?, let field?): values.append(.photo(ExactString(photo), field: ExactString(field), value))
            default: return nil
            }
        }
        var page: PageSide?
        if let side = basis.page {
            guard let known = PageSide(rawValue: side) else { return nil }
            page = known
        }
        let box = basis.box.map { box in
            let source = box.source.map { ExactString($0) }
            return box.kind == "text" ? EditRequest.Expectation.Box(ExactString(box.id), text: source) : .init(ExactString(box.id), photo: source)
        }
        self = .applyIf(.init(sheet: ExactString(basis.sheet), page: page, layout: ExactString(basis.layout), box: box, values: values))
    }
}
