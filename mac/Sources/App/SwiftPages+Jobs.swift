import Foundation
import ImageFlowBookPages

/// The Book check and the print of a book that the app edits, each in a hidden page of its own that draws the whole book.
extension SwiftPages {
    private static let maxRequests = 100_000, maxLength = 32 * 1024 * 1024
    /// Between two looks at a page that still draws.
    private static let pollMs = 5000, printMs = 300_000
    /// Answers "done" once the book is drawn or could not be, or after a while for how many milliseconds nothing has started or finished drawing.
    private static let wait = """
        new Promise((done) => { const start = Date.now(); const look = () => { if (window.imageflowRenderStatus) done('done'); \
        else if (Date.now() - start >= \(pollMs)) done(String(Date.now() - (window.imageflowRenderActivity || 0))); else setTimeout(look, 50); }; look(); })
        """
    private struct JobFailure: LocalizedError { let errorDescription: String? }

    /// Has a page draw `book`, and `use` it then. `idleMs`: how long it may finish nothing (src/render-budget.ts).
    private func drawn<Value>(_ book: PageBook, _ view: String, print: Bool = false, idleMs: Int, _ use: (_ page: String) async throws -> Value) async throws -> Value {
        let page = (print ? "print-" : "check-") + UUID().uuidString, started = ContinuousClock.now
        defer { host.close(page) }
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
    private static func timedOut(_ idleMs: Int) -> String { "Timed out rendering the book: nothing finished drawing for \(idleMs / 1000) s." }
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
        var report: CheckReport {
            CheckReport(state: state, issues: diagnostics.map {
                CheckFinding(code: $0.code, stage: $0.stage, severity: $0.severity, message: $0.message, suggestion: $0.suggestion, location: $0.location, occurrences: $0.occurrences,
                             needsPermission: $0.details?.networkPending?.isEmpty == false ? true : nil)
            })
        }
    }

    /// Draws the whole book as it is now and says what the page found. Nil when it was cancelled.
    func check() async -> CheckReport? {
        do {
            let (book, end) = try await forCheck()
            defer { end() }
            return try await drawn(book, "?view=check", idleMs: 120_000) { page in
                let reply = await host.evaluate(EvaluateHiddenPageRequest(page: page, script: "JSON.stringify(window.imageflowCheckReport())", timeoutMs: 60_000, maxLength: Self.maxLength))
                let text = try Self.value(reply, timedOut: "The Book check did not end in time.", crashed: "The Book check ended with the renderer process of its page.")
                // Not on the main thread: it can be large.
                return try await Task.detached(priority: .userInitiated) { try JSONDecoder().decode(Drawn.self, from: Data(text.utf8)).report }.value
            }
        } catch {
            if error is CancellationError || Task.isCancelled { return nil }
            return CheckReport(state: "error", issues: [CheckFinding(code: "authoring-check-failed", stage: "render", severity: "error", message: error.localizedDescription)])
        }
    }

    // MARK: Print

    /// Draws and prints a copy of the book. The PDF is among the copy's files, and goes with them.
    func printed(_ copy: PrintCopy, cover: Bool) async throws -> (pdf: URL, found: PrintedBook.Finished) {
        host.printFolder = copy.folder.path
        let printed = copy.folder.appendingPathComponent("printed.pdf"), finished = copy.folder.appendingPathComponent("finished.pdf")
        let plan = try await drawn(copy.book, cover ? "?view=cover" : "", print: true, idleMs: 180_000) { page in
            let said = await host.evaluate(EvaluateHiddenPageRequest(page: page, script: "window.imageflowPreparePrint().then(JSON.stringify)", timeoutMs: Self.printMs, maxLength: Self.maxLength))
            let text = try Self.value(said, timedOut: "Timed out preparing the PDF.", crashed: "The PDF could not be prepared: the renderer process of its page ended.")
            let plan = try await Task.detached(priority: .userInitiated) { try JSONDecoder().decode(PrintPlan.self, from: Data(text.utf8)) }.value
            // As Playwright's `page.pdf` turns mm into inches (mac/service/pages.ts), so that both make the same paper.
            let inches = { (mm: Double) -> Double in mm * 3.78 / 96 }
            let made = await host.print(PrintHiddenPageRequest(page: page, path: printed.path, timeoutMs: Self.printMs, paperWidthInches: inches(plan.outputWidth),
                                                               paperHeightInches: inches(plan.height), scale: 1, preferCSSPageSize: true, printBackground: true))
            _ = try Self.value(made, timedOut: "Timed out printing the PDF.", crashed: "The PDF could not be printed: the renderer process of its page ended.")
            return plan
        }
        let fonts = copy.fontNames
        return (finished, try await Task.detached(priority: .userInitiated) { try PrintedBook.finish(printed, plan, fontNames: fonts, to: finished) }.value)
    }
}
