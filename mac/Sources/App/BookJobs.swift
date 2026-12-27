import AppKit
import ImageFlowAgentTools
import ImageFlowBookPages
import ImageFlowUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: - What the document service says about the book's long jobs

// The messages are the protocol's (Protocol/ServiceProtocol.generated.swift); these add how a finding reads and counts.

extension FindingPlace {
    /// How the place reads in the list: "Pages 16–17 · Full-bleed photo · right page".
    var text: String {
        var parts: [String] = []
        if let place, !place.isEmpty { parts.append(place) } else if cover == true { parts.append("Cover") }
        if let page, !page.isEmpty { parts.append("\(page) page") }
        return parts.joined(separator: " · ")
    }
}

extension CheckFinding {
    /// What it counts for in the badge: one per place.
    var count: Int { max(occurrences?.count ?? 0, 1) }
    /// Where in the template a type error is, whose message does not say it: "template/index.tsx:12:5".
    var fileText: String? {
        guard code == "typescript-error", let location, let path = location.path else { return nil }
        return ([path] + [location.line, location.column].compactMap { $0 }.map(String.init)).joined(separator: ":")
    }
    var places: [FindingPlace] { occurrences ?? location.map { [$0] } ?? [] }
}

/// A check's report with the rows its panel lists. `report` is what the badge's state, the export and the checks read.
struct BookReport: Sendable {
    var report: CheckReport
    var rows: [BookCheckRow]

    init(report: CheckReport, rows: [BookCheckRow]) { (self.report, self.rows) = (report, rows) }

    /// Of a book that no page has drawn, or of one the document service checked.
    init(_ report: CheckReport) {
        self.init(report: report, rows: BookCheckRow.grouped((report.issues ?? []).map { finding in
            BookCheckRow.Plain(level: BookCheckRow.Level(rawValue: finding.severity) ?? .warning, code: finding.code, message: finding.message, fix: finding.suggestion,
                               places: finding.places.map { BookCheckRow.Item(key: "", spread: $0.spread, cover: $0.cover, page: $0.page, box: $0.box, path: $0.path, line: $0.line, column: $0.column) })
        }))
    }
}

// MARK: - The jobs

/// The window's two background jobs, both run beside the editor, by the app itself (`SwiftPages+Jobs`) or its document service: the print export
/// (render, then the user's save panel decides where the PDF lands) and the book check, whose findings drive
/// the status bar's badge.
@MainActor
final class BookJobs {
    private unowned let book: BookWindowController
    /// UI checks never open panels or alerts that would wait for a person.
    static let automated = ProcessInfo.processInfo.environment["IMAGEFLOW_TEST_CONTROL"] == "1"

    init(book: BookWindowController) { self.book = book }

    private(set) var info: BookInfo? { didSet { book.chromeChanged() } }

    // MARK: Export

    enum ExportPhase { case idle, rendering, reviewing, saving }
    private(set) var phase: ExportPhase = .idle { didSet { book.chromeChanged() } }
    private(set) var progress: ServiceProgress? { didSet { book.chromeChanged() } }
    /// The previews of photos without a file (Apple Photos, Lightroom) the service is fetching, as it reports them
    /// (`previewProgress`); nil once none are. The status bar shows it while no export or check shows its own.
    private(set) var previewsLoading: ServiceProgress? { didSet { book.chromeChanged() } }
    /// The files that are being copied into the book.
    var importing: ServiceProgress? { didSet { book.chromeChanged() } }
    private var destination: URL?
    private var cancelRequested = false
    /// The export request in flight, which cancelling names.
    private var exportRequest: Int?
    /// The export of a book that the app edits.
    private var exportTask: Task<Void, Never>?
    /// What the last export ended with, for checks: the saved path or the failure.
    private(set) var lastOutcome = ""
    var exporting: Bool { phase != .idle }

    /// An export may start: the book is open and no other export runs. The cover PDF needs a cover.
    func canExport(cover: Bool) -> Bool {
        guard !exporting, book.coordinator.ready, !book.coordinator.isFailed, !book.coordinator.isClosing,
              info != nil else { return false }
        return cover ? info?.hasCover == true : book.sidebar.state?.isWithoutSpreads != true
    }

    /// A proof is made by the app itself, of a book that has spreads.
    var canExportProof: Bool { book.editing != nil && canExport(cover: false) }

    /// Asks where to save a design proof and how (or uses `preset`, which a check passes), and makes it.
    func exportProof(to preset: URL? = nil) {
        guard canExportProof else { NSSound.beep(); return }
        let options = ProofOptionsState(proofChoices, hasCover: info?.hasCover == true)
        if let preset { return begin(proof: options, url: preset) }
        // The save panel is AppKit's, with SwiftUI's choices in it: the exporter of SwiftUI has no room for any.
        let panel = savePanel("Export Proof", " - Proof"), accessory = NSHostingView(rootView: ProofOptionsView(state: options))
        accessory.setFrameSize(accessory.fittingSize)
        panel.accessoryView = accessory
        panel.beginSheetModal(for: book.window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.begin(proof: options, url: url) }
        }
    }
    /// The choices made last. Checks have none of the user's, and leave them alone.
    var proofChoices: ProofChoices {
        get { Self.automated ? Self.proofChoicesOfChecks : ProofChoices(.standard) }
        set { if Self.automated { Self.proofChoicesOfChecks = newValue } else { newValue.save(to: .standard) } }
    }
    private static var proofChoicesOfChecks = ProofChoices()

    private func savePanel(_ title: String, _ suffix: String) -> NSSavePanel {
        let panel = NSSavePanel()
        panel.title = title
        panel.prompt = "Export"
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = (info?.title ?? "Book").replacingOccurrences(of: "[/:\\\\]", with: "-", options: .regularExpression) + suffix + ".pdf"
        return panel
    }

    private func begin(proof options: ProofOptionsState, url: URL) {
        guard canExportProof, let editing = book.editing else { return }
        proofChoices = options.choices
        start(url, "Laying out proof…")
        exportTask = Task { [weak self] in await self?.proof(editing, options, to: url) }
        book.refreshChrome()
    }
    private func start(_ url: URL, _ stage: String) {
        destination = url
        cancelRequested = false
        lastOutcome = ""
        phase = .rendering
        progress = ServiceProgress(text: stage, cancel: true)
    }

    /// Asks where to save (or uses `preset`, which a check passes) and starts the export.
    func export(cover: Bool = false, to preset: URL? = nil) {
        guard canExport(cover: cover) else { NSSound.beep(); return }
        if let preset { begin(cover: cover, url: preset); return }
        let panel = savePanel(cover ? "Export Cover PDF" : "Export PDF", cover ? " - Cover" : "")
        panel.beginSheetModal(for: book.window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.begin(cover: cover, url: url) }
        }
    }

    private func begin(cover: Bool, url: URL) {
        guard canExport(cover: cover) else { return }
        start(url, cover ? "Rendering cover…" : "Preparing export…")
        if let editing = book.editing {
            exportTask = Task { [weak self] in await self?.export(editing, cover: cover, to: url) }
            return book.refreshChrome()
        }
        // The live editor saves first, as for any change of the book, so the PDF prints what the canvas shows.
        book.runExport(surface: cover ? "cover" : "content", sent: { [weak self] id in
            guard let self else { return }
            self.exportRequest = id
            if self.cancelRequested { self.book.cancelRequest(id) }
        }, completion: { [weak self] result in self?.exportEnded(result) })
        book.refreshChrome()
    }

    /// Stops a running render; the service answers with a cancelled result.
    func cancelExport() {
        guard phase == .rendering else { return }
        cancelRequested = true
        progress = ServiceProgress(text: "Cancelling…")
        exportTask?.cancel()
        if let exportRequest { book.cancelRequest(exportRequest) }
        book.refreshChrome()
    }

    /// The template may not reach its sites any more. The pages of an export or a check that runs could go on doing so: both end (docs/decisions/0006).
    func sitesWithdrawn() {
        if phase == .rendering {
            isWithdrawn = true
            cancelExport()
        }
        let again = checks.withdrawn()
        stopUselessCheck()
        book.editing?.pages.endJobs()
        if again { runCheck() }
    }
    private var isWithdrawn = false

    /// The export's reply: a staged PDF and its findings, or why it failed or stopped.
    private func exportEnded(_ result: Result<ExportResult, ServiceFailure>) {
        exportRequest = nil
        defer { book.refreshChrome() }
        guard exporting else {
            // A result nobody waits for: drop its staging.
            if case .success(let reply) = result, let token = reply.token { discard(token) }
            return
        }
        let reply: ExportResult
        switch result {
        case .success(let value): reply = value
        case .failure(let failure):
            // A service that ended under the export: the restarted window says so in its notice.
            if failure.isServiceStop { book.noteForRestart("The PDF export was interrupted. Export again when the book is open.") }
            finish("Export failed: \(failure.message)", alert: failure.message)
            return
        }
        if reply.cancelled == true { finish("Export cancelled."); return }
        guard let token = reply.token, reply.path != nil, phase == .rendering else { return }
        let errors = reply.errors ?? []
        let warnings = reply.warnings ?? []
        if errors.isEmpty || Self.automated {
            commit(token: token, warnings: warnings.count, errors: errors.count)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            if await self.mayExport(errors.map { .init(message: $0.message, code: $0.code) }) { return self.commit(token: token, warnings: warnings.count, errors: errors.count) }
            self.discard(token)
            self.finish("Export cancelled.")
        }
    }

    /// The code of the Electron app that says what an export found.
    private let words = CheckScript(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/agents/agent-checks.js"))
    /// The question on show, whether to save a PDF with problems.
    let question = ExportQuestion()
    /// Nobody would answer in most checks: the PDF is saved then.
    var asksInChecks = false

    /// Asks the user whether to save a PDF with these errors.
    private func mayExport(_ errors: [PrintPlan.Finding]) async -> Bool {
        phase = .reviewing
        progress = nil
        let list: String
        do { list = try await words.exportErrors(JSONEncoder().encode(errors)) } catch { list = errors.map(\.message).joined(separator: "\n") }
        return await question.ask(ExportQuestionState(problems: list, isPreviewsOnly: errors.allSatisfy { $0.code == "source-unavailable" }), in: book.window)
    }

    /// The whole export of a book that the app edits, up to the saved PDF.
    private func export(_ editing: BookEditing, cover: Bool, to place: URL) async {
        await make("PDF saved.", .print, to: place) {
            let copy = try await editing.pages.forPrint { [weak self] done, total in
                Task { @MainActor in self?.exportProgress(ServiceProgress(text: "Preparing originals", done: done, total: total)) }
            }
            let state = await editing.drawings.checkedState()
            exportProgress(ServiceProgress(text: cover ? "Rendering cover…" : "Rendering spreads…"))
            return (copy, {
                let (pdf, found) = try await editing.pages.printed(copy, cover: cover)
                try await copy.checkIsCurrent()
                try Task.checkCancellation()
                if !found.errors.isEmpty, !Self.automated || self.asksInChecks {
                    guard await self.mayExport(found.errors) else { throw CancellationError() }
                    // An agent or a sync may have changed it meanwhile.
                    try await copy.checkIsCurrent()
                }
                return (pdf, found)
            }, { [weak self] found in if !cover { await self?.printed(found, of: state, copy.book.data, editing) } })
        }
    }
    /// A design proof. It saves whatever it finds: the notice says how much is missing or wrong in it.
    private func proof(_ editing: BookEditing, _ options: ProofOptionsState, to place: URL) async {
        await make("Proof saved.", .proof, to: place) {
            let copy = try await editing.pages.forProof()
            return (copy, {
                let made = try await editing.pages.proof(copy, title: self.info?.title ?? "Book", perSheet: options.choices.spreadsPerSheet, cover: options.includesCover) {
                    self.exportProgress(ServiceProgress(text: $0))
                }
                try await copy.checkIsCurrent()
                return made
            }, { _ in })
        }
    }

    private enum Kind { case print, proof }
    /// `prepared` takes the copy of the book, and gives with it what draws it and what is done once the PDF is saved.
    private func make(_ notice: String, _ kind: Kind, to place: URL, _ prepared: () async throws -> (copy: SwiftPages.PrintCopy, draw: () async throws -> (pdf: URL, found: PrintedBook.Finished),
                                                                                                     saved: (PrintedBook.Finished) async -> Void)) async {
        defer {
            exportTask = nil
            book.refreshChrome()
        }
        do {
            await book.sync?.holdBack()
            if let problem = await book.settleForJob() { return finish("Export failed: \(problem)", alert: problem) }
            let (copy, draw, saved) = try await prepared()
            defer { copy.end() }
            let (pdf, found) = try await draw()
            // How often each kind of finding, which the notice only counts.
            let kinds = [("error", found.errors), ("warning", found.warnings)].flatMap { name, all in Dictionary(grouping: all) { $0.code ?? "PDF" }.map { "\($0.value.count) × \(name) \($0.key)" } }.sorted()
            if !kinds.isEmpty { fputs("Export: " + kinds.joined(separator: ", ") + "\n", stderr) }
            try Task.checkCancellation()
            phase = .saving
            progress = ServiceProgress(text: "Saving PDF…")
            book.refreshChrome()
            try await Task.detached(priority: .userInitiated) { try PrintedBook.save(pdf, at: place) }.value
            await saved(found)
            let words = try? await words.exportFound(errors: JSONEncoder().encode(found.errors), warnings: JSONEncoder().encode(found.warnings), isProof: kind == .proof)
            lastOutcome = "saved:" + place.path
            finish(notice + (words ?? Self.counts(found.errors.count, found.warnings.count)))
        } catch {
            if cancelRequested || error is CancellationError || Task.isCancelled { return finish("Export cancelled.") }
            finish("Export failed: \(error.localizedDescription)", alert: error.localizedDescription)
        }
    }

    /// The export has drawn the whole book, with its originals: what it found is the Book check of the book in this state. It says nothing of the cover, nor of the template's
    /// types, which stay as the last check had them; where that was of another book, a check follows.
    private func printed(_ found: PrintedBook.Finished, of state: String, _ book: Data, _ editing: BookEditing) async {
        guard let all = try? await words.exportCheck(errors: JSONEncoder().encode(found.errors), warnings: JSONEncoder().encode(found.warnings), book: book),
              let issues = try? SwiftPages.findings(in: all.diagnostics), let rows = try? JSONDecoder().decode([BookCheckRow].self, from: all.panel) else { return }
        let isSame = await editing.drawings.checkedState() == state, before = isSame ? checks.report(of: state) : nil
        let kept = (before?.report.issues ?? []).filter { ($0.stage == "template" || $0.location?.cover == true) && !issues.contains($0) }
        let report = CheckReport(state: "ready", issues: kept.filter { $0.stage == "template" } + issues + kept.filter { $0.stage != "template" })
        checks.printed(BookReport(report: report, rows: rows.keeping(before?.rows ?? [])), state: before == nil ? nil : state)
    }

    private func discard(_ token: String) {
        book.callService(DiscardExportRequest(token: token)) { _ in }
    }

    private func commit(token: String, warnings: Int, errors: Int) {
        guard let destination else { finish("Export failed: no destination."); return }
        phase = .saving
        progress = ServiceProgress(text: "Saving PDF…")
        book.refreshChrome()
        book.callService(CommitExportRequest(token: token, path: destination.path)) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let failure): self.finish("Export failed: \(failure.message)", alert: failure.message)
            case .success(let reply):
                self.saved(reply.saved, warnings: warnings, errors: errors)
            }
        }
    }
    private func saved(_ path: String, warnings: Int, errors: Int) {
        lastOutcome = "saved:" + path
        finish("PDF saved." + Self.counts(errors, warnings))
    }
    private static func counts(_ errors: Int, _ warnings: Int) -> String {
        [(errors, "error"), (warnings, "warning")].map { count, name in count > 0 ? " \(count) \(name)\(count == 1 ? "" : "s")." : "" }.joined()
    }

    private func finish(_ notice: String, alert message: String? = nil) {
        if let message { lastOutcome = "failed:" + message }
        else if notice.hasPrefix("Export cancelled") { lastOutcome = "cancelled" }
        let notice = isWithdrawn && lastOutcome == "cancelled" ? "Export cancelled: this book’s template is not trusted any more. No PDF was saved." : notice
        isWithdrawn = false
        phase = .idle
        progress = nil
        destination = nil
        cancelRequested = false
        book.report(notice)
        if let message, !Self.automated {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "The PDF could not be exported"
            alert.informativeText = message
            alert.beginSheetModal(for: book.window)
        }
    }

    // MARK: Check

    private var checks = CheckOrder<String, BookReport>() { didSet { book.chromeChanged() } }
    /// The last finished report; nil until the first check ends.
    var report: CheckReport? { checks.report?.report }
    var rows: [BookCheckRow] { checks.report?.rows ?? [] }
    var checking: Bool { checks.running != nil }
    private typealias CheckRun = CheckOrder<String, BookReport>.Run
    /// The last check that was begun, until it has answered or was told to stop.
    private var checkRequest: (run: CheckRun, stop: () -> Void)?
    private var latestRevision: String?
    var findings: [CheckFinding] { report?.issues ?? [] }
    /// Every place of every problem counts. What is only good to know does not (`BookCheckRow.Level.info`).
    var errorCount: Int { rows.count(.error) }
    var warningCount: Int { rows.count(.warning) }

    /// What the badge says.
    var badgeText: String {
        guard report != nil else { return "Checking book…" }
        if report?.state == "error", errorCount == 0 { return "Check failed" }
        return rows.countsText
    }

    /// Every reply names the book's revision; a new one means the book changed and wants a check.
    func note(revision: String?, info next: BookInfo?, isEdit: Bool = false) {
        if let next { info = next }
        guard let revision, revision != latestRevision else { return }
        latestRevision = revision
        let wait = isEdit ? Self.quietTimeOfEdits : Self.quietTime
        checks.changed(at: ProcessInfo.processInfo.systemUptime, quiet: wait)
        stopUselessCheck()
        quiet?.cancel()
        let look = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.checkIfQuiet() } }
        quiet = look
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: look)
    }

    /// The app's own book has changed. `note` follows once the service shows it.
    func bookOutdated() {
        checks.outdated()
        stopUselessCheck()
    }

    private static let quietTime = 1.0
    /// A check draws the whole book: many times the work of the edit before it. Edits that follow each other within this time share one.
    private static let quietTimeOfEdits = 4.0
    private var quiet: DispatchWorkItem?

    /// A changed book is checked once it has been quiet for a moment and no work runs: looked at when that moment is
    /// over, and with every change of what the window is doing (`refreshChrome`).
    func checkIfQuiet() {
        // Asked first: whatever sets `checks` has the bars read again, which comes back here.
        let now = ProcessInfo.processInfo.systemUptime
        if isHeldBack { return }
        guard checks.isDue(at: now), book.coordinator.ready, !book.coordinator.isClosing, !book.coordinator.isFailed,
              !StatusBarView.workInProgress(book), let run = checks.beginDue(at: now) else { return }
        // The window lives until the check has ended: it may be closed meanwhile, and the check still tells it.
        Task { [book] in await check(run); withExtendedLifetime(book) {} }
    }

    /// A check of a book that the app edits first ends what is being typed. One that nobody asked for waits until the user is done.
    private var isHeldBack: Bool { book.editing != nil && book.reportedEditing?.active == true }

    /// The check the user asks for.
    func runCheck() {
        guard let run = checks.beginByHand() else { return }
        stopUselessCheck()
        // The window lives until the check has ended: it may be closed meanwhile, and the check still tells it.
        Task { [book] in await check(run); withExtendedLifetime(book) {} }
    }

    /// Check Book, and Check This Spread with its sheet's ID: the panel shows, and says how far the check is.
    func checkByHand(scope: String? = nil) {
        runCheck()
        book.check.show(scope: scope)
    }

    private func check(_ run: CheckRun) async {
        if checks.isKnown(run, await checkedState()) { return }
        guard checks.isRunning(run) else { return }
        if let editing = book.editing {
            if let report = await editing.drawings.templateReport() { return checkEnded(run, BookReport(report)) }
            guard checks.isRunning(run) else { return }
            // The user has begun to edit since.
            if !run.byHand, isHeldBack { return checks.changed(at: ProcessInfo.processInfo.systemUptime, quiet: 0) }
            if await book.settleForJob() != nil { return checkEnded(run, nil) }
            // What was still being typed is in the book now.
            if checks.isKnown(run, await checkedState()) { return }
            guard checks.isRunning(run) else { return }
            let task = Task { () -> BookReport? in
                let types = await editing.drawings.templateTypes()
                guard !Task.isCancelled else { return nil }
                return await editing.pages.check(types: types)
            }
            checkRequest = (run, { task.cancel() })
            return checkEnded(run, await task.value)
        }
        guard checks.isRunning(run) else { return }
        guard book.serviceAvailable else { return checkEnded(run, nil) }
        let id = book.ask(CheckBookRequest()) { [weak self] result in self?.checkEnded(run, (try? result.get()).map(BookReport.init)) }
        checkRequest = (run, { [weak book] in book?.cancelRequest(id) })
    }
    /// A book of the document service has a new revision with each change, and none twice.
    private func checkedState() async -> String? { await book.editing?.drawings.checkedState() ?? latestRevision }

    /// `report`: nil if the check could not be made.
    private func checkEnded(_ run: CheckRun, _ report: BookReport?) {
        // One that was stopped answers too, maybe after the next one has begun.
        guard checks.isRunning(run) else { return }
        checkRequest = nil
        if let report { checks.finished(run, report, isLasting: report.report.isLasting) } else { checks.gaveUp(run) }
        if checks.isAskedAgain { runCheck() }
        book.refreshChrome()
    }

    /// Has the service end a check whose report nobody waits for any more.
    private func stopUselessCheck() {
        guard let checkRequest, !checks.isRunning(checkRequest.run) else { return }
        self.checkRequest = nil
        checkRequest.stop()
    }

    // MARK: Events from the service

    func exportProgress(_ next: ServiceProgress) {
        if exporting, phase == .rendering, !cancelRequested {
            progress = ServiceProgress(text: next.text, done: next.done, total: next.total, cancel: true)
        }
        book.refreshChrome()
    }

    func previewProgress(_ next: PreviewProgress) {
        if let done = next.done, let total = next.total, total > 0 {
            previewsLoading = ServiceProgress(text: "Loading previews \(done) of \(total)…", done: done, total: total)
        } else {
            previewsLoading = nil
        }
        book.refreshChrome()
    }

    /// The window is closed.
    func end() {
        exportTask?.cancel()
        question.dismiss()
        checkRequest?.stop()
    }

    /// The service stopped: nothing it was doing will report any more.
    func serviceStopped() {
        phase = .idle
        progress = nil
        previewsLoading = nil
        exportRequest = nil
        checkRequest = nil
        checks.stopped()
    }
}
