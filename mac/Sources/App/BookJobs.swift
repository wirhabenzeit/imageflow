import AppKit
import UniformTypeIdentifiers

// MARK: - What the document service says about the book's long jobs

/// A long job's progress line: the stage's text and, when it counts something, how far it is.
struct ServiceProgress: Decodable, Equatable {
    let text: String
    var done: Int? = nil
    var total: Int? = nil
    var cancel: Bool? = nil
}

/// One finding of a print export (an error the PDF carries or a warning the render raised).
struct JobIssue: Decodable, Equatable {
    let message: String
    var code: String? = nil
}

/// The print export's messages: the start acknowledgement, the finished render (a staged PDF and its
/// findings, or why it failed or stopped) and the commit's answer.
struct ExportMessage: Decodable {
    var started: Bool? = nil
    var token: String? = nil
    var path: String? = nil
    var warnings: [JobIssue]? = nil
    var errors: [JobIssue]? = nil
    var error: String? = nil
    var cancelled: Bool? = nil
    var saved: String? = nil
    var discarded: Bool? = nil
}

/// Where a check finding is: a spread (or the cover) and, as far as the check knows, the page and box.
struct FindingPlace: Decodable, Equatable {
    var spread: String? = nil
    var cover: Bool? = nil
    var page: String? = nil
    var box: String? = nil
    var place: String? = nil

    enum CodingKeys: String, CodingKey { case spread, cover, page, box, place = "where" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        spread = try? values.decodeIfPresent(String.self, forKey: .spread)
        cover = try? values.decodeIfPresent(Bool.self, forKey: .cover)
        page = try? values.decodeIfPresent(String.self, forKey: .page)
        box = try? values.decodeIfPresent(String.self, forKey: .box)
        place = try? values.decodeIfPresent(String.self, forKey: .place)
    }

    /// How the place reads in the list: "Pages 16–17 · Full-bleed photo · right page".
    var text: String {
        var parts: [String] = []
        if let place, !place.isEmpty { parts.append(place) } else if cover == true { parts.append("Cover") }
        if let page, !page.isEmpty { parts.append("\(page) page") }
        return parts.joined(separator: " · ")
    }
}

/// One finding of the authoring check, possibly with several places (one per empty box, say).
struct CheckFinding: Decodable, Equatable {
    var code: String? = nil
    var severity: String = "warning"
    var message: String
    var suggestion: String? = nil
    var location: FindingPlace? = nil
    var occurrences: [FindingPlace]? = nil

    /// What it counts for in the badge: one per place.
    var count: Int { max(occurrences?.count ?? 0, 1) }
    var places: [FindingPlace] { occurrences ?? location.map { [$0] } ?? [] }
}

/// The check's messages: the start acknowledgement and the finished report.
struct CheckMessage: Decodable {
    var started: Bool? = nil
    var queued: Bool? = nil
    var state: String? = nil
    var revision: String? = nil
    var issues: [CheckFinding]? = nil
}

/// What the app needs to know about the book as a whole.
struct BookInfo: Decodable, Equatable {
    var title: String
    var hasCover: Bool
    /// The service edits the user's book where it is, not a disposable copy.
    var editsInPlace: Bool? = nil
    var formatLabel: String? = nil
    /// The print size of a spread in millimetres, for zoom relative to print size.
    var sheetWidthMM: Double? = nil
    var sheetHeightMM: Double? = nil
}

// MARK: - The jobs

/// The window's two background jobs, both run by the document service beside the editor: the print export
/// (render, then the user's save panel decides where the PDF lands) and the book check, whose findings drive
/// the status bar's badge. The service reports progress and results as unattributed lines; they arrive in
/// `receive`.
@MainActor
final class BookJobs {
    private unowned let book: BookWindowController
    /// UI checks never open panels or alerts that would wait for a person.
    static let automated = ProcessInfo.processInfo.environment["IMAGEFLOW_TEST_CONTROL"] == "1"

    init(book: BookWindowController) { self.book = book }

    private(set) var info: BookInfo?

    // MARK: Export

    enum ExportPhase { case idle, rendering, reviewing, saving }
    private(set) var phase: ExportPhase = .idle
    private(set) var progress: ServiceProgress?
    private var destination: URL?
    private var cancelRequested = false
    /// What the last export ended with, for checks: the saved path or the failure.
    private(set) var lastOutcome = ""
    var exporting: Bool { phase != .idle }

    /// An export may start: the book is open and no other export runs. The cover PDF needs a cover.
    func canExport(cover: Bool) -> Bool {
        guard !exporting, book.coordinator.ready, !book.coordinator.isFailed, !book.coordinator.isClosing,
              info != nil else { return false }
        return !cover || info?.hasCover == true
    }

    /// Asks where to save (or uses `preset`, which a check passes) and starts the export.
    func export(cover: Bool = false, to preset: URL? = nil) {
        guard canExport(cover: cover) else { NSSound.beep(); return }
        if let preset { begin(cover: cover, url: preset); return }
        let panel = NSSavePanel()
        panel.title = cover ? "Export Cover PDF" : "Export PDF"
        panel.prompt = "Export"
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        let base = (info?.title ?? "Book").replacingOccurrences(of: "[/:\\\\]", with: "-", options: .regularExpression)
        panel.nameFieldStringValue = base + (cover ? " - Cover" : "") + ".pdf"
        panel.beginSheetModal(for: book.window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.begin(cover: cover, url: url) }
        }
    }

    private func begin(cover: Bool, url: URL) {
        guard canExport(cover: cover) else { return }
        destination = url
        cancelRequested = false
        lastOutcome = ""
        phase = .rendering
        progress = ServiceProgress(text: cover ? "Rendering cover…" : "Preparing export…", cancel: true)
        // The live editor saves first, as for any change of the book, so the PDF prints what the canvas shows.
        book.runBookChange("export", extra: ["op": "render", "surface": cover ? "cover" : "content"]) { [weak self] reply in
            MainActor.assumeIsolated {
                guard let self, self.phase == .rendering else { return }
                if let error = reply.error { self.finish("Export failed: \(error)", alert: error); return }
                if self.cancelRequested { self.book.callService(["action": "export", "op": "cancel"]) { _ in } }
            }
        }
        book.refreshChrome()
    }

    /// Stops a running render; the service answers with a cancelled result.
    func cancelExport() {
        guard phase == .rendering else { return }
        cancelRequested = true
        progress = ServiceProgress(text: "Cancelling…")
        book.callService(["action": "export", "op": "cancel"]) { _ in }
        book.refreshChrome()
    }

    private func exportEvent(_ message: ExportMessage) {
        guard exporting else {
            // A result nobody waits for: drop its staging.
            if let token = message.token, message.path != nil {
                book.callService(["action": "export", "op": "discard", "token": token]) { _ in }
            }
            return
        }
        if let error = message.error { finish("Export failed: \(error)", alert: error); return }
        if message.cancelled == true { finish("Export cancelled."); return }
        guard let token = message.token, message.path != nil, phase == .rendering else { return }
        let errors = message.errors ?? []
        let warnings = message.warnings ?? []
        if errors.isEmpty || Self.automated {
            commit(token: token, warnings: warnings.count, errors: errors.count)
            return
        }
        phase = .reviewing
        progress = nil
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Export PDF with errors?"
        var seen = Set<String>()
        let lines = errors.map(\.message).filter { seen.insert($0).inserted }
        alert.informativeText = lines.prefix(6).joined(separator: "\n") + (lines.count > 6 ? "\n… and \(lines.count - 6) more." : "")
            + "\n\nThe PDF may contain missing content or printing problems. Export anyway?"
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Export Anyway")
        alert.beginSheetModal(for: book.window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                if response == .alertSecondButtonReturn {
                    self.commit(token: token, warnings: warnings.count, errors: errors.count)
                } else {
                    self.book.callService(["action": "export", "op": "discard", "token": token]) { _ in }
                    self.finish("Export cancelled.")
                }
            }
        }
        book.refreshChrome()
    }

    private func commit(token: String, warnings: Int, errors: Int) {
        guard let destination else { finish("Export failed: no destination."); return }
        phase = .saving
        progress = ServiceProgress(text: "Saving PDF…")
        book.refreshChrome()
        book.callService(["action": "export", "op": "commit", "token": token, "path": destination.path]) { [weak self] reply in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let error = reply.error { self.finish("Export failed: \(error)", alert: error); return }
                var notice = "PDF saved."
                if errors > 0 { notice += " \(errors) error\(errors == 1 ? "" : "s")." }
                if warnings > 0 { notice += " \(warnings) warning\(warnings == 1 ? "" : "s")." }
                self.lastOutcome = "saved:" + (reply.export?.saved ?? destination.path)
                self.finish(notice)
            }
        }
    }

    private func finish(_ notice: String, alert message: String? = nil) {
        if let message { lastOutcome = "failed:" + message }
        else if notice.hasPrefix("Export cancelled") { lastOutcome = "cancelled" }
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

    /// The last finished report; nil until the first check ends.
    private(set) var report: CheckMessage?
    /// Reports still to come: one per started job and per coalesced re-run.
    private var expected = 0
    private var queuedOutstanding = false
    private var latestRevision: String?
    private var dirtyAt: TimeInterval?
    var checking: Bool { expected > 0 }
    var findings: [CheckFinding] { report?.issues ?? [] }
    var errorCount: Int { findings.filter { $0.severity == "error" }.reduce(0) { $0 + $1.count } }
    var warningCount: Int { findings.filter { $0.severity == "warning" }.reduce(0) { $0 + $1.count } }

    /// What the badge says.
    var badgeText: String {
        guard report != nil else { return "Checking book…" }
        if report?.state == "error", errorCount == 0 { return "Check failed" }
        let parts = [errorCount > 0 ? "\(errorCount) error\(errorCount == 1 ? "" : "s")" : nil,
                     warningCount > 0 ? "\(warningCount) warning\(warningCount == 1 ? "" : "s")" : nil].compactMap { $0 }
        return parts.isEmpty ? "No issues" : parts.joined(separator: " · ")
    }

    /// Every reply names the book's revision; a new one means the book changed and wants a check.
    func note(_ reply: ServiceReply) {
        if let next = reply.book { info = next }
        let revision = reply.revision ?? reply.previews?.lazy.compactMap(ServiceURL.revision).first
        guard let revision, revision != latestRevision else { return }
        latestRevision = revision
        dirtyAt = ProcessInfo.processInfo.systemUptime
    }

    /// The status bar's quarter-second look: a changed book is checked once it has been quiet for a moment.
    func tick() {
        guard let dirtyAt, ProcessInfo.processInfo.systemUptime - dirtyAt > 1.0,
              book.coordinator.ready, !book.coordinator.isClosing, !book.coordinator.isFailed,
              !StatusBarView.workInProgress(book) else { return }
        self.dirtyAt = nil
        runCheck()
    }

    func runCheck() {
        expected += 1
        book.callService(["action": "check", "op": "run"]) { [weak self] reply in
            MainActor.assumeIsolated {
                guard let self else { return }
                if reply.error != nil { self.expected = max(0, self.expected - 1); return }
                if reply.check?.started == false, reply.check?.queued == true {
                    if self.queuedOutstanding { self.expected = max(0, self.expected - 1) } else { self.queuedOutstanding = true }
                }
            }
        }
    }

    private func checkEvent(_ message: CheckMessage) {
        guard message.state != nil else { return }
        expected = max(0, expected - 1)
        queuedOutstanding = false
        report = message
    }

    /// Goes to the spread (or cover) a finding's place names.
    func go(to place: FindingPlace) {
        guard let ids = book.sidebar.state?.ids else { return }
        let id = place.cover == true ? ".cover" : place.spread
        guard let id, let index = ids.firstIndex(of: id) else { NSSound.beep(); return }
        book.goToSheet(index)
    }

    // MARK: Messages from the service

    /// A line the service sent on its own: progress, a finished export or a finished check.
    func receive(_ reply: ServiceReply) {
        if let next = reply.progress, exporting, phase == .rendering, !cancelRequested {
            progress = ServiceProgress(text: next.text, done: next.done, total: next.total, cancel: true)
        }
        if let message = reply.export { exportEvent(message) }
        if let message = reply.check { checkEvent(message) }
        book.refreshChrome()
    }

    /// The service stopped: nothing it was doing will report any more.
    func serviceStopped() {
        phase = .idle
        progress = nil
        expected = 0
    }
}
