import ImageFlowAgents
import ImageFlowBookCheck
import ImageFlowBookCore

/// The findings that each agent was last given of a book, so that a reply lists only what is new since: `diagnosticsSince` of desktop/authoring-service.ts.
struct ReportedFindings {
    private var known: [(session: String, findings: Set<String>)] = []
    private static let maximumSessions = 64

    /// The findings to list, and how many are left out since this agent has them.
    func news(in findings: [AgentDiagnostic], for session: String) throws -> (listed: [AgentDiagnostic], unchanged: AgentValue?) {
        guard let before = known.last(where: { $0.session == session })?.findings else { return (findings, nil) }
        let keys = try findings.map(Self.key), old = zip(findings, keys).filter { before.contains($1) }.map(\.0)
        guard !old.isEmpty else { return (findings, nil) }
        func count(_ severity: AgentDiagnostic.Severity) -> Value { .number(Double(old.filter { $0.severity == severity }.count)) }
        let resolved = before.subtracting(keys).count
        let notice = "Findings this connection was given before and that are still there are counted, not listed; check_book with include: [\"occurrences\"] lists every finding."
        let unchanged = Record(["errors": count(.error), "warnings": count(.warning), "resolved": resolved > 0 ? .number(Double(resolved)) : nil, "notice": .text(ExactString(notice))])
        return (zip(findings, keys).filter { !before.contains($1) }.map(\.0), AgentValue(.record(unchanged)))
    }
    mutating func remember(_ findings: [AgentDiagnostic], for session: String) throws {
        let keys = Set(try findings.map(Self.key))
        known.removeAll { $0.session == session }
        known.append((session, keys))
        if known.count > Self.maximumSessions { known.removeFirst() }
    }
    /// The time a slow layout took differs in every check: it is the same finding all the same.
    private static func key(_ finding: AgentDiagnostic) throws -> String {
        let all = try AgentValue(encoding: finding)
        guard finding.code == "layout-slow", let fields = all.value.record else { return all.text }
        return AgentValue(.record(Record(["code": fields["code"], "location": fields["location"], "layout": fields["details"]?.record?["layout"]]))).text
    }
}
