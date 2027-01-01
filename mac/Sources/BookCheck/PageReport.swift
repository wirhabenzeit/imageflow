import Foundation
import ImageFlowBookCore
import ImageFlowPageChannel

/// The Book check of the app, from what the pages that drew the book say of it. A page only says what it found (`window.imageflowRenderStatus` of src/desktop.ts): which finding that is,
/// and what Book check says of it, is decided here, for the app's panel as for the agents' tools.
public enum PageReport {
    private struct Unreadable: LocalizedError { let errorDescription: String? = "What the check of the book found could not be read." }

    /// Asks a page for its status, as JSON, with what a report is made from.
    public static let script = """
        JSON.stringify((({ state, message, stack, errors, warnings, layoutFailures, declarationIssues }) => \
        ({ state, message, stack, errors, warnings, layoutFailures, declarationIssues }))(window.imageflowRenderStatus))
        """

    /// - Parameters:
    ///   - status: what the page that drew the spreads answered to `script`.
    ///   - cover: likewise of the page of the cover, or why there is no answer. Nil for a book without one.
    ///   - types: what is wrong with the template's types, which no page knows. They come first.
    ///   - book: what was drawn (`PageBook.data`). It can be megabytes long: this does not run on the caller's actor.
    ///   - sourceMap: of the template's bundle, by which a layout that threw names its line.
    public static func make(_ status: String, cover: Result<String, any Error>?, types: [CheckFinding], book: Data, sourceMap: Data?) async throws -> (report: CheckReport, rows: [BookCheckRow]) {
        let status = try read(Data(status.utf8)), panel = CheckPanel(book: try read(book)), typeIssues = types.map(Issue.init)
        func report(_ state: String, _ findings: [Value]) -> CheckReport { CheckReport(state: state, issues: types + findings.compactMap(\.record).map(CheckFinding.init)) }
        guard status.string("state") == "ready" else {
            let failures = RenderFindings.failures(of: status, sourceMap.flatMap(SourceMapResolver.init))
            return (report("error", failures), panel.rows(typeIssues + failures.compactMap(Issue.init(finding:)), []))
        }
        var errors = Issue.all(status["errors"]), warnings = Issue.all(status["warnings"])
        if let cover {
            let found = try outside(cover)
            errors += found.errors
            warnings = AwayNote.withoutReported(warnings + found.warnings, found.errors)
        }
        let loading = RenderFindings.loadingPreviews(in: panel.book.record("project"), sources: panel.book.record("sources"))
        return (report("ready", RenderFindings.all(errors, warnings) + loading), panel.rows(typeIssues + errors, warnings + loading.compactMap(Issue.init(finding:))))
    }

    /// What was found on the cover. That it could not be drawn is an error on it: the spreads are checked all the same.
    private static func outside(_ cover: Result<String, any Error>) throws -> (errors: [Issue], warnings: [Issue]) {
        let message: String
        switch cover {
        case .success(let text):
            let status = try read(Data(text.utf8))
            if status.string("state") == "ready" { return (Issue.all(status["errors"]), Issue.all(status["warnings"])) }
            message = status.string("message") ?? ""
        case .failure(let error): message = error.localizedDescription
        }
        return ([Issue(Record(["message": .string(message), "code": .text("render-failed"), "cover": .bool(true), "where": .text("Cover")]))], [])
    }
    private static func read(_ data: Data) throws -> Record {
        guard let record = try Value(JSONParser.parse([UInt8](data), replacingHalfCharacters: true)).record else { throw Unreadable() }
        return record
    }
}

extension Issue {
    /// One that the app found itself, in the template.
    init(_ finding: CheckFinding) {
        let place = finding.location
        self.init(Record(["message": .string(finding.message), "code": finding.code.map(Value.string), "path": place?.path.map(Value.string), "line": place?.line.map(Value.count), "column": place?.column.map(Value.count)]))
    }
    /// One that was made here, as the panel takes it: its sheet, and the line of the template if it is known.
    init?(finding: Value) {
        guard let finding = finding.record else { return nil }
        let place = finding.record("location"), hasLine = place["line"] != nil
        self.init(Record(["message": finding["message"], "code": finding["code"], "suggestion": finding["suggestion"], "spread": place["spread"], "page": place["page"],
                          "path": hasLine ? place["path"] : nil, "line": place["line"], "column": place["column"]]))
    }
}

extension CheckFinding {
    /// What an agent is told of it, as the app has it.
    init(_ diagnostic: Record) {
        self.init(code: diagnostic.string("code"), stage: diagnostic.string("stage"), severity: diagnostic.string("severity") ?? "", message: diagnostic.string("message") ?? "",
                  suggestion: diagnostic.string("suggestion"), location: diagnostic["location"]?.record.map(FindingPlace.init),
                  occurrences: diagnostic["occurrences"]?.list.map { $0.compactMap(\.record).map(FindingPlace.init) },
                  needsPermission: diagnostic.record("details").string("networkPending")?.isEmpty == false ? true : nil)
    }
}
private extension FindingPlace {
    init(_ place: Record) {
        self.init(spread: place.string("spread"), cover: place["cover"].map(\.isTrue), page: place.string("page"), box: place.string("box"), place: place.string("where"),
                  path: place.string("path"), line: place.whole("line"), column: place.whole("column"))
    }
}
