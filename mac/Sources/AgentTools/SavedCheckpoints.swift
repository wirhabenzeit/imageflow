import CryptoKit
import Foundation
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing

/// What a write request is known by, also after the book was closed: in the answer, and in the history of saves.
struct RequestRecord: Sendable {
    let tool: AgentTool, key: String, fingerprint: String
    /// The connected agent.
    let client: AgentCaller

    init(_ tool: AgentTool, key: String, _ arguments: Value, _ client: AgentCaller) {
        (self.tool, self.key, self.client) = (tool, key, client)
        fingerprint = Self.fingerprint(tool.rawValue, arguments)
    }

    /// `requestFingerprint` of desktop/authoring-service.ts.
    static func fingerprint(_ tool: String, _ arguments: Value) -> String {
        let kept = (arguments.record ?? Record()).removing(["project"]).removing(["idempotencyKey"]).removing(["dryRun"])
        let request = AgentFailure.record([("arguments", .record(kept)), ("tool", .text(ExactString(tool)))])
        return SHA256.hash(data: JSONText.compact(sorted(.record(request)))).map { String(format: "%02x", $0) }.joined()
    }
    private static func sorted(_ value: Value) -> Value {
        switch value {
        case .list(let items): return .list(items.map(sorted))
        case .record(let record):
            // As JavaScript sorts: by UTF-16 units.
            let entries = record.entries.sorted { $0.key.text.utf16.lexicographicallyPrecedes($1.key.text.utf16) }
            return .record(AgentFailure.record(entries.map { ($0.key, sorted($0.value)) }))
        default: return value
        }
    }

    /// What a line of the history has under `mcp`. The lists are cut so that a line stays below the 64 KiB Electron reads: `checkpointLine` of desktop/persistence.ts.
    /// `sources`: of an import or a new name, which have those and nothing else.
    func saved(_ report: EditReport, sources: [String]? = nil) -> Data {
        let changes = report.messages.map { Self.cut($0, 300) }
        var limit = 200
        var isCut = max(changes.count, report.affectedSpreads.count, report.references.count) > limit
        while true {
            var fields: [(ExactString, Value)] = [("tool", .text(ExactString(tool.rawValue))), ("idempotencyKey", .text(ExactString(key))), ("requestFingerprint", .text(ExactString(fingerprint))),
                                                  ("session", .text(ExactString(client.session))), ("client", .text(ExactString(Self.cut(client.name, 120))))]
            if let sources {
                fields.append(("sources", .list(sources.map { .text(ExactString($0)) })))
                return Data(JSONText.compact(.record(AgentFailure.record(fields))))
            }
            fields.append(("changes", .list(changes.prefix(limit).map { .text(ExactString($0)) })))
            fields.append(("affectedSpreads", .list(report.affectedSpreads.prefix(limit).map { .text(ExactString($0)) })))
            fields.append(("references", .record(AgentFailure.record(report.references.prefix(limit).map { (ExactString($0.name), .text(ExactString($0.spread))) }))))
            if report.affectsCover { fields.append(("affectedCover", .bool(true))) }
            if isCut { fields.append(("truncated", .bool(true))) }
            let bytes = JSONText.compact(.record(AgentFailure.record(fields)))
            // The rest of a line has at most 2 KiB.
            if bytes.count <= 62 << 10 || limit == 0 { return Data(bytes) }
            (limit, isCut) = (limit / 2, true)
        }
    }
    private static func cut(_ text: String, _ length: Int) -> String {
        var text = String(text.prefix(length))
        while text.utf16.count > length { text.removeLast() }
        return text
    }
}

/// The history of a book's saves, read: `readSaveLedger` of desktop/persistence.ts, and what `list_book_checkpoints` says of it.
struct SavedCheckpoints {
    struct Checkpoint {
        let id: String, time: String, origin: ListBookCheckpointsResult.Checkpoint.Origin, label: String
        /// Of project.json and photos.json.
        let before: [String], after: [String]
        let mcp: Record?, pull: Record?

        init?(_ line: Data) {
            guard let json = try? JSONParser.parse(line), let fields = Value(json).record, fields["version"] == .number(1) else { return nil }
            guard let id = fields["checkpoint"]?.text?.text, let time = fields["time"]?.text?.text, let label = fields["label"]?.text?.text else { return nil }
            guard let origin = (fields["origin"]?.text?.text).flatMap(ListBookCheckpointsResult.Checkpoint.Origin.init), let manifests = fields["manifests"]?.record else { return nil }
            func digests(_ side: ExactString) -> [String] { SavedCheckpoints.manifests.compactMap { manifests[ExactString($0)]?.record?[side]?.text?.text } }
            (self.id, self.time, self.origin, self.label) = (id, time, origin, label)
            (before, after, mcp, pull) = (digests("before"), digests("after"), fields["mcp"]?.record, fields["pull"]?.record)
            guard UUID(uuidString: id) != nil, before.count == 2, after.count == 2, mcp == nil || ["tool", "idempotencyKey", "requestFingerprint", "session"].allSatisfy({ mcp?[$0]?.text != nil }) else { return nil }
        }
        var key: String? { mcp?["idempotencyKey"]?.text?.text }
        func texts(_ name: ExactString) -> [String] { mcp?[name]?.list?.compactMap { $0.text?.text } ?? [] }
    }
    static let manifests = ["project.json", "photos.json"]

    /// The oldest first.
    private(set) var all: [Checkpoint] = []
    /// Lines nobody can read, such as one that was cut off by a crash.
    private var unreadable = 0
    private let now: [String?]

    init(_ history: SavedHistory) {
        now = [history.project, history.photos]
        for line in history.lines.split(separator: 0x0A) {
            if let checkpoint = Checkpoint(Data(line)) { all.append(checkpoint) } else { unreadable += 1 }
        }
    }
    /// The newest save that was asked for with this key.
    func last(with key: String) -> Checkpoint? { all.last { $0.key == key } }

    /// Which manifests are others than this save left them: something else than this list knows of has changed them.
    private static func changed(since save: Checkpoint?, _ digests: [String?]) -> [String] {
        guard let save else { return [] }
        return manifests.indices.filter { save.after[$0] != digests[$0] }.map { manifests[$0] }
    }

    func list(_ asked: ListBookCheckpointsArguments) throws -> ListBookCheckpointsResult {
        let matching = Array(all.indices.filter { asked.idempotencyKey == nil || all[$0].key == asked.idempotencyKey }.reversed())
        var start = 0
        if let cursor = asked.cursor {
            guard let at = matching.firstIndex(where: { all[$0].id == cursor }) else { throw AgentFailure("CURSOR_EXPIRED", "That checkpoint is no longer retained. List again without cursor.") }
            start = at + 1
        }
        let page = matching.dropFirst(start).prefix(asked.limit)
        let isWhole = asked.idempotencyKey != nil || asked.include?.contains(.changes) == true
        let shown = try page.map { at -> ListBookCheckpointsResult.Checkpoint in
            let outside = Self.changed(since: at > 0 ? all[at - 1] : nil, all[at].before)
            return try Self.view(all[at], outside, isWhole: isWhole)
        }
        let isMore = start + asked.limit < matching.count
        var result = ListBookCheckpointsResult(project: asked.project, checkpoints: shown, nextCursor: isMore ? shown.last?.checkpointId : nil,
                                               changedOutsideSinceLatest: Self.changed(since: all.last, now), retained: Double(all.count), oldest: all.first.map { .value($0.time) } ?? .null)
        if unreadable > 0 { result.unreadable = Double(unreadable) }
        if asked.idempotencyKey != nil, matching.isEmpty {
            let notice = "No retained checkpoint has this idempotencyKey. That does not show the request failed; inspect the book before submitting another edit."
            result.more = ["notice": AgentValue(.text(ExactString(notice)))]
        }
        return result
    }

    /// `checkpointView` of desktop/authoring-service.ts. `isWhole`: with what an agent's save changed, and not only how much.
    private static func view(_ save: Checkpoint, _ outside: [String], isWhole: Bool) throws -> ListBookCheckpointsResult.Checkpoint {
        let files = save.pull?["files"]?.list?.compactMap { $0.text?.text } ?? []
        let changed = manifests.indices.filter { save.before[$0] != save.after[$0] }.map { manifests[$0] } + files
        var view = ListBookCheckpointsResult.Checkpoint(checkpointId: save.id, time: save.time, origin: save.origin, label: save.label, changed: changed)
        if !outside.isEmpty { view.changedOutsideBefore = outside }
        if let pull = save.pull { view.more = ["pull": AgentValue(.record(pull))] }
        guard var mcp = save.mcp else { return view }
        if !isWhole {
            for (list, count) in [("changes", "changeCount"), ("affectedSpreads", "affectedSpreadCount"), ("sources", "sourceCount")] as [(ExactString, ExactString)] {
                guard let items = mcp[list]?.list else { continue }
                mcp = mcp.removing([list])
                mcp.set(count, .number(Double(items.count)))
            }
            mcp = mcp.removing(["references"])
        }
        view.mcp = try AgentValue(.record(mcp)).decoded()
        return view
    }
}
