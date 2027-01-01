import AppKit
import ImageFlowAgentTools
import ImageFlowAppSupport
import ImageFlowBookCore
import ImageFlowBookPages
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowUI
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// What the status bar says of a job under way.
struct JobProgress: Equatable {
    let text: String
    var done: Int? = nil
    var total: Int? = nil
    var cancel: Bool? = nil
}

/// What `BookJobs` asks of its window.
@MainActor
protocol JobsHost: AnyObject {
    /// The user has something open on the page, or is typing or dragging there.
    var isEditingInPage: Bool { get }
    /// The editor opens or leaves a sheet, or pictures are drawn: a check that nobody asked for waits for that.
    var isDrawing: Bool { get }
    /// The book is open, and is not being closed.
    var isBookOpen: Bool { get }
    /// Enters what is being typed. Otherwise says why not, which the user has been told.
    func settleForJob(isAskedFor: Bool) async -> String?
    /// No version of another Mac comes into the book while it is printed.
    func holdSyncBack() async
    func showCheck(scope: String?)
    func report(_ message: String)
    /// An export has begun or ended.
    func exportingChanged()
}

// MARK: - The jobs

/// The window's two background jobs, both run beside the editor, by `SwiftPages+Jobs`: the print export
/// (render, then the user's save panel decides where the PDF lands) and the book check, whose findings drive
/// the status bar's badge.
@MainActor @Observable
final class BookJobs: NSObject, NSMenuItemValidation {
    private unowned let host: any JobsHost
    private let workspace: BookWorkspace, editing: BookEditing, bookWindow: NSWindow
    /// UI checks never open panels or alerts that would wait for a person.
    static let automated = CheckMode.isOn

    init(host: any JobsHost, workspace: BookWorkspace, editing: BookEditing, bookWindow: NSWindow) {
        (self.host, self.workspace, self.editing, self.bookWindow) = (host, workspace, editing, bookWindow)
        super.init()
    }

    private(set) var info: BookInfo?

    // MARK: Export

    // The commands of the menu bar and the toolbar.
    @objc func exportContentPDF(_ sender: Any?) { export(cover: false) }
    @objc func exportCoverPDF(_ sender: Any?) { export(cover: true) }
    @objc func exportProofPDF(_ sender: Any?) { exportProof() }
    /// The toolbar's button, which has a cross while an export runs.
    @objc func exportOrCancel(_ sender: Any?) { if exporting { cancelExport() } else { export(cover: false) } }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { canExport(cover: item.action == #selector(exportCoverPDF(_:))) }

    enum ExportPhase { case idle, rendering, reviewing, saving }
    private(set) var phase: ExportPhase = .idle { didSet { if (oldValue == .idle) != (phase == .idle) { host.exportingChanged() } } }
    private(set) var progress: JobProgress?
    /// The previews of photos without a file (Apple Photos, Lightroom) that are being fetched; nil once none are. The status bar shows it while no export or check shows its own.
    private(set) var previewsLoading: JobProgress?
    /// The files that are being copied into the book.
    var importing: JobProgress?
    private var destination: URL?
    private var cancelRequested = false
    private var exportTask: Task<Void, Never>?
    /// What the last export ended with, for checks: the saved path or the failure.
    private(set) var lastOutcome = ""
    var exporting: Bool { phase != .idle }

    /// An export may start: the book is open and no other export runs. The cover PDF needs a cover.
    func canExport(cover: Bool) -> Bool {
        guard !exporting, host.isBookOpen,
              info != nil else { return false }
        return cover ? info?.hasCover == true : workspace.sheets?.isWithoutSpreads != true
    }

    /// Asks where to save a design proof and how (or uses `preset`, which a check passes), and makes it.
    func exportProof(to preset: URL? = nil) {
        guard canExport(cover: false) else { QuietChecks.beep(); return }
        let options = ProofOptionsState(proofChoices, hasCover: info?.hasCover == true)
        if let preset { return begin(proof: options, url: preset) }
        // The save panel is AppKit's, with SwiftUI's choices in it: the exporter of SwiftUI has no room for any.
        let panel = savePanel("Export Proof", " - Proof"), accessory = NSHostingView(rootView: ProofOptionsView(state: options))
        accessory.setFrameSize(accessory.fittingSize)
        panel.accessoryView = accessory
        panel.beginSheetModal(for: bookWindow) { [weak self] response in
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
        guard canExport(cover: false) else { return }
        proofChoices = options.choices
        start(url, "Laying out proof…")
        exportTask = Task { [weak self, editing] in await self?.proof(editing, options, to: url) }
    }
    private func start(_ url: URL, _ stage: String) {
        destination = url
        cancelRequested = false
        lastOutcome = ""
        phase = .rendering
        progress = JobProgress(text: stage, cancel: true)
    }

    /// Asks where to save (or uses `preset`, which a check passes) and starts the export.
    func export(cover: Bool = false, to preset: URL? = nil) {
        guard canExport(cover: cover) else { QuietChecks.beep(); return }
        if let preset { begin(cover: cover, url: preset); return }
        let panel = savePanel(cover ? "Export Cover PDF" : "Export PDF", cover ? " - Cover" : "")
        panel.beginSheetModal(for: bookWindow) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.begin(cover: cover, url: url) }
        }
    }

    private func begin(cover: Bool, url: URL) {
        guard canExport(cover: cover) else { return }
        start(url, cover ? "Rendering cover…" : "Preparing export…")
        exportTask = Task { [weak self, editing] in await self?.export(editing, cover: cover, to: url) }
    }

    /// Stops a running render.
    func cancelExport() {
        guard phase == .rendering else { return }
        cancelRequested = true
        progress = JobProgress(text: "Cancelling…")
        exportTask?.cancel()
    }

    /// The template may not reach its sites any more. The pages of an export or a check that runs could go on doing so: both end (docs/decisions/0006).
    func sitesWithdrawn() {
        if phase == .rendering {
            isWithdrawn = true
            cancelExport()
        }
        let again = checks.withdrawn()
        stopUselessCheck()
        editing.pages.endJobs()
        if again { runCheck() }
    }
    private var isWithdrawn = false

    /// The question on show, whether to save a PDF with problems.
    let question = ExportQuestion()
    /// Nobody would answer in most checks: the PDF is saved then.
    var asksInChecks = false

    /// Asks the user whether to save a PDF with these errors.
    private func mayExport(_ errors: [PrintPlan.Finding]) async -> Bool {
        phase = .reviewing
        progress = nil
        return await question.ask(ExportQuestionState(problems: ExportReport.exportErrors(errors), isPreviewsOnly: errors.allSatisfy { $0.code == "source-unavailable" }), in: bookWindow)
    }

    /// The whole export, up to the saved PDF.
    private func export(_ editing: BookEditing, cover: Bool, to place: URL) async {
        await make("PDF saved.", .print, to: place) {
            let copy = try await editing.pages.forPrint { [weak self] done, total in
                Task { @MainActor in self?.exportProgress(JobProgress(text: "Preparing originals", done: done, total: total)) }
            }
            let state = await editing.drawings.checkedState()
            exportProgress(JobProgress(text: cover ? "Rendering cover…" : "Rendering spreads…"))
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
                    self.exportProgress(JobProgress(text: $0))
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
        defer { exportTask = nil }
        do {
            await host.holdSyncBack()
            if let problem = await host.settleForJob(isAskedFor: true) { return finish("Export failed: \(problem)", alert: problem) }
            let (copy, draw, saved) = try await prepared()
            defer { copy.end() }
            let (pdf, found) = try await draw()
            // How often each kind of finding, which the notice only counts.
            let kinds = [("error", found.errors), ("warning", found.warnings)].flatMap { name, all in Dictionary(grouping: all) { $0.code ?? "PDF" }.map { "\($0.value.count) × \(name) \($0.key)" } }.sorted()
            if !kinds.isEmpty { fputs("Export: " + kinds.joined(separator: ", ") + "\n", stderr) }
            try Task.checkCancellation()
            phase = .saving
            progress = JobProgress(text: "Saving PDF…")
            try await Task.detached(priority: .userInitiated) { try PrintedBook.save(pdf, at: place) }.value
            await saved(found)
            lastOutcome = "saved:" + place.path
            finish(notice + ExportReport.exportFound(found, isProof: kind == .proof))
        } catch {
            if cancelRequested || error is CancellationError || Task.isCancelled { return finish("Export cancelled.") }
            finish("Export failed: \(error.localizedDescription)", alert: error.localizedDescription)
        }
    }

    /// The export has drawn the whole book, with its originals: what it found is the Book check of the book in this state. It says nothing of the cover, nor of the template's
    /// types, which stay as the last check had them; where that was of another book, a check follows.
    private func printed(_ found: PrintedBook.Finished, of state: String, _ book: Data, _ editing: BookEditing) async {
        guard let all = try? await ExportReport.exportCheck(found, book: book) else { return }
        let issues = all.findings
        let isSame = await editing.drawings.checkedState() == state, before = isSame ? checks.report(of: state) : nil
        let kept = (before?.report.issues ?? []).filter { ($0.stage == "template" || $0.location?.cover == true) && !issues.contains($0) }
        let report = CheckReport(state: "ready", issues: kept.filter { $0.stage == "template" } + issues + kept.filter { $0.stage != "template" })
        checks.printed(BookReport(report: report, rows: all.rows.keeping(before?.rows ?? [])), state: before == nil ? nil : state)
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
        host.report(notice)
        if let message, !Self.automated {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "The PDF could not be exported"
            alert.informativeText = message
            alert.beginSheetModal(for: bookWindow)
        }
    }

    // MARK: Check

    private var checks = CheckOrder<String, BookReport>() { didSet { checkSoon() } }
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

    /// A new revision means the book changed and wants a check.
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

    /// The book has changed. `note` follows once it is drawn.
    func bookOutdated() {
        checks.outdated()
        stopUselessCheck()
    }

    private static let quietTime = 1.0
    /// A check draws the whole book: many times the work of the edit before it. Edits that follow each other within this time share one.
    private static let quietTimeOfEdits = 4.0
    private var quiet: DispatchWorkItem?

    /// A changed book is checked once it has been quiet for a moment and no work runs: looked at when that moment is
    /// over (`note`), and when anything has ended that it waited for (`checkSoon`).
    func checkIfQuiet() {
        // Asked first: whatever sets `checks` comes back here.
        let now = ProcessInfo.processInfo.systemUptime
        if isHeldBack { return }
        guard checks.isDue(at: now), host.isBookOpen,
              !host.isDrawing, let run = checks.beginDue(at: now) else { return }
        // The window lives until the check has ended: it may be closed meanwhile, and the check still tells it.
        Task { [host] in await check(run); withExtendedLifetime(host) {} }
    }

    /// Something that a check waits for may have ended: the editor opened or left a sheet, pictures were drawn, another check ended. It is looked at once for all that ends together.
    func checkSoon() {
        guard !isLookDue else { return }
        isLookDue = true
        DispatchQueue.main.async { [weak self] in
            self?.isLookDue = false
            self?.checkIfQuiet()
        }
    }
    private var isLookDue = false

    /// A check first ends what is being typed. One that nobody asked for waits until the user is done, and ends nothing in the page.
    private var isHeldBack: Bool { host.isEditingInPage }

    /// The check the user asks for.
    func runCheck() {
        guard let run = checks.beginByHand() else { return }
        stopUselessCheck()
        // The window lives until the check has ended: it may be closed meanwhile, and the check still tells it.
        Task { [host] in await check(run); withExtendedLifetime(host) {} }
    }

    /// Check Book, and Check This Spread with its sheet's ID: the panel shows, and says how far the check is.
    func checkByHand(scope: String? = nil) {
        runCheck()
        host.showCheck(scope: scope)
    }

    private func check(_ run: CheckRun) async {
        if checks.isKnown(run, await checkedState()) { return }
        guard checks.isRunning(run) else { return }
        if let report = await editing.drawings.templateReport() { return checkEnded(run, BookReport(report)) }
        guard checks.isRunning(run) else { return }
        // The user has begun to edit since.
        if !run.byHand, isHeldBack { return checks.changed(at: ProcessInfo.processInfo.systemUptime, quiet: 0) }
        // An edit of the page that comes after this makes the next check due.
        if await host.settleForJob(isAskedFor: run.byHand) != nil { return checkEnded(run, nil) }
        // What was still being typed is in the book now.
        if checks.isKnown(run, await checkedState()) { return }
        guard checks.isRunning(run) else { return }
        let hasCover = info?.hasCover == true
        let task = Task { () -> BookReport? in
            let types = await editing.drawings.templateTypes()
            guard !Task.isCancelled else { return nil }
            return await editing.pages.check(types: types, cover: hasCover)
        }
        checkRequest = (run, { task.cancel() })
        checkEnded(run, await task.value)
    }
    private func checkedState() async -> String? { await editing.drawings.checkedState() }

    /// `report`: nil if the check could not be made.
    private func checkEnded(_ run: CheckRun, _ report: BookReport?) {
        // One that was stopped answers too, maybe after the next one has begun.
        guard checks.isRunning(run) else { return }
        checkRequest = nil
        if let report { checks.finished(run, report, isLasting: report.report.isLasting) } else { checks.gaveUp(run) }
        if checks.isAskedAgain { runCheck() }
    }

    /// Ends a check whose report nobody waits for any more.
    private func stopUselessCheck() {
        guard let checkRequest, !checks.isRunning(checkRequest.run) else { return }
        self.checkRequest = nil
        checkRequest.stop()
    }

    // MARK: Progress

    func exportProgress(_ next: JobProgress) {
        if exporting, phase == .rendering, !cancelRequested {
            progress = JobProgress(text: next.text, done: next.done, total: next.total, cancel: true)
        }
    }

    func previewProgress(done: Int?, total: Int?) {
        if let done, let total, total > 0 {
            previewsLoading = JobProgress(text: "Loading previews \(done) of \(total)…", done: done, total: total)
        } else {
            previewsLoading = nil
        }
    }

    /// The window is closed.
    func end() {
        exportTask?.cancel()
        question.dismiss()
        checkRequest?.stop()
    }
}
