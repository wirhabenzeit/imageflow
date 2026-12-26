import Foundation
import ImageFlowBookCore

/// `project.json` and `photos.json` of a new book (`createBook` of desktop/main.ts).
enum NewBookDocuments {
    static func of(_ declared: DeclaredTemplate, hash: String, title: String, withOpeningSpreads: Bool) -> [String: Data] {
        let firstLayout = declared.template.layouts.keys.first
        let spreads = withOpeningSpreads ? declared.openings.compactMap(\.record).map { spread($0, firstLayout) } : []
        let project = Record([
            // Sheets shown as pages came with format 2.
            "schemaVersion": .number(spreads.contains { $0["pages"] != nil } ? 2 : 1), "title": .text(ExactString(title)),
            "template": .record(Record(["id": .text(ExactString(declared.template.id)), "version": .text(ExactString(declared.template.version)), "hash": .text(ExactString(hash))])),
            "params": .record(Record()), "texts": .record(Record()), "files": .record(Record()), "spreads": .list(spreads.map(Value.record)),
        ])
        return ["project.json": Data(JSONText.file(project)), "photos.json": Data("{}\n".utf8)]
    }

    /// `openingSpreadStates` of src/editing.ts.
    private static func spread(_ entry: Record, _ firstLayout: String?) -> Record {
        func new(_ definition: Value?) -> Record {
            Record(["id": .text(ExactString(UUID().uuidString.lowercased())), "definition": definition, "params": .record(Record()), "boxes": .record(Record()), "elements": .record(Record())])
        }
        guard let pages = entry["pages"]?.record else {
            var state = new(entry["layout"])
            state.set("params", entry["params"] ?? .record(Record()))
            return state
        }
        // A sheet of two pages needs a layout of its own all the same, which is not shown.
        var state = new(pages["left"]?.record?["layout"] ?? pages["right"]?.record?["layout"] ?? firstLayout.map { .text(ExactString($0)) }), sides = Record()
        for side in pages.entries {
            guard let page = side.value.record else { continue }
            sides.set(side.key, .record(Record(["definition": page["layout"], "params": page["params"] ?? .record(Record()), "boxes": .record(Record()), "elements": .record(Record())])))
        }
        state.set("split", .bool(true))
        state.set("pages", .record(sides))
        return state
    }
}
