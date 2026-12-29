import Foundation
import ImageFlowBookCore

/// What is said of an export: the question before one with errors, the notice after it, and the Book check it leaves (src/export-errors.ts). Findings are the page's own
/// (`Issue` of src/desktop.ts), as a JSON list.
public enum ExportReport {
    /// The question names the first few errors; Book check lists them all.
    private static let mostErrors = 8
    /// The warning of a proof whose cover could not be drawn and was left out.
    private static let proofCoverUnavailable = "proof-cover-unavailable"

    /// What the question before an export lists. Originals that cannot be had are summed up by their cause, with one line for all the photos of a Lightroom Classic that is not
    /// running, say; the other errors are listed as they are.
    public static func exportErrors(_ errors: Data) throws -> String {
        var causes: [(cause: ExactString, issues: [Issue])] = [], other: [Issue] = []
        for issue in try issues(errors) {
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
    public static func exportFound(errors: Data, warnings: Data, isProof: Bool) throws -> String {
        let all = try issues(warnings), omitted = all.filter { $0.code == proofCoverUnavailable }
        let found = AwayNote.take(from: try issues(errors), all.filter { $0.code != proofCoverUnavailable })
        let counts = [(found.errors.count, "error"), (found.warnings.count, "warning")].filter { $0.0 > 0 }.map { counted($0.0, $0.1) }.joined(separator: ", ")
        // Texts and files printed from their copy in the book are whole: no page of theirs is marked.
        let previews = Set(found.notes.filter { $0.reason != .mirror }.flatMap { $0.placed.map(\.source) }).count
        return (counts.isEmpty ? "" : " " + counts + " in Book check" + (isProof ? "; problem spreads are marked in the proof." : "."))
            + (previews == 0 ? "" : " " + counted(previews, "photo") + (previews == 1 ? " prints from a preview, on a marked page." : " print from previews, on marked pages."))
            // It says why the cover is missing in so many words: that is about the proof, not about the book.
            + omitted.map { " " + $0.message.withStop }.joined()
    }

    /// The Book check it leaves, as `window.imageflowCheckReport()` has its `diagnostics` and `panel`, both JSON. `book`: what was drawn, as the page takes it, which can be
    /// megabytes long: this does not run on the caller's actor.
    public static func exportCheck(errors: Data, warnings: Data, book: Data) async throws -> (diagnostics: Data, panel: Data) {
        let errors = try issues(errors), warnings = try issues(warnings)
        guard let book = try Value(JSONParser.parse(book)).record else { throw AgentFailure("AUTHORING_FAILED", "What the export found could not be read.") }
        return (Value.list(RenderFindings.all(errors, warnings)).data, Value.list(CheckPanel(book: book).rows(errors, warnings)).data)
    }

    private static func issues(_ list: Data) throws -> [Issue] { Issue.all(Value(try JSONParser.parse(list))) }
}
