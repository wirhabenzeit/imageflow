import ImageFlowAgents
import ImageFlowBookCheck
import ImageFlowBookCore

/// The findings that each agent was last given of a book, so that a reply lists only what is new since: `diagnosticsSince` of desktop/authoring-service.ts.
struct ReportedFindings {
    private var known: [(session: String, findings: Set<String>)] = []
    private static let maximumSessions = 64
    /// Of the fixtures an agent had drawn: by its session and what it asked for.
    private var ofFixtures: [(session: String, asked: String, findings: Set<String>)] = []

    /// The findings to list, and how many are left out since this agent has them.
    func news(in findings: [AgentDiagnostic], for session: String) throws -> (listed: [AgentDiagnostic], unchanged: AgentValue?) {
        guard let before = known.last(where: { $0.session == session })?.findings else { return (findings, nil) }
        let keys = try findings.map(Self.key), old = zip(findings, keys).filter { before.contains($1) }.map(\.0)
        guard !old.isEmpty else { return (findings, nil) }
        let notice = "Findings this connection was given before and that are still there are counted, not listed; check_book with include: [\"occurrences\"] lists every finding."
        let unchanged = Self.unchanged(old.map(\.severity.rawValue), resolved: before.subtracting(keys).count, notice)
        return (zip(findings, keys).filter { !before.contains($1) }.map(\.0), AgentValue(.record(unchanged)))
    }
    private static func unchanged(_ severities: [String], resolved: Int, _ notice: String) -> Record {
        func count(_ severity: String) -> Value { .number(Double(severities.filter { $0 == severity }.count)) }
        return Record(["errors": count("error"), "warnings": count("warning"), "resolved": resolved > 0 ? .number(Double(resolved)) : nil, "notice": .text(ExactString(notice))])
    }

    /// `report`, whose findings are all there, with those to list: what the same fixtures did not have when this agent last had them drawn, such as before its edit of the template.
    mutating func fixtures(_ report: AgentMap<AgentValue>, of asked: CheckBookArguments.Fixtures, for session: String, listsAll: Bool) throws -> AgentMap<AgentValue> {
        guard var fields = AgentValue(.record(Record.of(report.entries.map { ($0.key, $0.value.value) }))).value.record else { return report }
        // The image shows other cells of the same fixtures.
        var request = asked
        request.preview = nil
        let name = try AgentValue(encoding: request).text, findings = fields.list("diagnostics"), keys = findings.map { AgentValue($0).text }
        let known = ofFixtures.last { $0.session == session && $0.asked == name }?.findings
        var listed = findings
        if let known, !listsAll {
            let old = zip(findings, keys).filter { known.contains($1) }.map(\.0), resolved = known.subtracting(keys).count
            listed = zip(findings, keys).filter { !known.contains($1) }.map(\.0)
            let notice = "Compared with this connection's last check of the same fixtures: findings that are still there are counted, not listed; include: [\"occurrences\"] lists every finding."
            fields.set("diagnosticsUnchanged", .record(Self.unchanged(old.compactMap { $0.record?.string("severity") }, resolved: resolved, notice)))
        }
        let given = Array(listed.prefix(FixtureLimits.diagnostics)), givenKeys = Set(given.map { AgentValue($0).text })
        fields.set("diagnostics", .list(given))
        fields.set("diagnosticsTruncated", .bool(listed.count > FixtureLimits.diagnostics))
        ofFixtures.removeAll { $0.session == session && $0.asked == name }
        // One that was left out for the limit is still news.
        ofFixtures.append((session, name, Set(keys).intersection(givenKeys.union(known ?? []))))
        if ofFixtures.count > Self.maximumSessions { ofFixtures.removeFirst() }
        return AgentMap(fields.entries.map { ($0.key.text, AgentValue($0.value)) })
    }
    mutating func remember(_ findings: [AgentDiagnostic], for session: String) throws {
        let keys = Set(try findings.map(Self.key))
        known.removeAll { $0.session == session }
        known.append((session, keys))
        if known.count > Self.maximumSessions { known.removeFirst() }
    }
    /// The time a slow layout took differs in every check, and the pages of a spread when one is put in before it: it is the same finding all the same.
    private static func key(_ finding: AgentDiagnostic) throws -> String {
        var finding = finding
        if finding.location?.spread != nil { finding.location?.where = nil }
        let all = try AgentValue(encoding: finding)
        guard finding.code == "layout-slow", let fields = all.value.record else { return all.text }
        return AgentValue(.record(Record(["code": fields["code"], "location": fields["location"], "layout": fields["details"]?.record?["layout"]]))).text
    }
}
