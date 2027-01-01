import Foundation
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCheck
import ImageFlowBookCore

/// One check of a book (`checkProject` of desktop/check.ts, and `check_book` in desktop/authoring-service.ts): which pages the window draws, and what that means. A report is
/// an `AuthoringCheckResult`, as JSON.
actor BookCheck {
    struct Call: Sendable {
        /// Of the arguments, as JSON.
        var preview: Record?, inspect: Record?, fixtures: Record?
        var cover = false, include: Set<ExactString> = [], includesTemplate = false
        var draft: Draft?
        /// What a check of the very same book has found, for the fixtures.
        var baseline: Record?
        /// The originals, as far as their sources say how large they are.
        var sizes: [ExactString: PhotoOriginal?] = [:]
    }
    /// The book is the saved one after operations, which gave spreads these names, or is drawn with a template that it does not have.
    struct Draft: Sendable { let references: Record, affectedSpreads: [String] }

    struct Outcome: Sendable {
        /// As the contract has it, but for what `AgentBook` knows: the revision, the types, and what a draft came to.
        var reply: Record
        /// Of a check that other tools can be answered from: all it found, for later fixtures, and its findings for agents.
        let baseline: Record?, findings: [Value]?
    }

    /// What is drawn, and which mark its image gets.
    struct Subject { let project: Record, mark: ExactString?, synthetic: (book: BookSnapshot, marking: Record)? }
    /// `failure` of a render, for its caller: a code of `PreviewError`, and where it failed.
    private struct Failure: Error {
        let code: String, message: String
        var template: Value?, layouts: [Record] = [], declarations: [Record] = [], stack: String?
        /// The call asked for what is not there, or no image came of it: nothing is wrong with the book.
        var isOfPreview: Bool { BookCheck.refusals[code] != nil }
    }
    /// What a check reports when it could not be made as asked: the call's own failure.
    private static let refusals = ["invalid-preview-request": "INVALID_PREVIEW_REQUEST", "spread-not-found": "SPREAD_NOT_FOUND", "preview-target-not-found": "PREVIEW_TARGET_NOT_FOUND",
                                   "preview-capture-failed": "PREVIEW_CAPTURE_FAILED", "cover-unavailable": "COVER_UNAVAILABLE"]

    private let window: any AgentWindow
    /// The one that is checked: of a draft, as it would be.
    let book: BookSnapshot
    /// The compiled template it is drawn with; nil for its own.
    private let template: URL?
    /// How long fixtures are drawn for: the call has a deadline, and may have waited.
    let fixtureBudget: Duration
    /// The window's pages for `book`, from the first drawing on.
    private var own: (any DrawnBook)?

    init(window: any AgentWindow, book: BookSnapshot, template: URL? = nil, fixtureBudget: Duration = .seconds(60)) {
        (self.window, self.book, self.template, self.fixtureBudget) = (window, book, template, fixtureBudget)
    }

    func run(_ call: Call) async throws -> Outcome {
        do {
            let outcome = try await answer(call)
            try Task.checkCancellation()
            await own?.end()
            return outcome
        } catch {
            await own?.end()
            throw error
        }
    }

    // MARK: A call of the tool

    private func answer(_ call: Call) async throws -> Outcome {
        let manifests: BookManifests
        do { manifests = try BookSchema.load(project: [UInt8](book.project), photos: [UInt8](book.photos)) } catch { throw AgentFailure("AUTHORING_FAILED", error.localizedDescription) }
        let saved = (project: manifests.project, photos: manifests.photos)
        let preview = try call.preview.map { try Self.naming($0, target: true) { try Self.resolved($0, call.draft) } }
        let inspect = try call.inspect.map { try Self.naming($0, target: false) { try Self.resolved($0, call.draft) } }

        var report: Record
        if call.fixtures != nil, call.draft == nil, let baseline = call.baseline { report = baseline } else {
            report = try await check(Subject(project: saved.project, mark: call.draft == nil ? nil : "draft", synthetic: nil), preview: preview, inspect: inspect, cover: call.cover)
        }
        let isOfCover = call.cover || preview?.record("target")["cover"] != nil, isLasting = report["state"] == .text("ready") && call.draft == nil && !isOfCover && inspect == nil
        let known = isLasting ? report.without("image") : nil
        if let fixtures = call.fixtures, let template = (report["render"]?.record?["template"] ?? report["template"])?.record {
            report = try await self.fixtures(report, template, saved, FixtureRequest(fixtures))
        }
        if report["state"] == .text("error"), let failure = report.list("diagnostics").compactMap(\.record).first(where: { Self.refusals[$0.string("code") ?? ""] != nil }) {
            throw AgentFailure(Self.refusals[failure.string("code") ?? ""] ?? "", failure.string("message") ?? "")
        }
        return Outcome(reply: Self.reply(report, call), baseline: known, findings: known.map { CheckReply.findings($0.list("diagnostics")) })
    }
    private static func reply(_ report: Record, _ call: Call) -> Record {
        let findings = report.list("diagnostics"), diagnostics = Value.list(call.include.contains("occurrences") ? findings : CheckReply.findings(findings))
        let render = report["render"]?.record.map { status in status["inspection"]?.record.map { status.with(["inspection": .record(PhotoResolution.printing($0, sizes: call.sizes))]) } ?? status }
        if call.includesTemplate { return report.with(["diagnostics": diagnostics, "render": render.map(Value.record)]) }
        let compact = render.map { CheckReply.render($0, image: report["image"]?.record, affected: call.draft?.affectedSpreads.map { ExactString($0) }, include: call.include) }
        return report.without("template", "render").with(["diagnostics": diagnostics, "fixtures": report["fixtures"]?.record.map { .record(CheckReply.fixtures($0)) }, "render": compact.map(Value.record)])
    }
    /// A `$ref` of the draft, as the ID the spread got.
    private static func resolved(_ spread: ExactString, _ draft: Draft?) throws -> ExactString {
        guard let draft, spread.text.starts(withBytesOf: "$") else { return spread }
        guard let id = draft.references[ExactString(String(decoding: spread.text.utf8.dropFirst(), as: UTF8.self))]?.text, !id.text.isEmpty else {
            throw AgentFailure("REFERENCE_NOT_FOUND", "The draft defines no batch reference \(spread).")
        }
        return id
    }
    /// A request with the spreads it names, itself or in its target, as `name` has them.
    private static func naming(_ request: Record, target: Bool, _ name: (ExactString) throws -> ExactString) rethrows -> Record {
        var named = target ? request.record("target") : request
        if let spread = named["spread"]?.text { named.set("spread", .text(try name(spread))) }
        if let spreads = named["spreads"]?.list { named.set("spreads", .list(try spreads.map { try $0.text.map { .text(try name($0)) } ?? $0 })) }
        return target ? request.with(["target": .record(named)]) : named
    }

    // MARK: One check

    func check(_ subject: Subject, preview: Record? = nil, inspect: Record? = nil, cover: Bool = false) async throws -> Record {
        let checks = Record(["bundle": .text("passed"), "declarations": .text("not-run"), "layout": .text("not-run"), "typescript": .text("not-run"), "fixtures": .text("not-run"), "print": .text("not-run")])
        do {
            // Looked up before anything is drawn: a wrong spread costs no drawing.
            let ids = subject.project.list("spreads").compactMap { $0.record?["id"]?.text }
            let preview = try preview.map { try Self.naming($0, target: true) { try Self.spread($0, among: ids) } }
            let inspect = try inspect.map { try Self.naming($0, target: false) { try Self.spread($0, among: ids) } }
            let drawn = try await render(subject, preview, inspect, cover: cover)
            var image = drawn.image
            if let mark = subject.mark { image?.fields.set(mark, .bool(true)) }
            return Record(["state": .text("ready"), "diagnostics": .list(RenderFindings.all(of: drawn.status, project: subject.project, sources: drawn.sources)),
                           "checks": .record(checks.with(["declarations": .text("passed"), "layout": .text("completed")])), "render": .record(drawn.status), "image": image.map { .record($0.record) }])
        } catch let failure as Failure {
            let isDrawn = failure.code == "preview-capture-failed", areDeclarationsWrong = !failure.declarations.isEmpty
            let declarations: Value? = areDeclarationsWrong ? .text("failed") : failure.template == nil ? checks["declarations"] : .text("passed")
            return Record(["state": .text("error"), "diagnostics": .list(diagnostics(of: failure)),
                           "checks": .record(checks.with(["declarations": declarations, "layout": .text(isDrawn ? "completed" : failure.isOfPreview ? "not-run" : "failed")])), "template": failure.template])
        }
    }
    private func diagnostics(of failure: Failure) -> [Value] {
        if !failure.declarations.isEmpty { return RenderFindings.declarations(failure.declarations) }
        let map = failure.layouts.isEmpty && failure.stack == nil ? nil : own?.sourceMap.flatMap(SourceMapResolver.init)
        if !failure.layouts.isEmpty { return RenderFindings.layoutFailures(failure.layouts, map) }
        return [RenderFindings.failure(failure.message, code: failure.code, stage: failure.isOfPreview ? "preview" : "render", stack: failure.stack, map)]
    }
    /// `spreadByPrefix`: the spread an ID names: itself, or the only one that starts with it, at least six characters long.
    private static func spread(_ id: ExactString, among ids: [ExactString]) throws -> ExactString {
        if ids.contains(id) { return id }
        let matches = id.text.utf16.count >= 6 ? ids.filter { $0.text.starts(withBytesOf: id.text) } : []
        if matches.count == 1 { return matches[0] }
        throw Failure(code: "spread-not-found", message: matches.isEmpty ? "Spread \(id) does not exist in this book. List spreads with inspect_book view spreads."
            : "Several spreads start with \(id): " + matches.prefix(5).map(\.text).joined(separator: ", ") + ".")
    }

    // MARK: Drawing

    /// An image that was taken: what the page says of it, and its bytes.
    private struct Image {
        var fields: Record
        let data: Data
        var record: Record { fields.with(["data": .string(data.base64EncodedString())]) }
    }
    private struct Drawn { let status: Record, sources: Record, image: Image? }

    private func render(_ subject: Subject, _ preview: Record?, _ inspect: Record?, cover: Bool) async throws -> Drawn {
        if subject.synthetic?.marking["coverPages"] != nil { return try await draw(subject, "cover-check") }
        let isCoverShown = preview?.record("target")["cover"] != nil, isCoverInspected = inspect?.truthy("cover") != nil
        let shown = isCoverShown ? nil : preview, inspected = isCoverInspected ? nil : inspect
        let interior: Drawn?
        if let shown { interior = try await draw(subject, "artwork", shown, inspected) } else if inspected != nil || !(cover || isCoverShown || isCoverInspected) {
            interior = try await draw(subject, "check", nil, inspected)
        } else { interior = nil }
        if let interior, !(cover || isCoverShown || isCoverInspected) { return interior }
        let outer = try await draw(subject, isCoverShown ? "cover-artwork" : "cover-check", isCoverShown ? preview : nil, isCoverInspected ? inspect : nil)
        guard let interior else { return outer }
        let (a, b) = (interior.status, outer.status)
        let warnings = AwayNote.withoutReported(Issue.all(a["warnings"]) + Issue.all(b["warnings"]), Issue.all(b["errors"]))
        return Drawn(status: a.with(["cover": b["cover"], "errors": .list(a.list("errors") + b.list("errors")), "warnings": .list(warnings.map { .record($0.fields) }),
                                     "inspection": b["inspection"] ?? a["inspection"], "photoResolution": PhotoResolution.merged(a["photoResolution"]?.record, b["photoResolution"]?.record).map(Value.record)]),
                     sources: interior.sources, image: outer.image ?? interior.image)
    }

    private func draw(_ subject: Subject, _ view: String, _ request: Record? = nil, _ inspect: Record? = nil) async throws -> Drawn {
        try Task.checkCancellation()
        func text(_ asked: Record?) -> String? { asked.map { String(decoding: Value.record($0).data, as: UTF8.self) } }
        let isJPEG = request?["format"] == .text("jpeg")
        let page = CheckPage(view: view, request: text(request), inspect: text(inspect), maxEdge: request?["maxEdge"]?.number.map { Int($0) } ?? 0, isJPEG: isJPEG)
        let drawing: CheckDrawing, sources: Data
        do { (drawing, sources) = try await drawn(subject, on: page) } catch let failure as CheckDrawingFailure { throw Failure(code: failure.code, message: failure.message) }
        func read(_ data: Data) throws -> Record {
            do { return try Value(parsing: [UInt8](data), replacingHalfCharacters: true).record ?? Record() } catch { throw AgentFailure("AUTHORING_FAILED", error.localizedDescription) }
        }
        let status = drawing.status.record ?? Record(), preview = drawing.preview.map { $0.record ?? Record() }
        if status.isEmpty { throw Failure(code: "render-failed", message: "The book renderer stopped before it was ready.") }
        if status["state"] == .text("error") {
            throw Failure(code: preview?["state"] == .text("error") ? preview?.string("code") ?? "render-failed" : "render-failed", message: status.string("message") ?? "", template: status["template"],
                          layouts: status.list("layoutFailures").compactMap(\.record), declarations: status.list("declarationIssues").compactMap(\.record), stack: status.truthy("stack")?.text?.text)
        }
        guard request != nil else { return Drawn(status: status, sources: try read(sources), image: nil) }
        guard let preview, preview["state"] == .text("ready") else { throw Failure(code: "preview-capture-failed", message: "The renderer did not produce the requested artwork.") }
        guard let image = drawing.image else { throw Failure(code: "preview-capture-failed", message: drawing.problem ?? "ImageFlow could not capture the rendered artwork.") }
        return Drawn(status: status, sources: try read(sources), image: Image(fields: preview.record("metadata").with(["mimeType": .text(isJPEG ? "image/jpeg" : "image/png")]), data: image))
    }
    /// The synthetic book of a fixture is drawn once.
    private func drawn(_ subject: Subject, on page: CheckPage) async throws -> (CheckDrawing, sources: Data) {
        if let (book, marking) = subject.synthetic {
            let drawn = try await window.drawing(of: book, fixture: Value.record(marking).data, template: template)
            do {
                let drawing = try await drawn.draw(page)
                await drawn.end()
                return (drawing, drawn.sources)
            } catch {
                await drawn.end()
                throw error
            }
        }
        let drawn: any DrawnBook
        if let own { drawn = own } else {
            drawn = try await window.drawing(of: book, fixture: nil, template: template)
            own = drawn
        }
        return (try await drawn.draw(page), drawn.sources)
    }
}
