import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCore

/// The IDs of a book's spreads, as agents name them: in full, or by their start.
struct SpreadIDs: Sendable {
    let all: [ExactString]

    init(all: [ExactString]) { self.all = all }

    init(of book: BookSnapshot) {
        let project = try? JSONParser.parse([UInt8](book.project)).object
        all = (project?.array("spreads")?.items ?? []).compactMap { $0.object?.string("id").map(ExactString.init) }
    }

    /// Operations with every spread they name by its start named in full. What names none is left for the rules to refuse, and a `$ref` is another operation's.
    /// Throws an `AgentFailure` for a start that several spreads share: a change must not guess.
    func completing(_ operations: [AgentValue]) throws -> [AgentValue] {
        try operations.enumerated().map { index, operation in
            guard let fields = operation.value.record else { return operation }
            return AgentValue(.record(try completing(fields, index)))
        }
    }
    private func completing(_ fields: Record, _ index: Int) throws -> Record {
        var fields = fields
        let op = fields["op"]?.text?.text ?? ""
        if let id = fields["spread"]?.text { fields.set("spread", .text(try whole(id, index))) }
        // `after` of a list item names an item.
        if Self.placing.contains(op), let id = fields["after"]?.text { fields.set("after", .text(try whole(id, index))) }
        if op == "swap_content" { for end in ["from", "to"] as [ExactString] { if let place = fields[end]?.record { fields.set(end, .record(try completing(place, index))) } } }
        return fields
    }
    private static let placing: Set<String> = ["insert_spread", "insert_page_pair", "duplicate_spread", "move_spread"]

    private func whole(_ id: ExactString, _ operation: Int) throws -> ExactString {
        guard id.text.utf16.count >= 6, !id.text.hasPrefix("$"), !all.contains(id) else { return id }
        let matches = all.filter { $0.text.starts(withBytesOf: id.text) }
        guard matches.count > 1 else { return matches.first ?? id }
        throw AgentFailure("SPREAD_NOT_FOUND", "Several spreads start with \(id): " + matches.prefix(5).map(\.text).joined(separator: ", ") + ".", ["operationIndex": AgentValue(.number(Double(operation)))])
    }

    /// How many there are, if a change affects them all and there are too many to be worth a list.
    func count(ifAllIn affected: [String]?) -> Double? {
        guard let affected, affected.count > Self.listed, !all.isEmpty else { return nil }
        let named = Set(affected.map(ExactString.init))
        return all.allSatisfy(named.contains) ? Double(affected.count) : nil
    }
    private static let listed = 12
}
