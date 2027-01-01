#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowUI
import XCTest

/// What the sheets are called: the page of the window names them, for the whole book, with every edit. The sidebar, the captions of the canvas and the status bar follow (mac/checks/swift-names.mjs).
@MainActor
final class SheetNamesAppTests: AppTestCase {
    func testEverySheetHasANameACaptionAndAPosition() async throws {
        let (_, book) = try await openNamed(), ids = names(book).map(\.id), labels = try XCTUnwrap(book.workspace.sheets?.rows)
        XCTAssertTrue(labels.allSatisfy { !$0.name.isEmpty })
        XCTAssertEqual(name("coast", book), "The coast", "By its heading, and not by its layout")
        XCTAssertEqual(name("weather", book), "Changing weather")
        // They follow the list one turn of the main queue later.
        try await wait(for: "the captions with the names") { caption("coast", book)?.hasSuffix("The coast") == true }
        let captions = book.canvas.document.captions
        XCTAssertEqual(captions.count, ids.count)
        for (at, id) in ids.enumerated() where id != ".cover" {
            let pages = labels[at].pages
            XCTAssertTrue(pages.isEmpty || captions[at].title.hasPrefix((pages.contains("–") ? "Pages " : "Page ") + pages), captions[at].title)
            XCTAssertTrue(captions[at].title.hasSuffix(labels[at].name), captions[at].title)
        }
        XCTAssertEqual(captions[0].title.hasPrefix("Cover"), ids[0] == ".cover")

        try await wait(for: "the sheets on the canvas") { book.canvas.document.sheetFrames.count == ids.count }
        for id in ["coast", "notebook", ids[ids.count - 1], ids[0]] {
            let sheet = try XCTUnwrap(ids.firstIndex(of: id))
            book.choose(sheet)
            try await wait(for: "the position of " + id) { book.statusBar.positionText == "Spread \(sheet + 1) of \(ids.count)" }
        }
    }

    func testAHeadingRenamesItsSheetAloneAndUndoNamesItBack() async throws {
        let (document, book) = try await openNamed(), before = names(book)
        try await select("coast", book)
        func shows(_ heading: String) async throws {
            try await wait(for: heading) { name("coast", book) == heading }
            XCTAssertEqual(names(book).filter { $0.id != "coast" }, before.filter { $0.id != "coast" }, "The others keep theirs")
            try await wait(for: heading + " above the sheet") { caption("coast", book)?.hasSuffix(" · " + heading) == true }
        }
        for heading in ["The shore", "The bay", "The cliffs"] {
            set(heading, book)
            try await shows(heading)
        }
        for heading in ["The bay", "The shore", "The coast"] {
            await document.editing.whenDone()
            document.undo()
            try await shows(heading)
        }
        XCTAssertEqual(names(book), before)
        document.redo()
        try await shows("The shore")
    }

    func testEditsInQuickSuccessionEndWithTheLastName() async throws {
        let (document, book) = try await openNamed()
        try await select("coast", book)
        let headings = (1...12).map { "Heading \($0)" }
        for heading in headings { set(heading, book) }
        try await wait(for: "the last one") { name("coast", book) == headings.last }
        await document.editing.whenDone()
        for _ in headings { document.undo() }
        try await wait(for: "the first one") { name("coast", book) == "The coast" && !document.editing.canUndo }
        try await wait(for: "the caption of before") { caption("coast", book)?.hasSuffix(" · The coast") == true }
    }

    func testACopyAndANewSheetAreNamedByWhatTheyHoldAndCounted() async throws {
        let (document, book) = try await openNamed(), before = names(book), sheet = try XCTUnwrap(before.firstIndex { $0.id == "coast" }), list = book.sidebar.model
        try await select("coast", book)
        func position(_ at: Int, of count: Int) async throws { try await wait(for: "\(at + 1) of \(count)") { book.statusBar.positionText == "Spread \(at + 1) of \(count)" } }
        func undone() async throws {
            await document.editing.whenDone()
            document.undo()
            try await wait(for: "the names of before") { names(book) == before }
            try await position(sheet, of: before.count)
        }
        try await position(sheet, of: before.count)
        book.ask(.duplicate, sheet)
        try await wait(for: "the copy is named as the first") { names(book).count == before.count + 1 && names(book)[sheet + 1].name == "The coast" }
        try await position(sheet + 1, of: before.count + 1)
        let copy = names(book)[sheet + 1].id
        XCTAssertEqual(names(book).filter { $0.id != copy }, before)
        try await wait(for: "the settings of the copy") { book.inspector.sections.parameters.state.spreadId == copy }
        set("The copy", book)
        try await wait(for: "the copy has its own name") { name(copy, book) == "The copy" }
        XCTAssertEqual(name("coast", book), "The coast")
        await document.editing.whenDone()
        document.undo()
        try await wait(for: "its first name") { name(copy, book) == "The coast" }
        try await undone()

        book.ask(.newSpread, sheet)
        // The heading a new chapter opener of this template starts with.
        try await wait(for: "the new sheet is named") { names(book).count == before.count + 1 && names(book)[sheet + 1].name == "Field notes" }
        try await position(sheet + 1, of: before.count + 1)
        try await undone()

        // The pages of the sheets behind it are others then.
        let last = try XCTUnwrap(before.last?.id), pages = caption(last, book)
        book.ask(.delete, sheet)
        try await position(sheet, of: before.count - 1)
        XCTAssertEqual(names(book), before.filter { $0.id != "coast" })
        try await wait(for: "the captions count on") { caption(last, book) != pages }
        try await undone()
        try await wait(for: "the captions of before") { caption(last, book) == pages }
    }

    func testASheetThatTheTemplateFailsToNameKeepsItsName() async throws {
        let folder = try starterBook("Failing"), index = folder.appendingPathComponent("template/index.tsx"), title = "title: (ctx) => oneLine(ctx.params.heading) || undefined,"
        var code = try String(contentsOf: index, encoding: .utf8)
        let opener = try XCTUnwrap(code.range(of: "anchors: ({ params }) => [{ id: 'chapter'")), place = try XCTUnwrap(code.range(of: title, range: opener.upperBound..<code.endIndex))
        code.replaceSubrange(place, with: """
            title: (ctx) => {
                if (ctx.document.textSize === 12 && ctx.spread === 'coast') throw new Error('No name for this one');
                return oneLine(ctx.params.heading) + ' ' + ctx.document.textSize;
              },
            """)
        try code.write(to: index, atomically: true, encoding: .utf8)
        let (document, book) = try await open(folder)
        try await wait(for: "the names", within: 60) { name("coast", book) == "The coast 10.5" && name("weather", book) == "Changing weather 10.5" }
        // The template is not one that ImageFlow has written: the window asks about it, and does not close over the question.
        try await wait(for: "the question about the template") { book.trustQuestion.isAsking }
        book.trustQuestion.state?.decline()
        try await wait(for: "its answer") { !book.trustQuestion.isAsking && book.bookWindow.attachedSheet == nil }
        let before = names(book), settings = book.sidebar.model.settings
        try await wait(for: "the settings of the book") { settings.visibleFields.contains { $0.target.key.text == "textSize" } }
        settings.onChangeParameter?(ParameterAddress(sheet: nil, key: "textSize"), .number(12), settings.basis)
        try await wait(for: "the other opener") { name("weather", book) == "Changing weather 12" }
        XCTAssertEqual(name("coast", book), "The coast 10.5")
        await document.editing.whenDone()
        document.undo()
        try await wait(for: "Undo") { names(book) == before }
    }
}

private extension SheetNamesAppTests {
    struct Named: Equatable { let id: String, name: String }

    /// A book whose page has named its sheets. Until then they are called by their layouts.
    func openNamed() async throws -> (document: BookDocument, book: BookWindowController) {
        let (document, book) = try await open(starterBook())
        try await wait(for: "the names of the page", within: 60) { name("coast", book) == "The coast" }
        return (document, book)
    }
    func names(_ book: BookWindowController) -> [Named] {
        (book.workspace.sheets?.rows ?? []).map { Named(id: $0.id.text, name: $0.name) }
    }
    func name(_ id: String, _ book: BookWindowController) -> String? { names(book).first { $0.id == id }?.name }
    /// What stands above the sheet in the canvas.
    func caption(_ id: String, _ book: BookWindowController) -> String? {
        let captions = book.canvas.document.captions
        return book.workspace.sheets?.ids.firstIndex(of: id).flatMap { captions.indices.contains($0) ? captions[$0].title : nil }
    }
    func select(_ id: String, _ book: BookWindowController) async throws {
        // The list takes no click before the canvas has its first previews.
        try await wait(for: "the sheets on the canvas") { !book.canvas.document.sheetFrames.isEmpty && book.canvas.document.sheetFrames.count == book.workspace.sheets?.ids.count }
        book.choose(try XCTUnwrap(book.workspace.sheets?.ids.firstIndex(of: id), id))
        try await wait(for: "the settings of " + id) { book.selectedSpread == id && book.inspector.sections.parameters.state.spreadId == id && book.pending == nil && book.active == book.requested }
    }
    /// The heading of the selected sheet, by the way the Inspector enters a setting. The Inspector itself does not offer this one, as it is edited on the page.
    func set(_ heading: String, _ book: BookWindowController) {
        let form = book.inspector.sections.parameters
        form.onChangeParameter?(ParameterAddress(sheet: ExactString(form.state.spreadId), key: "heading"), .text(ExactString(heading)), form.basis)
    }
}
#endif
