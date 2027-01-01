import AppKit
import ImageFlowAppSupport
import ImageFlowBookCheck
import ImageFlowBookCore
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowUI
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// What a window asks of the two jobs of its book, the export (`BookExports`) and the Book check (`BookChecks`), which every window of the book has in common: the commands, the save panels, the question before a
/// PDF with problems, and what is said at the end. What the jobs do and how far they are is theirs.
@MainActor @Observable
final class BookJobs: NSObject, NSMenuItemValidation {
    private unowned let host: BookWindowController
    private let workspace: BookWorkspace, exports: BookExports, checks: BookChecks, bookWindow: NSWindow
    /// UI checks never open panels or alerts that would wait for a person.
    static let automated = CheckMode.isOn

    init(host: BookWindowController, workspace: BookWorkspace, editing: BookEditing, bookWindow: NSWindow) {
        (self.host, self.workspace, self.exports, self.checks, self.bookWindow) = (host, workspace, editing.exports, editing.checks, bookWindow)
        super.init()
    }

    private var info: BookInfo? { workspace.shownSheets?.info }
    private var title: String { info?.title ?? host.folderOfDocument?.deletingPathExtension().lastPathComponent ?? "Book" }

    // MARK: Export

    // The commands of the menu bar and the toolbar.
    @objc func exportContentPDF(_ sender: Any?) { export(cover: false) }
    @objc func exportCoverPDF(_ sender: Any?) { export(cover: true) }
    @objc func exportProofPDF(_ sender: Any?) { exportProof() }
    /// The toolbar's button, which has a cross while an export runs.
    @objc func exportOrCancel(_ sender: Any?) { if exports.isRunning { exports.cancel() } else { export(cover: false) } }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { canExport(cover: item.action == #selector(exportCoverPDF(_:))) }

    /// This window asked for the export that runs: what it still has to ask is asked here, and it ends with the window.
    private(set) var exporting = false
    /// What the last export of this window ended with, for checks: the saved path or the failure.
    private(set) var lastOutcome = ""

    /// An export may start: the book is open and no other export of it runs. The cover PDF needs a cover.
    func canExport(cover: Bool) -> Bool {
        guard !exports.isRunning, host.isBookOpen else { return false }
        return cover ? info?.hasCover == true : workspace.sheets?.isWithoutSpreads != true
    }

    /// Asks where to save a design proof and how (or uses `preset`, which a check passes), and makes it.
    func exportProof(to preset: URL? = nil) {
        guard canExport(cover: false) else { QuietChecks.beep(); return }
        let options = ProofOptionsState(proofChoices, hasCover: info?.hasCover == true)
        func begin(_ url: URL) {
            proofChoices = options.choices
            self.begin(.proof(title: title, spreadsPerSheet: options.choices.spreadsPerSheet, cover: options.includesCover), to: url)
        }
        if let preset { return begin(preset) }
        // The save panel is AppKit's, with SwiftUI's choices in it: the exporter of SwiftUI has no room for any.
        let accessory = NSHostingView(rootView: ProofOptionsView(state: options))
        accessory.setFrameSize(accessory.fittingSize)
        askForPlace("Export Proof", " - Proof", accessory, then: begin)
    }
    /// The choices made last. Checks have none of the user's, and leave them alone.
    var proofChoices: ProofChoices {
        get { Self.automated ? Self.proofChoicesOfChecks : ProofChoices(.standard) }
        set { if Self.automated { Self.proofChoicesOfChecks = newValue } else { newValue.save(to: .standard) } }
    }
    private static var proofChoicesOfChecks = ProofChoices()

    /// Asks where to save (or uses `preset`, which a check passes) and starts the export.
    func export(cover: Bool = false, to preset: URL? = nil) {
        guard canExport(cover: cover) else { QuietChecks.beep(); return }
        let kind = cover ? BookExports.Kind.cover : .content
        if let preset { return begin(kind, to: preset) }
        askForPlace(cover ? "Export Cover PDF" : "Export PDF", cover ? " - Cover" : "") { [weak self] in self?.begin(kind, to: $0) }
    }
    private func askForPlace(_ title: String, _ suffix: String, _ accessory: NSView? = nil, then begin: @escaping (URL) -> Void) {
        let panel = NSSavePanel()
        panel.title = title
        panel.prompt = "Export"
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = self.title.replacingOccurrences(of: "[/:\\\\]", with: "-", options: .regularExpression) + suffix + ".pdf"
        panel.accessoryView = accessory
        panel.beginSheetModal(for: bookWindow) { response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { begin(url) }
        }
    }

    private func begin(_ kind: BookExports.Kind, to place: URL) {
        // The window may have been closed while it asked for the place.
        guard host.isBookOpen else { return }
        let asks = !Self.automated || asksInChecks, isProof = if case .proof = kind { true } else { false }
        // Nobody would answer for a window that is gone.
        let review = { [weak self] (errors: [RenderFinding]) async -> Bool in await self?.mayExport(errors) ?? false }
        guard exports.begin(kind, to: place, review: asks ? review : nil, ended: { [weak self] in self?.finish($0, isProof: isProof) }) else {
            // Another window was quicker.
            QuietChecks.beep()
            return host.report("This book is being exported already. Export it again when that is done.")
        }
        (exporting, lastOutcome) = (true, "")
    }

    /// The question on show, whether to save a PDF with problems.
    let question = ExportQuestion()
    /// Nobody would answer in most checks: the PDF is saved then.
    var asksInChecks = false

    /// Asks the user whether to save a PDF with these errors.
    private func mayExport(_ errors: [RenderFinding]) async -> Bool {
        await question.ask(ExportQuestionState(problems: ExportReport.exportErrors(errors), isPreviewsOnly: errors.allSatisfy { $0.code == "source-unavailable" }), in: bookWindow)
    }

    private func finish(_ ending: BookExports.Ending, isProof: Bool) {
        exporting = false
        switch ending {
        case .saved(let place, let found):
            lastOutcome = "saved:" + place.path
            host.report((isProof ? "Proof saved." : "PDF saved.") + ExportReport.exportFound(found, isProof: isProof))
        case .cancelled(let isWithdrawn):
            lastOutcome = "cancelled"
            host.report(isWithdrawn ? "Export cancelled: this book’s template is not trusted any more. No PDF was saved." : "Export cancelled.")
        case .failed(let message):
            lastOutcome = "failed:" + message
            host.report("Export failed: " + message)
            guard !Self.automated else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "The PDF could not be exported"
            alert.informativeText = message
            alert.beginSheetModal(for: bookWindow)
        }
    }

    // MARK: Check

    /// Check Book, and Check This Spread with its sheet's ID: the panel of this window shows, and says how far the check is.
    func checkByHand(scope: String? = nil) {
        runCheck()
        host.showCheck(scope: scope)
    }
    /// The check the user asks for. Why there is none is said in the window where they asked; the report of the last one stays.
    func runCheck() {
        let check = checks.checkNow()
        Task { [weak self] in
            do { try await check.value } catch is CancellationError {} catch {
                guard let self, host.isBookOpen else { return }
                host.report("The book was not checked: " + error.localizedDescription)
                if !Self.automated { host.alertSheet("The book was not checked", detail: error.localizedDescription) }
            }
        }
    }

    /// The window is closed. Its export ends, as nobody would be told of it. A check does not: it is of the book.
    func end() {
        if exporting { exports.stop() }
        question.dismiss()
    }
}
