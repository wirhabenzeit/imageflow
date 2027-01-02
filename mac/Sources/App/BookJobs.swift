import AppKit
import ImageFlowAppSupport
import ImageFlowBookCheck
import ImageFlowBookCore
import ImageFlowBookPages
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowUI
import Observation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// What a window asks of the two jobs of its book, the export (`BookExports`) and the Book check (`BookChecks`), which every window of the book has in common: the commands, the save panels, the question before a
/// PDF with problems, the printing of a proof, and what is said at the end. What the jobs do and how far they are is theirs.
@MainActor @Observable
final class BookJobs: NSObject, NSMenuItemValidation {
    private unowned let host: BookWindowController
    private let workspace: BookWorkspace, exports: BookExports, checks: BookChecks, bookWindow: NSWindow

    init(host: BookWindowController, workspace: BookWorkspace, editing: BookEditing, bookWindow: NSWindow) {
        (self.host, self.workspace, self.exports, self.checks, self.bookWindow) = (host, workspace, editing.exports, editing.checks, bookWindow)
        asksAboutProblems = host.ports.isAttended
        super.init()
    }

    /// One export runs at a time, so a notification of the next takes the place of the last one's.
    private let noticeID = "export " + UUID().uuidString
    private var notices: WorkNotices { host.services.notices }

    private var info: BookInfo? { workspace.shownSheets?.info }
    private var title: String { info?.title ?? host.folderOfDocument?.deletingPathExtension().lastPathComponent ?? "Book" }

    // MARK: Export

    // The commands of the menu bar and the toolbar.
    @objc func exportContentPDF(_ sender: Any?) { export(cover: false) }
    @objc func exportCoverPDF(_ sender: Any?) { export(cover: true) }
    @objc func exportProofPDF(_ sender: Any?) { exportProof() }
    /// The toolbar's button, which has a cross while an export runs.
    @objc func exportOrCancel(_ sender: Any?) { if exports.isRunning { exports.cancel() } else { export(cover: false) } }
    /// Not `printDocument:`, which AppKit gives to the document before it asks the window for who has a command.
    @objc func printBook(_ sender: Any?) { printProof() }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action == #selector(printBook(_:)) ? canPrint : canExport(cover: item.action == #selector(exportCoverPDF(_:))) }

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
        guard canExport(cover: false) else { host.ports.beep(); return }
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
    /// The choices made last.
    var proofChoices: ProofChoices {
        get { ProofChoices(host.services.preferences) }
        set { newValue.save(to: host.services.preferences) }
    }

    /// Asks where to save (or uses `preset`, which a check passes) and starts the export.
    func export(cover: Bool = false, to preset: URL? = nil) {
        guard canExport(cover: cover) else { host.ports.beep(); return }
        let kind = cover ? BookExports.Kind.cover : .content
        if let preset { return begin(kind, to: preset) }
        askForPlace(cover ? "Export Cover PDF" : "Export PDF", cover ? " - Cover" : "") { [weak self] in self?.begin(kind, to: $0) }
    }
    private func askForPlace(_ title: String, _ suffix: String, _ accessory: NSView? = nil, then begin: @escaping (URL) -> Void) {
        let name = self.title.replacingOccurrences(of: "[/:\\\\]", with: "-", options: .regularExpression) + suffix + ".pdf"
        host.ports.choosePlace(.init(purpose: .exportPDF, title: title, prompt: "Export", name: name, types: [.pdf], folder: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first, accessory: accessory),
                               on: bookWindow) { if let url = $0 { begin(url) } }
    }

    private enum Use { case pdf, proof, print }
    private func begin(_ kind: BookExports.Kind, to place: URL) { begin(kind, to: place, for: kind.isProof ? .proof : .pdf) }
    private func begin(_ kind: BookExports.Kind, to place: URL, for use: Use) {
        // The window may have been closed while it asked for the place.
        guard host.isBookOpen else { return }
        let asks = asksAboutProblems
        // Nobody would answer for a window that is gone.
        let review = { [weak self] (errors: [RenderFinding]) async -> Bool in await self?.mayExport(errors) ?? false }
        guard exports.begin(kind, to: place, review: asks ? review : nil, ended: { [weak self] in self?.finish($0, of: use) }) else {
            // Another window was quicker.
            host.ports.beep()
            printing = nil
            return host.report("This book is being exported already. Export it again when that is done.")
        }
        (exporting, lastOutcome) = (true, "")
        notices.began(noticeID) { [weak bookWindow] in bookWindow?.makeKeyAndOrderFront(nil) }
    }

    /// The question on show, whether to save a PDF with problems.
    let question = ExportQuestion()
    /// Where nobody would answer the PDF is saved.
    var asksAboutProblems: Bool

    /// Asks the user whether to save a PDF with these errors.
    private func mayExport(_ errors: [RenderFinding]) async -> Bool {
        notices.waits(noticeID, .pdfHasProblems)
        return await question.ask(ExportQuestionState(problems: ExportReport.exportErrors(errors), isPreviewsOnly: errors.allSatisfy { $0.code == "source-unavailable" }), in: bookWindow)
    }

    private func finish(_ ending: BookExports.Ending, of use: Use) {
        exporting = false
        switch ending {
        case .saved(let file, let found) where use == .print:
            print(file, found)
            return
        case .saved(let place, let found):
            lastOutcome = "saved:" + place.path
            notices.ended(noticeID, use == .proof ? .proofSaved : .pdfSaved)
            host.report((use == .proof ? "Proof saved." : "PDF saved.") + ExportReport.exportFound(found, isProof: use == .proof))
        case .cancelled(let isWithdrawn):
            lastOutcome = "cancelled"
            notices.ended(noticeID, nil)
            let isPrint = use == .print
            host.report(isWithdrawn ? "\(isPrint ? "Printing" : "Export") cancelled: this book’s template is not trusted any more. \(isPrint ? "Nothing was printed." : "No PDF was saved.")" : isPrint ? "Printing cancelled." : "Export cancelled.")
        case .failed(let message): fail(message, of: use)
        }
        printing = nil
    }
    private func fail(_ message: String, of use: Use) {
        lastOutcome = "failed:" + message
        notices.ended(noticeID, use == .print ? .printFailed : .exportFailed)
        host.report((use == .print ? "Printing failed: " : "Export failed: ") + message)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = use == .print ? "The proof could not be printed" : "The PDF could not be exported"
        alert.informativeText = message
        host.ports.showNews(alert, on: bookWindow)
    }

    // MARK: Print

    /// The print that this window asked for, from its question until the system has the pages or the user has given it up. Its choices.
    private(set) var printing: ProofOptionsState?
    /// A print is a proof on paper, so it needs what a proof needs. What goes to a print service is the PDF.
    var canPrint: Bool { printing == nil && canExport(cover: false) }

    /// Asks how, makes the proof, and hands it to the print panel of the system. The book is committed and saved first, as for every export.
    func printProof() {
        guard canPrint else { host.ports.beep(); return }
        let options = ProofOptionsState(proofChoices, hasCover: info?.hasCover == true), sheet = SheetHost(ProofPrintView(state: options), state: options, dismissed: false)
        options.onAnswer = { [weak sheet] in sheet?.end($0) }
        printing = options
        Task {
            guard await sheet.ask(on: bookWindow), host.isBookOpen else { return printing = nil }
            proofChoices = options.choices
            begin(.proof(title: title, spreadsPerSheet: options.choices.spreadsPerSheet, cover: options.includesCover), to: host.directory.appendingPathComponent("print-\(UUID().uuidString).pdf"), for: .print)
        }
    }
    private func print(_ file: URL, _ found: PrintedBook.Finished) {
        // All of it in memory: the file need not wait for the panel, which may stay open for long.
        let proof = (try? Data(contentsOf: file)).flatMap(PDFDocument.init(data:))
        try? FileManager.default.removeItem(at: file)
        guard host.isBookOpen else {
            notices.ended(noticeID, nil)
            return printing = nil
        }
        guard let proof, proof.pageCount > 0 else {
            printing = nil
            return fail("The proof that was made for it cannot be read.", of: .print)
        }
        notices.ended(noticeID, .proofReady)
        host.ports.print(.init(document: proof, title: title + " - Proof"), on: bookWindow) { [weak self] ending in
            guard let self else { return }
            printing = nil
            switch ending {
            case .printed:
                lastOutcome = "printed"
                host.report("Proof printed." + ExportReport.exportFound(found, isProof: true))
            case .cancelled:
                lastOutcome = "cancelled"
                host.report("Printing cancelled.")
            case .failed: fail("macOS could not print it. The printer’s queue may say why.", of: .print)
            }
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
                if host.ports.isAttended { host.alertSheet("The book was not checked", detail: error.localizedDescription) }
            }
        }
    }

    /// The window is closed. Its export ends, as nobody would be told of it. A check does not: it is of the book.
    func end() {
        notices.windowClosed(noticeID)
        if exporting { exports.stop() }
        question.dismiss()
        printing?.answer(false)
    }
}
