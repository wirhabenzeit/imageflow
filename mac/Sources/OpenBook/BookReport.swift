import ImageFlowPageChannel
import ImageFlowUI

// MARK: - How a finding reads and counts

extension FindingPlace {
    /// How the place reads in the list: "Pages 16–17 · Full-bleed photo · right page".
    public var text: String {
        var parts: [String] = []
        if let place, !place.isEmpty { parts.append(place) } else if cover == true { parts.append("Cover") }
        if let page, !page.isEmpty { parts.append("\(page) page") }
        return parts.joined(separator: " · ")
    }
}

extension CheckFinding {
    /// What it counts for in the badge: one per place.
    public var count: Int { max(occurrences?.count ?? 0, 1) }
    /// Where in the template a type error is, whose message does not say it: "template/index.tsx:12:5".
    public var fileText: String? {
        guard code == "typescript-error", let location, let path = location.path else { return nil }
        return ([path] + [location.line, location.column].compactMap { $0 }.map(String.init)).joined(separator: ":")
    }
    public var places: [FindingPlace] { occurrences ?? location.map { [$0] } ?? [] }
}

/// A check's report with the rows its panel lists. `report` is what the badge's state, the export and the checks read.
public struct BookReport: Sendable {
    public var report: CheckReport
    public var rows: [BookCheckRow]

    public init(report: CheckReport, rows: [BookCheckRow]) { (self.report, self.rows) = (report, rows) }

    /// Of a book that no page has drawn.
    public init(_ report: CheckReport) {
        self.init(report: report, rows: BookCheckRow.grouped((report.issues ?? []).map { finding in
            BookCheckRow.Plain(level: BookCheckRow.Level(rawValue: finding.severity) ?? .warning, code: finding.code, message: finding.message, fix: finding.suggestion,
                               places: finding.places.map { BookCheckRow.Item(key: "", spread: $0.spread, cover: $0.cover, page: $0.page, box: $0.box, path: $0.path, line: $0.line, column: $0.column) })
        }))
    }
}
