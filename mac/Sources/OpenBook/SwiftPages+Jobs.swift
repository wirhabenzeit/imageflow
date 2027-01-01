import Foundation
import ImageFlowBookCheck
import ImageFlowBookCore
import ImageFlowBookPages
import ImageFlowConcurrency
import ImageFlowPageChannel

/// The Book check and the print of a book that the app edits, each in a hidden page of its own that draws the whole book.
extension SwiftPages {
    private static let maxRequests = 100_000, maxLength = 32 * 1024 * 1024
    /// Between two looks at a page that still draws.
    private static let pollMs = 5000, printMs = 300_000
    private struct JobFailure: LocalizedError { let errorDescription: String? }

    /// Has a page draw `book`, and `use` it then. `idleMs`: how long it may finish nothing (src/render-budget.ts).
    private func drawn<Made>(_ book: PageBook, _ view: String, print: Bool = false, idleMs: Int, _ use: (_ page: String) async throws -> Made) async throws -> Made {
        let page = (print ? "print-" : "check-") + UUID().uuidString, started = ContinuousClock.now
        jobs.insert(page)
        defer {
            jobs.remove(page)
            host.close(page)
        }
        let script = try RenderAsksStatus(waitMs: Self.pollMs).script(programMs: Self.pollMs), network = try await prepare(page, server.apart.render + "/render/" + book.id).network
        var reply = await host.open(OpenHiddenPageRequest(page: page, script: script, timeoutMs: idleMs + 30_000, maxLength: 100_000, url: server.apart.render + "/render/" + book.id + view,
                                                          network: network, print: print, maxRequests: Self.maxRequests)) { [weak self] url, upload in
            guard let self else { throw CancellationError() }
            return try await self.answer(url, upload)
        }
        while true {
            let state = try RenderAsksStatus.reply(try Self.value(reply, timedOut: Self.timedOut(idleMs), crashed: "The book did not render: the renderer process of its page ended."))
            if let state, state.state != "drawing" { return try await use(page) }
            // A page whose program has not run yet does not know how long it is quiet.
            if state?.quietMs ?? Int((ContinuousClock.now - started) / .milliseconds(1)) > idleMs { throw JobFailure(errorDescription: Self.timedOut(idleMs)) }
            reply = await host.evaluate(EvaluateHiddenPageRequest(page: page, script: script, timeoutMs: idleMs + Self.pollMs, maxLength: 100_000))
        }
    }
    /// What a page that has drawn answers.
    private func answer<Ask: RenderAsk>(of page: String, to ask: Ask, timeoutMs: Int = 60_000, timedOut: String, crashed: String) async throws -> Ask.Reply {
        let text = try Self.value(await host.evaluate(EvaluateHiddenPageRequest(page: page, script: try ask.script(programMs: 0), timeoutMs: timeoutMs, maxLength: Self.maxLength)),
                                  timedOut: timedOut, crashed: crashed)
        guard let reply = try await offMain({ try Ask.reply(text) }) else { throw JobFailure(errorDescription: "The page of the book gave no answer.") }
        return reply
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

    /// What a page that drew `book` says of it. Which findings that makes is for `PageReport`.
    private func status(_ book: PageBook, _ view: String, timedOut: String, crashed: String) async throws -> Value {
        try await drawn(book, view, idleMs: 120_000) { page in
            try await answer(of: page, to: RenderAsksStatus(saying: "report"), timedOut: timedOut, crashed: crashed).report ?? .null
        }
    }
    private func coverStatus(_ book: PageBook) async throws -> Result<Value, any Error> {
        do {
            return .success(try await status(book, "?view=cover-check", timedOut: "The check of the cover did not end in time.",
                                             crashed: "The check of the cover ended with the renderer process of its page."))
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            return .failure(error)
        }
    }

    /// Draws the whole book as it is now, with its cover if it has one, and says what the pages found, after `types`. Nil when it was cancelled.
    public func check(types: () async -> [CheckFinding]) async -> BookReport? {
        var found: [CheckFinding] = []
        do {
            let inputs = try await checkInputs(types)
            found = inputs.types
            let (book, end) = try await forCheck(inputs)
            defer { end() }
            // The cover is a page of its own, as in an export.
            let outside = inputs.hasCover ? try await coverStatus(book) : nil
            let inside = try await status(book, "?view=check", timedOut: "The Book check did not end in time.", crashed: "The Book check ended with the renderer process of its page.")
            let made = try await PageReport.make(inside, cover: outside, types: inputs.types, book: book.data, sourceMap: book.template.bundle.files["template.js.map"])
            return BookReport(report: made.report, rows: made.rows)
        } catch {
            if error is CancellationError || Task.isCancelled { return nil }
            return BookReport(CheckReport(state: "error", issues: found + [CheckFinding(code: "authoring-check-failed", stage: "render", severity: "error", message: error.localizedDescription)]))
        }
    }

    // MARK: Print

    /// Draws and prints a copy of the book. The PDF is among the copy's files, and goes with them.
    public func printed(_ copy: PrintCopy, cover: Bool) async throws -> (pdf: URL, found: PrintedBook.Finished) {
        host.printFolder = copy.folder.path
        let printed = copy.folder.appendingPathComponent("printed.pdf"), finished = copy.folder.appendingPathComponent("finished.pdf")
        let plan = try await drawn(copy.book, cover ? "?view=cover" : "?view=print", print: true, idleMs: 180_000) { page in
            let plan = try await answer(of: page, to: RenderAsksPrint(), timeoutMs: Self.printMs, timedOut: "Timed out preparing the PDF.",
                                        crashed: "The PDF could not be prepared: the renderer process of its page ended.")
            // As Playwright's `page.pdf` turns mm into inches: earlier versions of this app printed with it, and the paper stays the same.
            let inches = { (mm: Double) -> Double in mm * 3.78 / 96 }
            let made = await host.print(PrintHiddenPageRequest(page: page, path: printed.path, timeoutMs: Self.printMs, paperWidthInches: inches(plan.outputWidth),
                                                               paperHeightInches: inches(plan.height), scale: 1, preferCSSPageSize: true, printBackground: true))
            _ = try Self.value(made, timedOut: "Timed out printing the PDF.", crashed: "The PDF could not be printed: the renderer process of its page ended.")
            return plan
        }
        let fonts = copy.fontNames
        return (finished, try await offMain { try PrintedBook.finish(printed, plan, fontNames: fonts, to: finished) })
    }

    // MARK: Proof

    /// The sheets of a design proof: laid out by the page itself, several spreads to an A4 sheet, or the cover on one of its own.
    private func proofSheets(_ copy: PrintCopy, _ query: [(String, String)], to file: URL, printing: () -> Void) async throws -> RenderState {
        host.printFolder = copy.folder.path
        var parts = URLComponents()
        parts.queryItems = query.map { URLQueryItem(name: $0, value: $1) }
        // The page reads a plus as a space.
        let text = (parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        return try await drawn(copy.book, "?" + text, print: true, idleMs: 180_000) { page in
            let laid = try await answer(of: page, to: RenderAsksStatus(saying: "findings"), timedOut: "Timed out preparing the proof.",
                                        crashed: "The proof could not be prepared: the renderer process of its page ended.")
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
        guard let found = interior.findings else { throw JobFailure(errorDescription: interior.message) }
        guard found.units > 0 else { throw JobFailure(errorDescription: "The book has no spreads yet. Add a spread before exporting.") }
        guard cover else { return (sheets, .init(warnings: found.warnings, errors: found.errors)) }
        progress("Laying out cover…")
        let outside = try await proofSheets(copy, [("view", "cover-proof")] + about, to: first) {}
        guard let foundOutside = outside.findings else {
            var omitted = RenderFinding(message: "The proof has no cover: " + (outside.message ?? "It could not be drawn."), code: "proof-cover-unavailable")
            (omitted.cover, omitted.where) = (true, "Cover")
            return (sheets, .init(warnings: found.warnings + [omitted], errors: found.errors))
        }
        try await offMain { try PrintedBook.bind(cover: first, before: sheets, to: bound) }
        return (bound, .init(warnings: foundOutside.warnings + found.warnings, errors: foundOutside.errors + found.errors))
    }
}
