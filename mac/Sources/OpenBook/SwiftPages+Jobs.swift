import Foundation
import ImageFlowBookPages
import ImageFlowPageChannel
import ImageFlowUI

/// The Book check and the print of a book that the app edits, each in a hidden page of its own that draws the whole book.
extension SwiftPages {
    private static let maxRequests = 100_000, maxLength = 32 * 1024 * 1024
    /// Between two looks at a page that still draws.
    private static let pollMs = 5000, printMs = 300_000
    /// Answers "done" once the book is drawn or could not be, or after a while for how many milliseconds nothing has started or finished drawing.
    public static let wait = """
        new Promise((done) => { const start = Date.now(); const look = () => { if (window.imageflowRenderStatus) done('done'); \
        else if (Date.now() - start >= \(pollMs)) done(String(Date.now() - (window.imageflowRenderActivity || 0))); else setTimeout(look, 50); }; look(); })
        """
    private struct JobFailure: LocalizedError { let errorDescription: String? }

    /// Has a page draw `book`, and `use` it then. `idleMs`: how long it may finish nothing (src/render-budget.ts).
    private func drawn<Value>(_ book: PageBook, _ view: String, print: Bool = false, idleMs: Int, _ use: (_ page: String) async throws -> Value) async throws -> Value {
        let page = (print ? "print-" : "check-") + UUID().uuidString, started = ContinuousClock.now
        jobs.insert(page)
        defer {
            jobs.remove(page)
            host.close(page)
        }
        var timeoutMs = idleMs + 30_000
        var reply = await host.open(OpenHiddenPageRequest(page: page, script: Self.wait, timeoutMs: timeoutMs, maxLength: 1000, url: BookPageServer.origin + "/render/" + book.id + view,
                                                          network: try await prepare(page, BookPageServer.origin + "/render/" + book.id).network, print: print, maxRequests: Self.maxRequests)) { [weak self] url, upload in
            guard let self else { throw CancellationError() }
            return try await self.answer(url, upload)
        }
        while true {
            let answer = try Self.value(reply, timedOut: Self.timedOut(idleMs), crashed: "The book did not render: the renderer process of its page ended.")
            if answer == "done" { return try await use(page) }
            // Before anything was drawn the page counts from 1970.
            let quiet = min(Double(answer) ?? 0, (ContinuousClock.now - started) / .milliseconds(1))
            if quiet > Double(idleMs) { throw JobFailure(errorDescription: Self.timedOut(idleMs)) }
            timeoutMs = idleMs + Self.pollMs
            reply = await host.evaluate(EvaluateHiddenPageRequest(page: page, script: Self.wait, timeoutMs: timeoutMs, maxLength: 1000))
        }
    }
    public static func timedOut(_ idleMs: Int) -> String { "Timed out rendering the book: nothing finished drawing for \(idleMs / 1000) s." }
    private static func value(_ reply: HiddenPageReply, timedOut: String, crashed: String) throws -> String {
        try Task.checkCancellation()
        switch reply.failure {
        case nil: return reply.value ?? ""
        case "timeout": throw JobFailure(errorDescription: timedOut)
        case "crashed": throw JobFailure(errorDescription: crashed)
        case "closed": throw CancellationError()
        default: throw JobFailure(errorDescription: reply.message ?? "The page of the book gave no answer.")
        }
    }

    // MARK: The Book check

    /// What `window.imageflowCheckReport()` answers (src/check-report.ts).
    private struct Drawn: Decodable {
        struct Finding: Decodable {
            /// The sites that wait for the user's permission, with spaces between them.
            struct Details: Decodable { let networkPending: String? }
            let code: String?, stage: String?, severity: String, message: String, suggestion: String?, location: FindingPlace?, occurrences: [FindingPlace]?, details: Details?
        }
        let state: String, diagnostics: [Finding]
        /// The rows of the panel (src/check-panel.ts), which also hold what the app found itself.
        let panel: [BookCheckRow]
        var report: CheckReport { CheckReport(state: state, issues: SwiftPages.findings(diagnostics)) }
    }
    private nonisolated static func findings(_ all: [Drawn.Finding]) -> [CheckFinding] {
        all.map {
            CheckFinding(code: $0.code, stage: $0.stage, severity: $0.severity, message: $0.message, suggestion: $0.suggestion, location: $0.location, occurrences: $0.occurrences,
                         needsPermission: $0.details?.networkPending?.isEmpty == false ? true : nil)
        }
    }
    /// Those of `diagnostics` alone.
    nonisolated public static func findings(in diagnostics: Data) throws -> [CheckFinding] { try findings(JSONDecoder().decode([Drawn.Finding].self, from: diagnostics)) }

    /// What the app found itself, as the page's panel takes it.
    private struct Found: Encodable { let code: String?, message: String, path: String?, line: Int?, column: Int? }

    /// What a page said of the cover, as JSON (`CoverStatus` of src/check-report.ts).
    private func coverStatus(_ book: PageBook) async throws -> String {
        do {
            return try await drawn(book, "?view=cover-check", idleMs: 120_000) { page in
                let script = "JSON.stringify((({ state, message, errors, warnings }) => ({ state, message, errors, warnings }))(window.imageflowRenderStatus))"
                let reply = await host.evaluate(EvaluateHiddenPageRequest(page: page, script: script, timeoutMs: 60_000, maxLength: Self.maxLength))
                return try Self.value(reply, timedOut: "The check of the cover did not end in time.", crashed: "The check of the cover ended with the renderer process of its page.")
            }
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            return String(decoding: try JSONEncoder().encode(["state": "error", "message": error.localizedDescription]), as: UTF8.self)
        }
    }

    /// Draws the whole book as it is now, with its `cover` if it has one, and says what the pages found, after `types`. Nil when it was cancelled.
    public func check(types: [CheckFinding], cover: Bool) async -> BookReport? {
        do {
            let (book, end) = try await forCheck()
            defer { end() }
            // The cover is a page of its own, as in an export.
            let outside = cover ? try await coverStatus(book) : "undefined"
            return try await drawn(book, "?view=check", idleMs: 120_000) { page in
                let found = types.map { Found(code: $0.code, message: $0.message, path: $0.location?.path, line: $0.location?.line, column: $0.location?.column) }
                let script = "window.imageflowCheckReport(" + String(decoding: try JSONEncoder().encode(found), as: UTF8.self) + ", \(outside)).then(JSON.stringify)"
                let reply = await host.evaluate(EvaluateHiddenPageRequest(page: page, script: script, timeoutMs: 60_000, maxLength: Self.maxLength))
                let text = try Self.value(reply, timedOut: "The Book check did not end in time.", crashed: "The Book check ended with the renderer process of its page.")
                // Not on the main thread: it can be large.
                return try await Task.detached(priority: .userInitiated) {
                    let drawn = try JSONDecoder().decode(Drawn.self, from: Data(text.utf8))
                    var report = drawn.report
                    report.issues = types + (report.issues ?? [])
                    return BookReport(report: report, rows: drawn.panel)
                }.value
            }
        } catch {
            if error is CancellationError || Task.isCancelled { return nil }
            return BookReport(CheckReport(state: "error", issues: types + [CheckFinding(code: "authoring-check-failed", stage: "render", severity: "error", message: error.localizedDescription)]))
        }
    }

    // MARK: Print

    /// Draws and prints a copy of the book. The PDF is among the copy's files, and goes with them.
    public func printed(_ copy: PrintCopy, cover: Bool) async throws -> (pdf: URL, found: PrintedBook.Finished) {
        host.printFolder = copy.folder.path
        let printed = copy.folder.appendingPathComponent("printed.pdf"), finished = copy.folder.appendingPathComponent("finished.pdf")
        let plan = try await drawn(copy.book, cover ? "?view=cover" : "", print: true, idleMs: 180_000) { page in
            let said = await host.evaluate(EvaluateHiddenPageRequest(page: page, script: "window.imageflowPreparePrint().then(JSON.stringify)", timeoutMs: Self.printMs, maxLength: Self.maxLength))
            let text = try Self.value(said, timedOut: "Timed out preparing the PDF.", crashed: "The PDF could not be prepared: the renderer process of its page ended.")
            let plan = try await Task.detached(priority: .userInitiated) { try JSONDecoder().decode(PrintPlan.self, from: Data(text.utf8)) }.value
            // As Playwright's `page.pdf` turns mm into inches: earlier versions of this app printed with it, and the paper stays the same.
            let inches = { (mm: Double) -> Double in mm * 3.78 / 96 }
            let made = await host.print(PrintHiddenPageRequest(page: page, path: printed.path, timeoutMs: Self.printMs, paperWidthInches: inches(plan.outputWidth),
                                                               paperHeightInches: inches(plan.height), scale: 1, preferCSSPageSize: true, printBackground: true))
            _ = try Self.value(made, timedOut: "Timed out printing the PDF.", crashed: "The PDF could not be printed: the renderer process of its page ended.")
            return plan
        }
        let fonts = copy.fontNames
        return (finished, try await Task.detached(priority: .userInitiated) { try PrintedBook.finish(printed, plan, fontNames: fonts, to: finished) }.value)
    }

    // MARK: Proof

    /// What the page says once it has laid out a proof, or could not.
    private struct Laid: Decodable { let state: String, message: String?, units: Int?, warnings: [PrintPlan.Finding]?, errors: [PrintPlan.Finding]? }
    private static let laid = """
        JSON.stringify(((it) => ({ state: it.state, message: it.message, units: it.units && it.units.length, warnings: it.warnings, errors: it.errors }))(window.imageflowRenderStatus))
        """

    /// The sheets of a design proof (`printProof` of desktop/export.ts): laid out by the page itself, several spreads to an A4 sheet, or the cover on one of its own.
    private func proofSheets(_ copy: PrintCopy, _ query: [(String, String)], to file: URL, printing: () -> Void) async throws -> Laid {
        host.printFolder = copy.folder.path
        var parts = URLComponents()
        parts.queryItems = query.map { URLQueryItem(name: $0, value: $1) }
        // The page reads a plus as a space.
        let text = (parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        return try await drawn(copy.book, "?" + text, print: true, idleMs: 180_000) { page in
            let said = await host.evaluate(EvaluateHiddenPageRequest(page: page, script: Self.laid, timeoutMs: 60_000, maxLength: Self.maxLength))
            let answer = try Self.value(said, timedOut: "Timed out preparing the proof.", crashed: "The proof could not be prepared: the renderer process of its page ended.")
            let laid = try await Task.detached(priority: .userInitiated) { try JSONDecoder().decode(Laid.self, from: Data(answer.utf8)) }.value
            guard laid.state == "ready" else { return laid }
            printing()
            // The page has a size of its own, A4 one way or the other.
            let made = await host.print(PrintHiddenPageRequest(page: page, path: file.path, timeoutMs: Self.printMs, paperWidthInches: 297 / 25.4, paperHeightInches: 210 / 25.4,
                                                               scale: 1, preferCSSPageSize: true, printBackground: true))
            _ = try Self.value(made, timedOut: "Timed out printing the PDF.", crashed: "The PDF could not be printed: the renderer process of its page ended.")
            return laid
        }
    }
    /// A design proof of the copy. The PDF is among its files, and goes with them. A cover that cannot be drawn is left out, which a warning says.
    public func proof(_ copy: PrintCopy, title: String, perSheet: Int, cover: Bool, progress: (_ stage: String) -> Void) async throws -> (pdf: URL, found: PrintedBook.Finished) {
        let about = [("title", title), ("date", Date().formatted(date: .abbreviated, time: .omitted))]
        let sheets = copy.folder.appendingPathComponent("proof.pdf"), first = copy.folder.appendingPathComponent("cover.pdf"), bound = copy.folder.appendingPathComponent("finished.pdf")
        progress("Laying out proof…")
        let interior = try await proofSheets(copy, [("view", "proof"), ("per", String(perSheet))] + about, to: sheets) { progress("Printing proof…") }
        guard interior.state == "ready" else { throw JobFailure(errorDescription: interior.message) }
        guard interior.units ?? 0 > 0 else { throw JobFailure(errorDescription: "The book has no spreads yet. Add a spread before exporting.") }
        let (warnings, errors) = (interior.warnings ?? [], interior.errors ?? [])
        guard cover else { return (sheets, .init(warnings: warnings, errors: errors)) }
        progress("Laying out cover…")
        let outside = try await proofSheets(copy, [("view", "cover-proof")] + about, to: first) {}
        guard outside.state == "ready" else {
            var omitted = PrintPlan.Finding(message: "The proof has no cover: " + (outside.message ?? "It could not be drawn."), code: "proof-cover-unavailable")
            (omitted.cover, omitted.where) = (true, "Cover")
            return (sheets, .init(warnings: warnings + [omitted], errors: errors))
        }
        try await Task.detached(priority: .userInitiated) { try PrintedBook.bind(cover: first, before: sheets, to: bound) }.value
        return (bound, .init(warnings: (outside.warnings ?? []) + warnings, errors: (outside.errors ?? []) + errors))
    }
}
