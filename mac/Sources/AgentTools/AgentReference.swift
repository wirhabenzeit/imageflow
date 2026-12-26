import Foundation
import ImageFlowAgents
import ImageFlowBookCore

/// What ImageFlow ships for agents that write templates: the reference topics, the examples, and what this version can do. The files are those of the agent skill,
/// which are the ones in docs/ (scripts/docs-topics.mjs).
public struct AgentReference: Sendable {
    private let folder: URL, summary: URL
    /// The code that says what a check draws and finds (`CheckScript`).
    let checks: URL
    /// The folders `skills` and `agents` in the resources of the app.
    public init(skills: URL, agents: URL) {
        folder = skills.appendingPathComponent("imageflow-templates", isDirectory: true)
        summary = agents.appendingPathComponent("mcp-context.json")
        checks = agents.appendingPathComponent("agent-checks.js")
    }

    /// Written by scripts/generate-mcp-contract.mjs from src/authoring-context.ts.
    struct Summary { let guide: String, capabilities: Record, topics: [GetAuthoringContextResult.Topic] }
    func read() throws -> Summary {
        guard let own = Value(try JSONParser.parse(Data(contentsOf: summary))).record, let guide = own["guide"]?.text, let capabilities = own["capabilities"]?.record else {
            throw AgentFailure("AUTHORING_FAILED", "This copy of ImageFlow lacks its reference for agents.")
        }
        let topics = try (own["topics"]?.list ?? []).compactMap(\.record).map { topic in
            let id = topic["id"]?.text?.text ?? ""
            let size = try file(of: id).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            return GetAuthoringContextResult.Topic(id: id, title: topic["title"]?.text?.text ?? "", summary: topic["summary"]?.text?.text ?? "", bytes: Double(size))
        }
        return Summary(guide: guide.text, capabilities: capabilities, topics: topics)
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
