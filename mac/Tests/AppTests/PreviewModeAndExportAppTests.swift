#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowPageChannel
import ImageFlowUI
import PDFKit
import XCTest

/// The presentation of a book (mac/checks/preview-mode.mjs), and what is exported from an open book: its PDFs, the design proof, and the question before a PDF with problems (mac/checks/export.mjs).
@MainActor
final class PreviewModeAndExportAppTests: DrawnBookTestCase {
    // A cover needs a book of enough pages.
    override class var sheets: Set<String>? { nil }

    // MARK: The presentation

    /// The presentation as its page has it.
    @MainActor
    private struct Show {
        let book: BookWindowController, presentation: BookPresentation

        func evaluate(_ script: String) async -> String { (try? await book.engine.evaluate(presentation.view, "String(\(script))")).flatMap(\.self) ?? "" }
        /// The page listens for keys itself. No key of AppKit's is sent: the app never has the keyboard here.
        func press(_ key: String) async { _ = await evaluate("window.dispatchEvent(new KeyboardEvent('keydown', { key: '\(key)', bubbles: true, cancelable: true }))") }
        /// A click at a part of the width.
        func click(_ part: Double) async {
            _ = await evaluate("document.querySelector('.presentation').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, detail: 1, clientX: innerWidth * \(part), clientY: innerHeight / 2 }))")
        }
        func indicator() async -> String { await evaluate("document.querySelector('.presentation-indicator')?.textContent ?? ''") }
        func has(_ selector: String) async -> Bool { await evaluate("!!document.querySelector('\(selector)')") == "true" }
    }
    private func shown(_ book: BookWindowController) async throws -> Show {
        try await wait(for: "the presentation") { book.bookPresentation?.page.isConnected == true }
        let show = Show(book: book, presentation: try XCTUnwrap(book.bookPresentation))
        try await wait(for: "its frame") { await show.evaluate("document.querySelector('iframe')?.getAttribute('sandbox')") == "allow-scripts allow-same-origin" }
        return show
    }
    /// Waits until this sheet is on show and drawn, and the page says its place in the book.
    private func wait(for sheet: String, at index: Int, of count: Int, in show: Show, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait(for: "sheet \(sheet) on show", file: file, line: line) {
            guard show.presentation.sheet == sheet, await show.indicator().contains(" · \(index + 1) / \(count)") else { return false }
            return await !show.has(".presentation-message")
        }
    }
    private func ready(toPresent book: BookWindowController) async throws { try await wait(for: "a book that can be presented", within: 60) { isLive(book) && book.offersPresentation } }

    func testThePresentationIsPagedZoomedAndLeavesTheEditorOnItsLastSheet() async throws {
        let (_, book) = try await open(starterBook()), bar = menus(book.bookWindow)
        try await ready(toPresent: book)
        let sheets = ids(book), count = sheets.count
        XCTAssertEqual(sheets.first, ".cover")
        book.goToSheet(2)
        try await ready(toPresent: book)
        XCTAssertEqual(book.requested, 2)

        try bar.choose("View", "Presentation")
        let show = try await shown(book)
        XCTAssertTrue(BookPresentation.current === show.presentation)
        XCTAssertTrue(show.presentation.window.isVisible)
        XCTAssertEqual(show.presentation.window.frame, (book.bookWindow.screen ?? NSScreen.main)?.frame, "It fills the screen")
        XCTAssertTrue(try bar.offers("View", "End Presentation"))
        try await wait(for: sheets[2], at: 2, of: count, in: show)

        for (key, at) in [("ArrowRight", 3), ("ArrowLeft", 2), (" ", 3)] {
            await show.press(key)
            try await wait(for: sheets[at], at: at, of: count, in: show)
        }
        for (part, at) in [(0.2, 2), (0.8, 3)] {
            await show.click(part)
            try await wait(for: sheets[at], at: at, of: count, in: show)
        }
        // At either end the key on does nothing: the one back leads to the sheet next to the end.
        for (end, on, back, at, next) in [("Home", "ArrowLeft", "ArrowRight", 0, 1), ("End", "ArrowRight", "ArrowLeft", count - 1, count - 2)] {
            await show.press(end)
            try await wait(for: sheets[at], at: at, of: count, in: show)
            await show.press(on)
            await show.press(back)
            try await wait(for: sheets[next], at: next, of: count, in: show)
        }

        // The commands of the View menu, for which the app has to have the keyboard, end here.
        show.presentation.zoom(PageAsksPresentationZoom(command: "zoom-in"))
        try await wait(for: "it is larger") { await show.has(".presentation-zoomed") }
        let larger = await show.indicator()
        XCTAssertTrue(larger.hasSuffix("%") && !larger.hasSuffix(" 100%"), larger)
        show.presentation.zoom(PageAsksPresentationZoom(command: "zoom-out"))
        try await wait(for: "it is smaller again") { await show.indicator() != larger }
        show.presentation.zoom(PageAsksPresentationZoom(command: "zoom-in"))
        show.presentation.zoom(PageAsksPresentationZoom(command: "zoom-fit"))
        try await wait(for: "all of the sheet") { await !show.has(".presentation-zoomed") }

        // The overview takes the first Escape.
        await show.press("g")
        try await wait(for: "the overview") { await show.has(".presentation-overview") }
        await show.press("Escape")
        try await wait(for: "the sheet again") { await !show.has(".presentation-overview") }
        XCTAssertFalse(show.presentation.isEnded)
        await show.press("Escape")
        try await wait(for: "the end") { book.bookPresentation == nil }
        XCTAssertTrue(show.presentation.isEnded)
        XCTAssertNil(BookPresentation.current)
        XCTAssertFalse(show.presentation.window.isVisible)
        XCTAssertEqual(book.requested, count - 2, "The editor is on the sheet shown last")
        try await ready(toPresent: book)
        XCTAssertTrue(try bar.offers("View", "Presentation"))
    }

    func testThePresentationFollowsWhatIsChangedMeanwhile() async throws {
        let folder = try starterBook(), (_, book) = try await open(folder)
        try await ready(toPresent: book)
        let sheets = ids(book), count = sheets.count, gone = count - 2
        XCTAssertTrue(book.present(from: sheets[gone]))
        let show = try await shown(book)
        try await wait(for: sheets[gone], at: gone, of: count, in: show)

        // Another program takes away the sheet on show.
        try editProject(of: folder) { project in
            var spreads = try XCTUnwrap(project["spreads"] as? [[String: Any]])
            spreads.removeAll { $0["id"] as? String == sheets[gone] }
            project["spreads"] = spreads
        }
        try await wait(for: "the book without the sheet") { await show.indicator().contains(" / \(count - 1)") }
        XCTAssertEqual(ids(book).count, count - 1)
        await show.press("Home")
        try await wait(for: sheets[0], at: 0, of: count - 1, in: show)
        await show.press("End")
        try await wait(for: sheets[count - 1], at: count - 2, of: count - 1, in: show)

        // A change of the template loads the page again, on the same sheet. One that declares no sites asks nothing.
        try edit("template/index.tsx", of: folder) { try replace(Self.sites, with: "", in: &$0) }
        let revision = book.workspace.currentRevision
        try edit("template/styles.css", of: folder) { $0 += "\n.presentation-probe { color: red; }\n" }
        try await wait(for: "the changed template") { book.workspace.currentRevision != revision }
        try await wait(for: sheets[count - 1], at: count - 2, of: count - 1, in: show)

        book.togglePresentation()
        XCTAssertNil(book.bookPresentation)
        XCTAssertTrue(show.presentation.isEnded)
    }

    func testClosingTheBookEndsThePresentation() async throws {
        let folder = try starterBook()
        // Once its page is there, and while it is still loading.
        for isLoaded in [true, false] {
            let (document, book) = try await open(folder)
            try await ready(toPresent: book)
            book.presentFromBeginning()
            let presentation = try XCTUnwrap(book.bookPresentation)
            if isLoaded {
                let show = try await shown(book)
                try await wait(for: ".cover", at: 0, of: ids(book).count, in: show)
            }
            try await close(document)
            XCTAssertTrue(presentation.isEnded)
            XCTAssertNil(BookPresentation.current)
            XCTAssertFalse(presentation.window.isVisible)
        }
    }

    // MARK: Exports

    private func ended(_ book: BookWindowController, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait(for: "the end of the export", within: 180, file: file, line: line) { !book.jobs.exporting && !book.jobs.lastOutcome.isEmpty }
    }
    private func pdf(_ file: URL, line: UInt = #line) throws -> PDFDocument {
        let data = try Data(contentsOf: file)
        XCTAssertTrue(data.starts(with: Data("%PDF-".utf8)), file.lastPathComponent, line: line)
        let pdf = try XCTUnwrap(PDFDocument(data: data), file.lastPathComponent, line: line)
        XCTAssertGreaterThan(pdf.pageCount, 0, line: line)
        return pdf
    }
    /// In mm, the shorter side first.
    private func sizes(_ pdf: PDFDocument) -> [[Int]] {
        (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.bounds(for: .mediaBox) }.map { [$0.width, $0.height].map { Int(($0 / 72 * 25.4).rounded()) }.sorted() }
    }

    func testTheProofHasTheChosenNumberOfSpreadsOnItsPages() async throws {
        let (_, book) = try await open(starterBook()), jobs = book.jobs, choices = jobs.proofChoices
        defer { jobs.proofChoices = choices }
        try await wait(for: "a book that can be exported", within: 60) { isLive(book) && jobs.canExport(cover: false) }
        let spreads = ids(book).filter { !$0.hasPrefix(".") }.count
        XCTAssertEqual([choices.spreadsPerSheet, choices.includesCover ? 1 : 0, book.workspace.shownSheets?.info.hasCover == true ? 1 : 0], [4, 1, 1])

        // Four spreads to a page, after the cover on its own.
        let proof = folder.appendingPathComponent("proof.pdf")
        jobs.exportProof(to: proof)
        XCTAssertTrue(jobs.exporting)
        try await ended(book)
        XCTAssertEqual(jobs.lastOutcome, "saved:" + proof.path)
        XCTAssertTrue(book.statusText.hasPrefix("Proof saved."), book.statusText)
        let pages = sizes(try pdf(proof))
        XCTAssertEqual(pages, Array(repeating: [210, 297], count: 1 + (spreads + 3) / 4))

        // Another number, without the cover. The choices are offered again.
        let dense = folder.appendingPathComponent("dense.pdf")
        jobs.proofChoices.choose(spreadsPerSheet: 12)
        jobs.proofChoices.includesCover = false
        jobs.exportProof(to: dense)
        try await ended(book)
        XCTAssertEqual(jobs.lastOutcome, "saved:" + dense.path)
        XCTAssertEqual(try pdf(dense).pageCount, (spreads + 11) / 12)
        XCTAssertEqual(jobs.proofChoices.spreadsPerSheet, 12)
        XCTAssertFalse(jobs.proofChoices.includesCover)
    }

    /// Nothing is printed here: what would be is taken by `Answers`, and at the end goes through the system's own operation into a file.
    func testPrintAsksHowAndHandsTheProofToTheSystem() async throws {
        let (document, book) = try await open(starterBook()), jobs = book.jobs, choices = jobs.proofChoices, bar = menus(book.bookWindow), answers = Answers()
        defer { jobs.proofChoices = choices }
        try await wait(for: "a book that can be printed", within: 60) { isLive(book) && jobs.canPrint }
        let spreads = ids(book).filter { !$0.hasPrefix(".") }.count
        func left() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: book.directory.path).filter { $0.hasPrefix("print-") } }

        try await answers.whileAsked {
            try bar.choose("File", "Print…")
            XCTAssertFalse(try bar.offers("File", "Print…"), "One at a time")
            try await answer(false, toPrintIn: book)
            try await wait(for: "the end of it") { jobs.canPrint }
            XCTAssertEqual(answers.printed.count, 0)
            XCTAssertEqual(jobs.lastOutcome, "", "Nothing was made")

            try bar.choose("File", "Print…")
            try await answer(true, toPrintIn: book) { $0.choices.choose(spreadsPerSheet: 12) }
            try await wait(for: "the print", within: 120) { jobs.printing == nil }
            XCTAssertEqual([jobs.lastOutcome, answers.printed.first?.title], ["printed", (book.workspace.shownSheets?.info.title ?? "") + " - Proof"])
            XCTAssertTrue(book.statusText.hasPrefix("Proof printed."), book.statusText)
            XCTAssertEqual(answers.printed.first?.document.pageCount, 1 + (spreads + 11) / 12)
            XCTAssertEqual(jobs.proofChoices.spreadsPerSheet, 12, "It is offered again")

            for (ending, outcome, says) in [(AppPorts.Printed.cancelled, "cancelled", "Printing cancelled."), (.failed, "failed:", "Printing failed: ")] {
                answers.printing = ending
                jobs.printProof()
                try await answer(true, toPrintIn: book)
                try await wait(for: "the end of the print", within: 120) { jobs.printing == nil }
                XCTAssertTrue(jobs.lastOutcome.hasPrefix(outcome) && book.statusText.hasPrefix(says), jobs.lastOutcome + " " + book.statusText)
            }
            XCTAssertEqual(answers.alerts, ["The proof could not be printed"], "Who cancels knows it")

            jobs.printProof()
            try await answer(true, toPrintIn: book)
            try await wait(for: "the proof is being made") { jobs.exporting }
            XCTAssertFalse(jobs.canPrint)
            book.editing.exports.cancel()
            try await wait(for: "the end of it", within: 60) { jobs.canPrint }
            XCTAssertEqual([jobs.lastOutcome, book.statusText], ["cancelled", "Printing cancelled."])
            XCTAssertEqual(answers.printed.count, 3, "It never came to the system")
            XCTAssertEqual(try left(), [])

            // The window goes while it asks.
            jobs.printProof()
            try await wait(for: "the question") { book.bookWindow.attachedSheet?.sheetState(ProofOptionsState.self) != nil }
            jobs.end()
            try await wait(for: "the question is gone") { book.bookWindow.attachedSheet == nil && jobs.printing == nil }
        }

        let operation = try XCTUnwrap(PrintRun.operation(for: XCTUnwrap(answers.printed.first))), paper = folder.appendingPathComponent("paper.pdf")
        (operation.showsPrintPanel, operation.showsProgressPanel) = (false, false)
        operation.printInfo.jobDisposition = .save
        operation.printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = paper
        XCTAssertTrue(operation.run())
        XCTAssertEqual(try pdf(paper).pageCount, answers.printed.first?.document.pageCount)
        XCTAssertEqual(operation.jobTitle, answers.printed.first?.title)
        try await close(document)
    }

    func testTheCoverIsAPDFOfItsOwnAndAnExportCanBeCancelled() async throws {
        let (_, book) = try await open(starterBook()), jobs = book.jobs
        // The starter's own is blank.
        let isTitled = await book.editing.edit([.setParameter(ParameterAddress(sheet: coverID, key: "title"), to: .text("Our Summer"))], basedOn: book.workspace.currentRevision.map { BookRevision(id: $0) })
        XCTAssertTrue(isTitled)
        try await drawn(book)
        try await wait(for: "a cover that can be exported", within: 60) { isLive(book) && jobs.canExport(cover: true) }
        let cover = folder.appendingPathComponent("cover.pdf")
        let answers = Answers()
        try await away(answers) { notices in
            jobs.export(cover: true, to: cover)
            try await ended(book)
            XCTAssertEqual(answers.notices, [.pdfSaved])
            // The user is there, or wants none.
            notices.isInFront = { true }
            jobs.export(cover: true, to: cover)
            try await ended(book)
            notices.isInFront = { false }
            try services.settings.set(notifiesOfLongWork: false)
            jobs.export(cover: true, to: cover)
            try await ended(book)
            XCTAssertEqual(answers.notices.count, 1)
        }
        XCTAssertEqual(jobs.lastOutcome, "saved:" + cover.path)
        let sheet = try pdf(cover)
        XCTAssertEqual(sheet.pageCount, 1)
        XCTAssertTrue(sheet.string?.contains("Our Summer") == true, sheet.string ?? "no text")

        let content = folder.appendingPathComponent("content.pdf")
        let cancelled = Answers()
        try await away(cancelled) { _ in
            jobs.export(to: content)
            XCTAssertTrue(jobs.exporting)
            book.editing.exports.cancel()
            try await ended(book)
        }
        XCTAssertEqual(cancelled.notices, [], "Who cancels knows it")
        XCTAssertEqual(jobs.lastOutcome, "cancelled")
        XCTAssertFalse(FileManager.default.fileExists(atPath: content.path), "Nothing is saved")
        try await wait(for: "another export is offered") { jobs.canExport(cover: false) }
    }

    /// Opens the book, takes away the original of a photo that it shows, and exports it. Returns once ImageFlow asks whether to.
    private func asked(aboutThePDF place: URL, as file: URL) async throws -> (book: BookWindowController, question: ExportQuestionState) {
        let (_, book) = try await open(place), jobs = book.jobs
        try await drawn(book)
        let photo = try XCTUnwrap(book.assets?.photos.first { !$0.sheets.isEmpty }?.source)
        let listed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: place.appendingPathComponent("photos.json"))) as? [String: [String: Any]])
        try FileManager.default.removeItem(at: place.appendingPathComponent(XCTUnwrap(listed[photo]?["path"] as? String)))
        try await wait(for: "the photo is missed") { book.assets?[AssetKey(.photo, photo)]?.isAvailable == false }
        // An export ends when the book changes under it: a check that knows of the loss has run to its end first.
        jobs.runCheck()
        try await wait(for: "the Book check", within: 120) { book.editing.checks.report != nil && !book.editing.checks.checking && book.editing.checks.findings.contains { $0.code == "source-unavailable" } }
        try await drawn(book)
        jobs.asksAboutProblems = true
        jobs.export(to: file)
        try await wait(for: "the question", within: 180) { jobs.question.state != nil && book.bookWindow.attachedSheet != nil }
        return (book, try XCTUnwrap(jobs.question.state))
    }

    /// Of a book that lacks pages as well, so what is asked is about more than the photo.
    func testExportAnywaySavesThePDFAndListsItsProblemsInTheBookCheck() async throws {
        let place = try starterBook()
        try shorten(place)
        let print = folder.appendingPathComponent("print.pdf"), answers = Answers()
        var waiting: (book: BookWindowController, question: ExportQuestionState)?
        try await away(answers) { _ in
            waiting = try await asked(aboutThePDF: place, as: print)
            XCTAssertEqual(answers.notices, [.pdfHasProblems], "The export waits for the user, who is not there")
        }
        let (book, question) = try XCTUnwrap(waiting), jobs = book.jobs
        XCTAssertEqual(question.title, "Export PDF with errors?")
        XCTAssertTrue(question.problems.contains("1 photo on 1 spread will print from cached previews."), question.problems)
        question.answer(true)
        try await ended(book)
        XCTAssertEqual(jobs.lastOutcome, "saved:" + print.path)
        XCTAssertNotNil(book.statusText.range(of: #"^PDF saved\. .*in Book check\."#, options: .regularExpression), book.statusText)
        XCTAssertGreaterThan(try pdf(print).pageCount, ids(book).filter { !$0.hasPrefix(".") }.count, "Spreads of two pages each")
        try await wait(for: "no check that still runs", within: 120) { !book.editing.checks.checking }
        XCTAssertTrue(book.editing.checks.findings.contains { $0.code == "source-unavailable" && $0.severity == "error" })
        // It is listed as a check lists it: a problem by its title, with the sheets it is on.
        let missing = try XCTUnwrap(book.editing.checks.rows.first { row in row.level == .error && row.items.contains { $0.target != nil } }, "\(book.editing.checks.rows)")
        XCTAssertNotEqual(missing.title, "Source unavailable")
        try await wait(for: "the question goes") { book.bookWindow.attachedSheet == nil }
    }

}
#endif
