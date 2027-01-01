import Foundation
import ImageFlowAgents
import ImageFlowBookCheck
import ImageFlowBookCore

/// What ImageFlow ships for agents that write templates: the reference topics, the examples, and what this version can do. The files are those of the agent skill,
/// which are the ones in docs/ (scripts/docs-topics.mjs).
public struct AgentReference: Sendable {
    private let folder: URL, templateAPI: URL
    /// The folders `skills` and `agents` in the resources of the app.
    public init(skills: URL, agents: URL) {
        folder = skills.appendingPathComponent("imageflow-templates", isDirectory: true)
        templateAPI = agents.appendingPathComponent("template-api.json")
    }

    static let guide = "Start with docs: [\"authoring-workflow\"]. Use docs for topics, includeExamples for examples and includeSource for files; "
        + "such calls return just those, without declarations, unless includeTemplate is true. "
        + "Edit template/ in the workspace. Save book edits with apply_book_changes and verify with check_book."
    /// What this version can do, short: the answer for a new book has to stay small. `templateAPI`: what the template API has.
    private static func capabilities(_ templateAPI: Value) -> Record {
        Record([
            "commands": .bool(true), "dryRun": .bool(true), "batchReferences": .text("$alias"), "sharedUndo": .bool(true), "preview": .list([.text("page"), .text("spread"), .text("picker")]),
            "maxPreviewEdge": .count(ContractLimits.previewEdge), "typescript": .bool(true), "printPreflight": .bool(false), "draftPreview": .bool(true), "contactSheets": .bool(true),
            "fixtures": .record(Record(["cases": .list(FixtureCase.allCases.map { .text(ExactString($0.rawValue)) }), "maxLayouts": .count(FixtureLimits.layouts), "maxFormats": .count(FixtureLimits.formats),
                                 "maxFixturesPerFormat": .count(FixtureLimits.cellsPerFormat), "maxPreviewFixtures": .count(FixtureLimits.previewCells)])),
            "pageAddressing": .bool(true), "pagePairInsertion": .bool(true), "elementInspection": .bool(true), "detailPreviews": .bool(true), "maxContactSheetSpreads": .count(ContractLimits.contactSheetSpreads),
            "templateApi": templateAPI,
            "diagnostics": .text("Codes, locations, measurements and suggested fixes."),
            "draftProtection": .text("An open editor blocks saves that touch its spread or page, book-wide changes and imports (EDIT_IN_PROGRESS). Dry runs and checks read saved inputs."),
            "imports": .text("Copy files to inbox/, then call import_sources. One Undo step."),
            "idempotency": .text("Replay up to 1000 successful requests per open handle. After reopening, the same request returns its retained checkpoint. Find keys with list_book_checkpoints."),
        ])
    }

    struct Summary { let guide: String, capabilities: Record, topics: [GetAuthoringContextResult.Topic] }
    /// The list of topics and what the template API has are written by scripts/docs-topics.mjs, from docs/template-api/topics.json and src/runtime-exports.ts.
    func read() throws -> Summary {
        guard let own = Value(try JSONParser.parse(Data(contentsOf: templateAPI))).record, let api = own["templateApi"] else {
            throw AgentFailure("AUTHORING_FAILED", "This copy of ImageFlow lacks its reference for agents.")
        }
        let topics = try (own["topics"]?.list ?? []).compactMap(\.record).map { topic in
            let id = topic["id"]?.text?.text ?? ""
            let size = try file(of: id).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            return GetAuthoringContextResult.Topic(id: id, title: topic["title"]?.text?.text ?? "", summary: topic["summary"]?.text?.text ?? "", bytes: Double(size))
        }
        return Summary(guide: Self.guide, capabilities: Self.capabilities(api), topics: topics)
    }
    private func file(of topic: String) -> URL { folder.appendingPathComponent("references/\(topic).md") }

    /// The topics asked for in full, each once; nil when none was.
    func docs(_ asked: [GetAuthoringContextArguments.Doc]?) throws -> AgentMap<String>? {
        guard let asked, !asked.isEmpty else { return nil }
        var texts: [(String, String)] = []
        for topic in asked.map(\.rawValue) where !texts.contains(where: { $0.0 == topic }) { texts.append((topic, String(decoding: try Data(contentsOf: file(of: topic)), as: UTF8.self))) }
        return AgentMap(texts)
    }

    /// All examples by name, those asked for with their source. The first line of each says what it shows.
    func examples(_ asked: GetAuthoringContextArguments.IncludeExamples?) throws -> [GetAuthoringContextResult.Example] {
        let folder = self.folder.appendingPathComponent("examples", isDirectory: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".tsx") }.sorted().map { String($0.dropLast(4)) }
        var isAsked: (String) -> Bool = { _ in false }
        switch asked {
        case .bool(let all): isAsked = { _ in all }
        case .list(let wanted):
            var missing: [String] = []
            for name in wanted where !names.contains(name) && !missing.contains(name) { missing.append(name) }
            if !missing.isEmpty { throw AgentFailure("EXAMPLE_NOT_FOUND", "No example named \(missing.joined(separator: ", ")). Examples: \(names.joined(separator: ", ")).") }
            isAsked = wanted.contains
        case nil: break
        }
        return try names.map { name in
            let source = String(decoding: try Data(contentsOf: folder.appendingPathComponent(name + ".tsx")), as: UTF8.self)
            var first = source.prefix { $0 != "\n" }
            if first.hasPrefix("//") { first = first.dropFirst(2).drop { $0.isWhitespace } }
            return GetAuthoringContextResult.Example(name: name, description: String(first), source: isAsked(name) ? source : nil)
        }
    }
}
