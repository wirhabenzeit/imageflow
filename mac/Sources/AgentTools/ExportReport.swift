import Foundation
import ImageFlowBookCore
import ImageFlowBookPages
import ImageFlowPageChannel

/// What is said of an export: the question before one with errors, the notice after it, and the Book check it leaves (src/export-errors.ts).
public enum ExportReport {
    /// The question names the first few errors; Book check lists them all.
    private static let mostErrors = 8
    /// The warning of a proof whose cover could not be drawn and was left out.
    private static let proofCoverUnavailable = "proof-cover-unavailable"

    /// What the question before an export lists. Originals that cannot be had are summed up by their cause, with one line for all the photos of a Lightroom Classic that is not
    /// running, say; the other errors are listed as they are.
    public static func exportErrors(_ errors: [PrintPlan.Finding]) -> String {
        var causes: [(cause: ExactString, issues: [Issue])] = [], other: [Issue] = []
        for issue in errors.map(Issue.init) {
            guard issue.code == "source-unavailable" else { other.append(issue); continue }
            let cause = ExactString((issue["problem"].map(Value.written) ?? issue.message).withoutStops)
            if let known = causes.firstIndex(where: { $0.cause == cause }) { causes[known].issues.append(issue) } else { causes.append((cause, [issue])) }
        }
        let summaries = causes.map { cause, issues in
            // A box stands for a photo that has no name.
            let photos = Set(issues.map { ExactString($0["source"].map(Value.written) ?? Value.written($0["spread"]) + ":" + Value.written($0["box"])) }).count
            let spreads = Set(issues.compactMap { $0["spread"]?.text }).count
            let places = [spreads > 0 ? counted(spreads, "spread") : nil, issues.contains(where: \.isOnCover) ? "the cover" : nil].compactMap { $0 }.joined(separator: " and ")
            return cause.text + ": " + counted(photos, "photo") + " on " + places + " will print from cached previews."
        }
        let shown = other.prefix(max(0, mostErrors - summaries.count)).map(\.text), more = other.count - shown.count
        return (summaries + shown).joined(separator: "\n") + (more > 0 ? "\n…and \(more) more " + (more == 1 ? "error" : "errors") + " in Book check." : "")
    }

    /// What is said of one that was saved, with a count of its own of what prints from previews: Book check counts those originals nowhere.
    public static func exportFound(_ all: PrintedBook.Finished, isProof: Bool) -> String {
        let (errors, warnings) = (all.errors.map(Issue.init), all.warnings.map(Issue.init)), omitted = warnings.filter { $0.code == proofCoverUnavailable }
        let found = AwayNote.take(from: errors, warnings.filter { $0.code != proofCoverUnavailable })
        let counts = [(found.errors.count, "error"), (found.warnings.count, "warning")].filter { $0.0 > 0 }.map { counted($0.0, $0.1) }.joined(separator: ", ")
        // Texts and files printed from their copy in the book are whole: no page of theirs is marked.
        let previews = Set(found.notes.filter { $0.reason != .mirror }.flatMap { $0.placed.map(\.source) }).count
        return (counts.isEmpty ? "" : " " + counts + " in Book check" + (isProof ? "; problem spreads are marked in the proof." : "."))
            + (previews == 0 ? "" : " " + counted(previews, "photo") + (previews == 1 ? " prints from a preview, on a marked page." : " print from previews, on marked pages."))
            // It says why the cover is missing in so many words: that is about the proof, not about the book.
            + omitted.map { " " + $0.message.withStop }.joined()
    }

    /// The Book check it leaves, as `window.imageflowCheckReport()` has its `diagnostics` and `panel`. `book`: what was drawn, which nobody keeps but in the bytes that the page
    /// takes (`PageBook.data`). They can be megabytes long: this does not run on the caller's actor.
    public static func exportCheck(_ found: PrintedBook.Finished, book: Data) async throws -> (findings: [CheckFinding], rows: [BookCheckRow]) {
        let errors = found.errors.map(Issue.init), warnings = found.warnings.map(Issue.init)
        guard let book = try Value(JSONParser.parse(book)).record else { throw AgentFailure("AUTHORING_FAILED", "What the export found could not be read.") }
        return (RenderFindings.all(errors, warnings).compactMap(\.record).map(CheckFinding.init), CheckPanel(book: book).rows(errors, warnings))
    }
}

extension Issue {
    /// One of a page that drew the book for print, with all that it says.
    init(_ finding: PrintPlan.Finding) {
        func text(_ value: String?) -> Value? { value.map(Value.string) }
        let details = finding.details.map { AgentFailure.record($0.map { key, detail in
            switch detail {
            case .text(let text): return (ExactString(key), .string(text))
            case .number(let number): return (ExactString(key), .number(number))
            }
        }) }
        self.init(Record(["message": .string(finding.message), "code": text(finding.code), "spread": text(finding.spread), "where": text(finding.where), "cover": finding.cover.map(Value.bool),
                          "box": text(finding.box), "element": text(finding.element), "source": text(finding.source), "parameter": text(finding.parameter), "page": text(finding.page),
                          "details": details.map(Value.record), "suggestion": text(finding.suggestion), "sourceKind": text(finding.sourceKind), "state": text(finding.state),
                          "problem": text(finding.problem), "away": text(finding.away)]))
    }
}

private extension CheckFinding {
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
        self.init(spread: place.string("spread"), cover: place["cover"].map(\.isTrue), page: place.string("page"), box: place.string("box"), place: place.string("where"))
    }
}
